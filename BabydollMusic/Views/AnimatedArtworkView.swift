import AVFoundation
import CryptoKit
import SwiftUI
import UIKit

/// Transparent overlay that resolves and loops an Apple Music animated cover (.m3u8)
/// over the existing static album artwork. Leaves the static artwork untouched when
/// disabled, loading, offline, or when an album has no animated cover.
struct AnimatedArtworkOverlay: View {
    let artist: String
    let album: String
    var trackTitle: String? = nil
    var coverHint: String? = nil
    var trackID: String? = nil
    let enabled: Bool
    var isVisible: Bool = true
    var preferSquare: Bool = true

    @Environment(\.scenePhase) private var scenePhase
    @State private var videoURL: URL?
    @State private var isReady = false

    private var shouldPlay: Bool {
        enabled && isVisible && scenePhase == .active
    }

    private var taskID: String {
        "\(enabled)|\(preferSquare)|\(artist.lowercased())|\(album.lowercased())|\(trackTitle?.lowercased() ?? "")|\(trackID ?? "")"
    }

    var body: some View {
        ZStack {
            if enabled, let videoURL {
                LoopingArtworkVideoView(
                    url: videoURL,
                    isPlaying: shouldPlay,
                    onReady: {
                        withAnimation(.easeInOut(duration: 0.45)) {
                            isReady = true
                        }
                    }
                )
                .id(videoURL)
                .opacity(isReady ? 1.0 : 0.0)
            }
        }
        .allowsHitTesting(false)
        .task(id: taskID) {
            isReady = false
            videoURL = nil
            guard enabled else { return }
            let resolved = await AnimatedArtworkService.shared.resolveURL(
                artist: artist,
                album: album,
                track: trackTitle,
                coverHint: coverHint,
                trackID: trackID,
                preferSquare: preferSquare
            )
            guard !Task.isCancelled else { return }
            videoURL = resolved
        }
    }
}

/// Direct looping video player for an already-resolved `.m3u8` / `.mp4` URL.
/// When `reflectionHeight > 0`, renders an Apple Music-style vertically mirrored, blurred
/// reflection directly below the bottom edge using the SAME `AVQueuePlayer` (zero extra decode,
/// 100% frame-locked sync).
/// Memory + disk cache for the exact first frame of each animated artwork / artist video.
/// Guarantees instant visual display while `AVQueuePlayer` buffers without ever showing a
/// mismatched static album cover.
/// Lightweight in-memory cache of `AVURLAsset` instances for HLS artist/album videos
/// so reopening a profile reuses parsed playlist/track metadata and starts faster.
final class ArtworkVideoAssetCache {
    static let shared = ArtworkVideoAssetCache()
    private let cache = NSCache<NSURL, AVURLAsset>()

    private init() {
        cache.countLimit = 16
    }

    func asset(for url: URL) -> AVURLAsset {
        let key = url as NSURL
        if let existing = cache.object(forKey: key) {
            return existing
        }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        cache.setObject(asset, forKey: key)
        return asset
    }

    func prewarm(url: URL) {
        Task.detached(priority: .utility) {
            let bestURL = await HLSQualitySelector.bestVariantURL(for: url)
            let a = self.asset(for: bestURL)
            _ = try? await a.load(.isPlayable)
        }
    }
}

/// Parses an HLS master `.m3u8` playlist and selects the single highest-resolution
/// (tie-broken by highest bandwidth) child variant URL so AVPlayer plays crisp Full HD
/// immediately from frame 1 instead of getting stuck on blurry 270p/360p ABR variants.
enum HLSQualitySelector {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [URL: URL] = [:]

    static func cachedBestURL(for url: URL) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        return cache[url]
    }

    static func bestVariantURL(for masterURL: URL) async -> URL {
        guard masterURL.isFileURL == false,
              masterURL.pathExtension.lowercased() == "m3u8" || masterURL.absoluteString.lowercased().contains(".m3u8") else {
            return masterURL
        }
        if let hit = cachedBestURL(for: masterURL) {
            return hit
        }
        var req = URLRequest(url: masterURL, timeoutInterval: 2.5)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8),
              text.contains("#EXT-X-STREAM-INF") else {
            return masterURL
        }

        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var bestPixels = -1
        var bestBandwidth = -1
        var bestURL: URL?

        var i = 0
        while i < lines.count {
            let line = lines[i]
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                var pixels = 0
                var bandwidth = 0
                if let resRange = line.range(of: #"RESOLUTION=(\d+)x(\d+)"#, options: .regularExpression) {
                    let resStr = String(line[resRange]).replacingOccurrences(of: "RESOLUTION=", with: "")
                    let parts = resStr.split(separator: "x")
                    if parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) {
                        pixels = w * h
                    }
                }
                if let bwRange = line.range(of: #"BANDWIDTH=(\d+)"#, options: .regularExpression) {
                    let bwStr = String(line[bwRange]).replacingOccurrences(of: "BANDWIDTH=", with: "")
                    bandwidth = Int(bwStr) ?? 0
                }
                // Find the next non-empty, non-comment line as the variant URI
                var j = i + 1
                while j < lines.count && (lines[j].isEmpty || lines[j].hasPrefix("#")) {
                    j += 1
                }
                if j < lines.count, let variant = URL(string: lines[j], relativeTo: masterURL)?.absoluteURL {
                    if pixels > bestPixels || (pixels == bestPixels && bandwidth > bestBandwidth) {
                        bestPixels = pixels
                        bestBandwidth = bandwidth
                        bestURL = variant
                    }
                }
                i = j
            }
            i += 1
        }

        let chosen = bestURL ?? masterURL
        lock.lock()
        cache[masterURL] = chosen
        lock.unlock()
        return chosen
    }
}

struct DirectAnimatedArtworkVideo: View {
    let url: URL
    var isVisible: Bool = true
    var reflectionHeight: CGFloat = 0
    var onVideoReady: (() -> Void)? = nil

    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var tuning = SplitHeroTuning.shared
    @State private var sharedPlayer: AVQueuePlayer?

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let effectiveReflection = reflectionHeight > 0 ? CGFloat(tuning.reflectionHeight) : 0
            let hasMirror = effectiveReflection > 0
            let totalH = h + effectiveReflection
            let blurStart = hasMirror ? (h * CGFloat(tuning.blurStartRatio)) / max(1, totalH) : CGFloat(tuning.blurStartRatio)
            let blurFull = CGFloat(min(1.0, max(blurStart + 0.02, tuning.blurFullRatio)))
            let maskStart = hasMirror ? (h * CGFloat(tuning.maskStartRatio)) / max(1, totalH) : CGFloat(tuning.maskStartRatio)
            let maskEnd = min(1.0, max(maskStart + 0.02, CGFloat(tuning.maskEndRatio)))

            Color.clear
                .frame(width: w, height: h)
                .overlay(alignment: .top) {
                    ZStack(alignment: .top) {
                        // True direct AVQueuePlayer stream (no extracted static JPEG photo frame).
                        // Plays immediately as bytes arrive, pauses naturally at the current frame if slow,
                        // loops seamlessly, and reads from local MP4 cache once downloaded.
                        VStack(spacing: 0) {
                            LoopingArtworkVideoView(
                                url: url,
                                isPlaying: isVisible && scenePhase == .active,
                                reflectionHeight: 0,
                                onPlayerCreated: { player in
                                    if sharedPlayer !== player {
                                        sharedPlayer = player
                                    }
                                },
                                onReady: {
                                    onVideoReady?()
                                }
                            )
                            .id(url)
                            .frame(width: w, height: h)

                            if hasMirror, let sharedPlayer {
                                // Exact same w×h frame flipped vertically and clipped to .top so
                                // pixel y=h-1 meets pixel y=h-1 seamlessly with resizeAspectFill.
                                SharedPlayerMirrorView(player: sharedPlayer)
                                    .frame(width: w, height: h)
                                    .scaleEffect(x: 1, y: -1)
                                    .frame(width: w, height: effectiveReflection, alignment: .top)
                                    .clipped()
                                    .offset(y: -1)
                            } else if hasMirror {
                                Color.clear.frame(width: w, height: effectiveReflection)
                            }
                        }
                        .frame(width: w, height: totalH, alignment: .top)
                        .opacity(1.0)

                        if hasMirror {
                            VariableBlurView(
                                maxBlurRadius: CGFloat(tuning.maxBlurRadius),
                                direction: .blurredBottomClearTop,
                                startOffset: blurStart,
                                fullBlurOffset: blurFull
                            )
                            .frame(width: w, height: totalH)
                            .allowsHitTesting(false)
                        }
                    }
                    .brightness(tuning.brightness)
                    .saturation(tuning.saturation)
                    .frame(width: w, height: totalH, alignment: .top)
                    .offset(y: CGFloat(tuning.heroOffsetY))
                    .mask(
                        Group {
                            if hasMirror {
                                Gradient.smoothMask(
                                    opaqueUntil: maskStart,
                                    clearAt: maskEnd,
                                    curve: .easeInOut,
                                    steps: max(8, Int(tuning.blurSteps))
                                )
                            } else {
                                Color.black
                            }
                        }
                    )
                    .opacity(1.0)
                    .allowsHitTesting(false)
                }
        }
        .onChange(of: url) { _, _ in
            sharedPlayer = nil
        }
    }
}

/// Static counterpart to `DirectAnimatedArtworkVideo` so forced-expanded static covers in
/// `NowPlayingView` share the exact same Apple Music mirror + variable blur + smooth mask system.
struct DirectMirroredStaticArtwork: View {
    let url: URL?
    var reflectionHeight: CGFloat = 0

    @ObservedObject private var tuning = SplitHeroTuning.shared

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let effectiveReflection = reflectionHeight > 0 ? CGFloat(tuning.reflectionHeight) : 0
            let hasMirror = effectiveReflection > 0
            let totalH = h + effectiveReflection
            let blurStart = hasMirror ? (h * CGFloat(tuning.blurStartRatio)) / max(1, totalH) : CGFloat(tuning.blurStartRatio)
            let blurFull = CGFloat(min(1.0, max(blurStart + 0.02, tuning.blurFullRatio)))
            let maskStart = hasMirror ? (h * CGFloat(tuning.maskStartRatio)) / max(1, totalH) : CGFloat(tuning.maskStartRatio)
            let maskEnd = min(1.0, max(maskStart + 0.02, CGFloat(tuning.maskEndRatio)))

            Color.clear
                .frame(width: w, height: h)
                .overlay(alignment: .top) {
                    ZStack(alignment: .top) {
                        VStack(spacing: 0) {
                            CachedCoverImage(url: url, cornerRadius: 0)
                                .scaledToFill()
                                .frame(width: w, height: h, alignment: .top)
                                .clipped()

                            if hasMirror {
                                CachedCoverImage(url: url, cornerRadius: 0)
                                    .scaledToFill()
                                    .frame(width: w, height: h, alignment: .top)
                                    .clipped()
                                    .scaleEffect(x: 1, y: -1)
                                    .frame(width: w, height: effectiveReflection, alignment: .top)
                                    // Direct blur guarantees the reflected copy never shows sharp double faces
                                    // even when CABackdropLayer drops inside NowPlaying opacity/sheet transitions.
                                    .blur(radius: max(18, CGFloat(tuning.maxBlurRadius) * 1.15))
                                    .clipped()
                                    .mask(
                                        LinearGradient(
                                            colors: [.white.opacity(0.85), .white.opacity(0.45), .clear],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        )
                                    )
                                    .offset(y: -1)
                            }
                        }
                        .frame(width: w, height: totalH, alignment: .top)

                        if hasMirror {
                            VariableBlurView(
                                maxBlurRadius: CGFloat(tuning.maxBlurRadius),
                                direction: .blurredBottomClearTop,
                                startOffset: blurStart,
                                fullBlurOffset: blurFull
                            )
                            .frame(width: w, height: totalH)
                            .allowsHitTesting(false)
                        }
                    }
                    .brightness(tuning.brightness)
                    .saturation(tuning.saturation)
                    .frame(width: w, height: totalH, alignment: .top)
                    .offset(y: CGFloat(tuning.heroOffsetY))
                    .mask(
                        Group {
                            if hasMirror {
                                Gradient.smoothMask(
                                    opaqueUntil: maskStart,
                                    clearAt: maskEnd,
                                    curve: .easeInOut,
                                    steps: max(8, Int(tuning.blurSteps))
                                )
                            } else {
                                Color.black
                            }
                        }
                    )
                    .allowsHitTesting(false)
                }
        }
    }
}

private struct SharedPlayerMirrorView: UIViewRepresentable {
    let player: AVQueuePlayer

    func makeUIView(context: Context) -> MirrorPlayerView {
        let view = MirrorPlayerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        view.layer.masksToBounds = true
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: MirrorPlayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        uiView.playerLayer.videoGravity = .resizeAspectFill
    }

    final class MirrorPlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

private struct LoopingArtworkVideoView: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool
    var reflectionHeight: CGFloat = 0
    var onPlayerCreated: ((AVQueuePlayer) -> Void)? = nil
    let onReady: () -> Void

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.reflectionHeight = reflectionHeight
        context.coordinator.attach(to: view, url: url, isPlaying: isPlaying, onPlayerCreated: onPlayerCreated, onReady: onReady)
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.reflectionHeight != reflectionHeight {
            uiView.reflectionHeight = reflectionHeight
            uiView.setNeedsLayout()
        }
        context.coordinator.update(view: uiView, url: url, isPlaying: isPlaying, onReady: onReady)
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class PlayerContainerView: UIView {
        let playerLayer = AVPlayerLayer()
        private let reflectionContainer = UIView()
        let mirrorLayer = AVPlayerLayer()
        private let mirrorBlurView = UIVisualEffectView(effect: UIBlurEffect(style: .regular))
        private let reflectionMask = CAGradientLayer()
        private let mainMask = CAGradientLayer()

        var reflectionHeight: CGFloat = 0

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = false
            backgroundColor = .clear

            playerLayer.videoGravity = .resizeAspectFill
            playerLayer.masksToBounds = true
            layer.addSublayer(playerLayer)

            mainMask.colors = [
                UIColor.black.cgColor,
                UIColor.black.cgColor,
                UIColor.black.withAlphaComponent(0.76).cgColor,
                UIColor.black.withAlphaComponent(0.28).cgColor,
                UIColor.clear.cgColor
            ]
            mainMask.locations = [0.0, 0.56, 0.78, 0.93, 1.0]
            mainMask.startPoint = CGPoint(x: 0.5, y: 0.0)
            mainMask.endPoint = CGPoint(x: 0.5, y: 1.0)

            reflectionContainer.clipsToBounds = true
            reflectionContainer.isUserInteractionEnabled = false
            reflectionContainer.backgroundColor = .clear

            mirrorLayer.videoGravity = .resizeAspectFill
            mirrorLayer.transform = CATransform3DMakeScale(1, -1, 1)
            reflectionContainer.layer.addSublayer(mirrorLayer)

            mirrorBlurView.isUserInteractionEnabled = false
            mirrorBlurView.alpha = 0.0
            reflectionContainer.addSubview(mirrorBlurView)

            reflectionMask.colors = [
                UIColor.black.withAlphaComponent(0.88).cgColor,
                UIColor.black.withAlphaComponent(0.54).cgColor,
                UIColor.black.withAlphaComponent(0.20).cgColor,
                UIColor.clear.cgColor
            ]
            reflectionMask.locations = [0.0, 0.35, 0.72, 1.0]
            reflectionMask.startPoint = CGPoint(x: 0.5, y: 0.0)
            reflectionMask.endPoint = CGPoint(x: 0.5, y: 1.0)
            reflectionContainer.layer.mask = reflectionMask

            addSubview(reflectionContainer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)

            playerLayer.frame = bounds
            playerLayer.videoGravity = .resizeAspectFill

            if reflectionHeight > 0 {
                playerLayer.mask = mainMask
                mainMask.frame = bounds

                reflectionContainer.isHidden = false
                let overlap: CGFloat = 60
                let refFrame = CGRect(
                    x: 0,
                    y: bounds.height - overlap,
                    width: bounds.width,
                    height: reflectionHeight + overlap
                )
                reflectionContainer.frame = refFrame
                mirrorLayer.frame = CGRect(
                    x: 0,
                    y: 0,
                    width: bounds.width,
                    height: max(bounds.height, refFrame.height)
                )
                mirrorLayer.videoGravity = .resizeAspectFill
                mirrorBlurView.frame = reflectionContainer.bounds
                reflectionMask.frame = reflectionContainer.bounds
            } else {
                playerLayer.mask = nil
                reflectionContainer.isHidden = true
            }

            CATransaction.commit()
        }
    }

    final class Coordinator {
        private var queuePlayer: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var currentURL: URL?
        private var readyObservation: NSKeyValueObservation?
        private var playingObservation: NSKeyValueObservation?
        private var currentItemObservation: NSKeyValueObservation?
        private var itemStatusObservation: NSKeyValueObservation?
        private var foregroundObserver: NSObjectProtocol?
        private var didReportReady = false
        private var didRetryOnce = false
        private var wantsPlay = true

        func attach(to view: PlayerContainerView, url: URL, isPlaying: Bool, onPlayerCreated: ((AVQueuePlayer) -> Void)?, onReady: @escaping () -> Void) {
            let player = AVQueuePlayer()
            player.isMuted = true
            // Keep actionAtItemEnd = .advance so AVPlayerLooper loops endlessly without stalling.
            player.actionAtItemEnd = .advance
            player.preventsDisplaySleepDuringVideoPlayback = false
            player.allowsExternalPlayback = false
            player.audiovisualBackgroundPlaybackPolicy = .pauses
            player.automaticallyWaitsToMinimizeStalling = false

            view.playerLayer.player = player
            view.playerLayer.videoGravity = .resizeAspectFill
            view.mirrorLayer.player = player
            view.mirrorLayer.videoGravity = .resizeAspectFill

            readyObservation = view.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard let self, !self.didReportReady, layer.isReadyForDisplay else { return }
                self.didReportReady = true
                DispatchQueue.main.async {
                    onReady()
                }
            }

            playingObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
                guard let self, !self.didReportReady, p.timeControlStatus == .playing else { return }
                self.didReportReady = true
                DispatchQueue.main.async {
                    onReady()
                }
            }

            currentItemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] p, _ in
                guard let self else { return }
                self.itemStatusObservation?.invalidate()
                self.itemStatusObservation = nil
                guard let activeItem = p.currentItem else { return }
                activeItem.preferredPeakBitRate = 0
                activeItem.preferredPeakBitRateForExpensiveNetworks = 0
                activeItem.preferredMaximumResolution = .zero
                activeItem.startsOnFirstEligibleVariant = true
                self.itemStatusObservation = activeItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
                    guard let self, observed.status == .failed, !self.didRetryOnce else { return }
                    guard let retryURL = self.currentURL, self.wantsPlay else { return }
                    self.didRetryOnce = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        guard let self, self.currentURL == retryURL, self.wantsPlay else { return }
                        self.load(url: retryURL, isPlaying: true)
                    }
                }
            }

            foregroundObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self, self.wantsPlay else { return }
                if let player = self.queuePlayer,
                   let currentURL = self.currentURL,
                   (self.looper == nil || player.currentItem == nil || player.currentItem?.status == .failed || player.error != nil) {
                    self.load(url: currentURL, isPlaying: true)
                } else {
                    self.queuePlayer?.play()
                }
            }

            self.queuePlayer = player
            self.wantsPlay = isPlaying
            if let onPlayerCreated {
                DispatchQueue.main.async {
                    onPlayerCreated(player)
                }
            }
            load(url: url, isPlaying: isPlaying)
        }

        func update(view: PlayerContainerView, url: URL, isPlaying: Bool, onReady: @escaping () -> Void) {
            self.wantsPlay = isPlaying
            if url != currentURL {
                load(url: url, isPlaying: isPlaying)
                return
            }
            if !didReportReady && view.playerLayer.isReadyForDisplay {
                didReportReady = true
                DispatchQueue.main.async {
                    onReady()
                }
            }
            guard let player = queuePlayer else { return }
            if isPlaying {
                if player.rate == 0 {
                    player.play()
                }
            } else if player.rate != 0 {
                player.pause()
            }
        }

        private func load(url: URL, isPlaying: Bool) {
            guard let player = queuePlayer else { return }
            looper?.disableLooping()
            looper = nil
            player.removeAllItems()

            if currentURL != url {
                didRetryOnce = false
            }
            currentURL = url
            didReportReady = false

            if let localMP4 = LockScreenAnimatedArtworkCache.cachedMP4URLSync(for: url) {
                startPlayback(playableURL: localMP4, originalURL: url)
            } else if url.isFileURL == false && url.absoluteString.lowercased().contains(".m3u8") {
                // Start immediately with cached variant or master playlist so first frame renders ASAP
                // without waiting for an extra manifest roundtrip.
                let immediateURL = HLSQualitySelector.cachedBestURL(for: url) ?? url
                startPlayback(playableURL: immediateURL, originalURL: url)
                // Cache HLS stream as local MP4 in background so reopening this album/artist is instant
                Task.detached(priority: .utility) {
                    _ = await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: url)
                }
            } else {
                startPlayback(playableURL: url, originalURL: url)
            }
        }

        private func startPlayback(playableURL: URL, originalURL: URL) {
            guard let player = queuePlayer, currentURL == originalURL else { return }
            looper?.disableLooping()
            looper = nil
            player.removeAllItems()

            let isLocal = playableURL.isFileURL
            player.automaticallyWaitsToMinimizeStalling = !isLocal
            let asset = ArtworkVideoAssetCache.shared.asset(for: playableURL)
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = isLocal ? 0 : 4.0
            item.preferredPeakBitRate = 0
            item.preferredPeakBitRateForExpensiveNetworks = 0
            item.preferredMaximumResolution = .zero
            item.startsOnFirstEligibleVariant = !isLocal
            item.canUseNetworkResourcesForLiveStreamingWhilePaused = true

            let looper = AVPlayerLooper(player: player, templateItem: item)
            self.looper = looper

            if wantsPlay {
                player.play()
            } else {
                player.pause()
            }
        }

        func teardown() {
            if let foregroundObserver {
                NotificationCenter.default.removeObserver(foregroundObserver)
                self.foregroundObserver = nil
            }
            readyObservation?.invalidate()
            readyObservation = nil
            playingObservation?.invalidate()
            playingObservation = nil
            currentItemObservation?.invalidate()
            currentItemObservation = nil
            itemStatusObservation?.invalidate()
            itemStatusObservation = nil
            looper?.disableLooping()
            looper = nil
            queuePlayer?.pause()
            queuePlayer?.removeAllItems()
            queuePlayer = nil
            currentURL = nil
        }
    }
}


// MARK: - Live Native Split-Hero Calibrator (persisted + copyable JSON)

final class SplitHeroTuning: ObservableObject {
    /// Set to `true` to re-enable the hidden "Ajustar portada animada" floating button and menu item.
    static let isCalibratorUIEnabled = false
    static let shared = SplitHeroTuning()
    private static let storeKey = "bm_split_hero_tuning_v3"

    struct Snapshot: Codable {
        var heroHeight: Double = 494
        var heroOffsetY: Double = -2
        var reflectionHeight: Double = 108
        var blurStartRatio: Double = 0.83
        var blurFullRatio: Double = 1.19
        var maxBlurRadius: Double = 18
        var blurSteps: Double = 42
        var maskStartRatio: Double = 0.59
        var maskEndRatio: Double = 0.92
        var scrimOpacity: Double = 0.0
        var scrimStartRatio: Double = 0.50
        var brightness: Double = 0.0
        var saturation: Double = 1.0
        var ambientDim: Double = 0.0
        var textOffsetY: Double = 0
        var buttonsOffsetY: Double = -21
        var textShadowOpacity: Double = 0.0
        var textShadowRadius: Double = 0
    }

    @Published var heroHeight: Double = 494 { didSet { save() } }
    @Published var heroOffsetY: Double = -2 { didSet { save() } }
    @Published var reflectionHeight: Double = 108 { didSet { save() } }
    @Published var blurStartRatio: Double = 0.83 { didSet { save() } }
    @Published var blurFullRatio: Double = 1.19 { didSet { save() } }
    @Published var maxBlurRadius: Double = 18 { didSet { save() } }
    @Published var blurSteps: Double = 42 { didSet { save() } }
    @Published var maskStartRatio: Double = 0.59 { didSet { save() } }
    @Published var maskEndRatio: Double = 0.92 { didSet { save() } }
    @Published var scrimOpacity: Double = 0.0 { didSet { save() } }
    @Published var scrimStartRatio: Double = 0.50 { didSet { save() } }
    @Published var brightness: Double = 0.0 { didSet { save() } }
    @Published var saturation: Double = 1.0 { didSet { save() } }
    @Published var ambientDim: Double = 0.0 { didSet { save() } }
    @Published var textOffsetY: Double = 0 { didSet { save() } }
    @Published var buttonsOffsetY: Double = -21 { didSet { save() } }
    @Published var textShadowOpacity: Double = 0.0 { didSet { save() } }
    @Published var textShadowRadius: Double = 0 { didSet { save() } }

    private var isLoading = false

    private init() {
        load()
    }

    func reset() {
        apply(Snapshot())
    }

    private func apply(_ s: Snapshot) {
        isLoading = true
        defer { isLoading = false }
        heroHeight = s.heroHeight
        heroOffsetY = s.heroOffsetY
        reflectionHeight = s.reflectionHeight
        blurStartRatio = s.blurStartRatio
        blurFullRatio = s.blurFullRatio
        maxBlurRadius = s.maxBlurRadius
        blurSteps = s.blurSteps
        maskStartRatio = s.maskStartRatio
        maskEndRatio = s.maskEndRatio
        scrimOpacity = s.scrimOpacity
        scrimStartRatio = s.scrimStartRatio
        brightness = s.brightness
        saturation = s.saturation
        ambientDim = s.ambientDim
        textOffsetY = s.textOffsetY
        buttonsOffsetY = s.buttonsOffsetY
        textShadowOpacity = s.textShadowOpacity
        textShadowRadius = s.textShadowRadius
        save(force: true)
    }

    private func snapshot() -> Snapshot {
        Snapshot(
            heroHeight: heroHeight,
            heroOffsetY: heroOffsetY,
            reflectionHeight: reflectionHeight,
            blurStartRatio: blurStartRatio,
            blurFullRatio: blurFullRatio,
            maxBlurRadius: maxBlurRadius,
            blurSteps: blurSteps,
            maskStartRatio: maskStartRatio,
            maskEndRatio: maskEndRatio,
            scrimOpacity: scrimOpacity,
            scrimStartRatio: scrimStartRatio,
            brightness: brightness,
            saturation: saturation,
            ambientDim: ambientDim,
            textOffsetY: textOffsetY,
            buttonsOffsetY: buttonsOffsetY,
            textShadowOpacity: textShadowOpacity,
            textShadowRadius: textShadowRadius
        )
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storeKey),
              let saved = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            return
        }
        apply(saved)
    }

    private func save(force: Bool = false) {
        if isLoading && !force { return }
        if let data = try? JSONEncoder().encode(snapshot()) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        }
    }

    func exportJSON() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot()),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

struct SplitHeroCalibratorSheet: View {
    @ObservedObject private var tuning = SplitHeroTuning.shared
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: Tab = .hero
    @State private var didCopy = false

    private enum Tab: String, CaseIterable, Identifiable {
        case hero = "Portada"
        case blur = "Blur"
        case blend = "Color"
        case text = "Texto"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Sección", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 12) {
                        switch selectedTab {
                        case .hero:
                            sliderRow("Altura portada", value: $tuning.heroHeight, range: 320...640, step: 2, fmt: "%.0f pt")
                            sliderRow("Offset Y portada", value: $tuning.heroOffsetY, range: -80...80, step: 1, fmt: "%.0f pt")
                            sliderRow("Altura espejo", value: $tuning.reflectionHeight, range: 60...380, step: 2, fmt: "%.0f pt")
                        case .blur:
                            sliderRow("Inicio blur", value: $tuning.blurStartRatio, range: 0.40...0.99, step: 0.01, fmt: "%.2f")
                            sliderRow("Fin blur máx.", value: $tuning.blurFullRatio, range: 0.60...1.20, step: 0.01, fmt: "%.2f")
                            sliderRow("Intensidad blur", value: $tuning.maxBlurRadius, range: 0...60, step: 1, fmt: "%.0f")
                            sliderRow("Pasos suavizado", value: $tuning.blurSteps, range: 16...64, step: 2, fmt: "%.0f")
                            sliderRow("Inicio máscara", value: $tuning.maskStartRatio, range: 0.50...1.10, step: 0.01, fmt: "%.2f")
                            sliderRow("Fin máscara", value: $tuning.maskEndRatio, range: 0.75...1.25, step: 0.01, fmt: "%.2f")
                        case .blend:
                            sliderRow("Intensidad color del fondo", value: $tuning.scrimOpacity, range: 0.0...1.0, step: 0.01, fmt: "%.2f")
                            sliderRow("Hasta dónde sube el fondo", value: $tuning.scrimStartRatio, range: 0.15...0.98, step: 0.01, fmt: "%.2f")
                            sliderRow("Brillo portada", value: $tuning.brightness, range: -0.35...0.20, step: 0.01, fmt: "%.2f")
                            sliderRow("Saturación portada", value: $tuning.saturation, range: 0.40...1.60, step: 0.02, fmt: "%.2f")
                            sliderRow("Oscurecer fondo", value: $tuning.ambientDim, range: 0.0...0.75, step: 0.01, fmt: "%.2f")
                        case .text:
                            sliderRow("Altura textos (offset Y)", value: $tuning.textOffsetY, range: -90...90, step: 1, fmt: "%.0f pt")
                            sliderRow("Altura botones (offset Y)", value: $tuning.buttonsOffsetY, range: -60...60, step: 1, fmt: "%.0f pt")
                            sliderRow("Opacidad sombra texto", value: $tuning.textShadowOpacity, range: 0.0...0.95, step: 0.02, fmt: "%.2f")
                            sliderRow("Radio sombra texto", value: $tuning.textShadowRadius, range: 0...28, step: 1, fmt: "%.0f")
                        }

                        HStack(spacing: 12) {
                            Button {
                                UIPasteboard.general.string = tuning.exportJSON()
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                didCopy = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                    didCopy = false
                                }
                            } label: {
                                Label(didCopy ? "Copiado" : "Copiar JSON", systemImage: didCopy ? "checkmark.circle.fill" : "doc.on.doc")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.black)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 40)
                                    .background(Color.white, in: Capsule(style: .continuous))
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                tuning.reset()
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
            .navigationTitle("Ajustar portada")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                }
            }
        }
        // Locked to compact lower half ONLY so the album cover above stays visible at all times
        .presentationDetents([.height(310), .fraction(0.46)])
        .presentationBackgroundInteraction(.enabled)
        .presentationDragIndicator(.visible)
    }

    private func sliderRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        fmt: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                Spacer()
                Text(String(format: fmt, value.wrappedValue))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
