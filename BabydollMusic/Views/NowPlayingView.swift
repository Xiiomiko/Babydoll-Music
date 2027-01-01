import AVKit
import AVFoundation
import UIKit
import CoreText
import SwiftUI
import UniformTypeIdentifiers
import LNPopupUI
#if canImport(Translation)
import Translation
#endif

// MARK: - Instant UIKit Touch Capture (UIGestureRecognizer so LNPopupController won't cancel slider drags)
private final class ImmediateScrubberGestureRecognizer: UIGestureRecognizer {
    var startX: CGFloat = 0
    var currentX: CGFloat = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard let t = touches.first, let v = view else {
            state = .failed
            return
        }
        startX = t.location(in: v).x
        currentX = startX
        state = .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let t = touches.first, let v = view else { return }
        currentX = t.location(in: v).x
        state = .changed
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        if let t = touches.first, let v = view {
            currentX = t.location(in: v).x
        }
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = .cancelled
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}

private final class ScrubberTouchUIView: UIView, UIGestureRecognizerDelegate {
    var onBegan: () -> Void = {}
    var onMoved: (CGFloat, CGFloat) -> Void = { _, _ in } // dx, width
    var onEnded: (Bool) -> Void = { _ in }                // cancelled

    private lazy var scrubberGesture: ImmediateScrubberGestureRecognizer = {
        let g = ImmediateScrubberGestureRecognizer(target: self, action: #selector(handleScrubber(_:)))
        g.cancelsTouchesInView = false
        g.delaysTouchesBegan = false
        g.delaysTouchesEnded = false
        g.delegate = self
        return g
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        isExclusiveTouch = true
        addGestureRecognizer(scrubberGesture)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleScrubber(_ g: ImmediateScrubberGestureRecognizer) {
        switch g.state {
        case .began:
            onBegan()
        case .changed:
            let dx = g.currentX - g.startX
            onMoved(dx, max(bounds.width, 1))
        case .ended:
            onEnded(false)
        case .cancelled, .failed:
            onEnded(true)
        default:
            break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}

private struct ScrubberTouchOverlay: UIViewRepresentable {
    var onBegan: () -> Void
    var onMoved: (CGFloat, CGFloat) -> Void
    var onEnded: (Bool) -> Void

    func makeUIView(context: Context) -> ScrubberTouchUIView {
        let view = ScrubberTouchUIView()
        view.onBegan = onBegan
        view.onMoved = onMoved
        view.onEnded = onEnded
        return view
    }

    func updateUIView(_ uiView: ScrubberTouchUIView, context: Context) {
        uiView.onBegan = onBegan
        uiView.onMoved = onMoved
        uiView.onEnded = onEnded
    }
}

// MARK: - Single-Pass Animatable Scrubber Bar (track + fill drawn in ONE frame, zero layer desync/cutting)
private struct UnifiedScrubberBar: View, Animatable {
    var progress: CGFloat            // NOT animated -> instant 1:1 tracking
    var activeAmount: CGFloat        // Animated 0 (rest) <-> 1 (active)
    var stretchPx: CGFloat           // Rubber-band stretch past 0% / 100%
    var overRatio: CGFloat
    var restHeight: CGFloat = 7.2
    var activeHeight: CGFloat = 14.5
    var trackRestOpacity: Double = 0.22
    var trackActiveOpacity: Double = 0.30
    var fillRestOpacity: Double = 0.68
    var fillActiveOpacity: Double = 1.0
    var crossfadeGlow: CGFloat = 0.0
    var crossfadeShimmerPhase: CGFloat = 0.0

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(activeAmount, AnimatablePair(stretchPx, overRatio)) }
        set {
            activeAmount = newValue.first
            stretchPx = newValue.second.first
            overRatio = newValue.second.second
        }
    }

    var body: some View {
        let bleed: CGFloat = 24
        Canvas { context, size in
            let w = max(size.width - bleed * 2, 1)
            let midY = size.height * 0.5
            let t = activeAmount
            let barH = max(4.0, restHeight + (activeHeight - restHeight) * t)
            let sx = (1.0 + 0.036 * t) + abs(stretchPx) / w
            let sy = max(0.75, 1.0 - 0.16 * overRatio)
            let tx = stretchPx * 0.5

            let drawnW = w * sx
            let drawnH = barH * sy
            let x = bleed + (w - drawnW) * 0.5 + tx
            let y = midY - drawnH * 0.5
            let rect = CGRect(x: x, y: y, width: drawnW, height: drawnH)
            let radius = drawnH * 0.5
            let capsule = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)

            let trackOp = max(0.0, min(1.0, trackRestOpacity + (trackActiveOpacity - trackRestOpacity) * Double(t)))
            let fillOp = max(0.0, min(1.0, fillRestOpacity + (fillActiveOpacity - fillRestOpacity) * Double(t)))
            let pct = max(0.0, min(1.0, progress))
            let fillWidth = max(0.0, drawnW * pct)
            let fillRect = CGRect(x: rect.minX, y: rect.minY, width: fillWidth, height: drawnH)

            if crossfadeGlow > 0.01 && fillWidth > 1.0 {
                let glowShape = Path(roundedRect: fillRect, cornerRadius: radius, style: .continuous)
                context.drawLayer { layer in
                    layer.addFilter(.shadow(color: .white.opacity(0.82 * Double(crossfadeGlow)), radius: 5, x: 0, y: 0))
                    layer.addFilter(.shadow(color: .white.opacity(0.44 * Double(crossfadeGlow)), radius: 10, x: 0, y: 0))
                    layer.fill(glowShape, with: .color(.white.opacity(0.32 * Double(crossfadeGlow))))
                }
            }

            context.fill(capsule, with: .color(.white.opacity(trackOp)))

            var fillCtx = context
            fillCtx.clip(to: capsule)
            fillCtx.fill(Path(fillRect), with: .color(.white.opacity(fillOp)))
            if crossfadeGlow > 0.01 && fillWidth > 6.0 {
                let beamW = max(28.0, min(drawnW * 0.34, 96.0))
                let beamX = rect.minX - beamW + (fillWidth + beamW) * crossfadeShimmerPhase
                let beamRect = CGRect(x: beamX, y: rect.minY, width: beamW, height: drawnH)
                let beamGrad = Gradient(stops: [
                    .init(color: .white.opacity(0.0), location: 0.0),
                    .init(color: .white.opacity(0.55 * Double(crossfadeGlow)), location: 0.5),
                    .init(color: .white.opacity(0.0), location: 1.0)
                ])
                fillCtx.clip(to: Path(fillRect))
                fillCtx.fill(
                    Path(beamRect),
                    with: .linearGradient(
                        beamGrad,
                        startPoint: CGPoint(x: beamRect.minX, y: beamRect.midY),
                        endPoint: CGPoint(x: beamRect.maxX, y: beamRect.midY)
                    )
                )
            }
        }
        .padding(.horizontal, -bleed)
        .allowsHitTesting(false)
    }
}

// MARK: - Isolated Progress Bar (observes ONLY PlaybackClock so Menus/Background never rebuild at 4Hz)
private struct NowPlayingProgressBar: View {
    @ObservedObject var clock: PlaybackClock
    @ObservedObject private var lyricsService = LyricsService.shared
    let trackID: String
    let duration: Double
    let isCrossfading: Bool
    var trackRestOpacity: Double = 0.22
    var trackActiveOpacity: Double = 0.30
    var fillRestOpacity: Double = 0.68
    var fillActiveOpacity: Double = 1.0
    var barRestHeight: CGFloat = 7.2
    var barActiveHeight: CGFloat = 14.5
    var barsBlend: BlendMode = .plusLighter
    var textBlend: BlendMode = .plusLighter
    var timeOpacity: Double = 0.62
    @Binding var isDragging: Bool
    var onSeek: (Double) -> Void

    @State private var dragStartTime: Double?
    @State private var dragTrackID: String?
    @State private var pendingSeekTime: Double?
    @State private var dragValue: Double = 0
    @State private var progStretchPx: CGFloat = 0
    @State private var progOverRatio: CGFloat = 0
    @State private var progEdge: Int = 0
    @State private var lastTranslationX: CGFloat = 0

    private let restHeight: CGFloat = 7.2
    private let activeHeight: CGFloat = 14.5

    var body: some View {
        let total = max(duration, 1)
        let current = isDragging ? dragValue : (pendingSeekTime ?? clock.currentTime)
        let progress = min(max(current / total, 0), 1)
        let remaining = max(total - current, 0)

        GeometryReader { barGeo in
            let width = max(barGeo.size.width, 1)
            let active = isDragging
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isCrossfading)) { timeline in
                let tRef = timeline.date.timeIntervalSinceReferenceDate
                let phase = tRef.truncatingRemainder(dividingBy: 2.0) / 2.0
                let wave = 0.5 - 0.5 * cos(phase * 2.0 * .pi)
                let glow = isCrossfading ? CGFloat(0.28 + 0.67 * wave) : 0.0
                let shimmerPhase = isCrossfading ? CGFloat(tRef.truncatingRemainder(dividingBy: 1.85) / 1.85) : 0.0
                UnifiedScrubberBar(
                    progress: CGFloat(progress),
                    activeAmount: active ? 1.0 : 0.0,
                    stretchPx: progStretchPx,
                    overRatio: progOverRatio,
                    restHeight: barRestHeight,
                    activeHeight: barActiveHeight,
                    trackRestOpacity: trackRestOpacity,
                    trackActiveOpacity: trackActiveOpacity,
                    fillRestOpacity: fillRestOpacity,
                    fillActiveOpacity: fillActiveOpacity,
                    crossfadeGlow: glow,
                    crossfadeShimmerPhase: shimmerPhase
                )
            }
            .blendMode(barsBlend)
            .animation(.timingCurve(0.22, 1.08, 0.32, 1.0, duration: active ? 0.32 : 0.42), value: active)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                ScrubberTouchOverlay(
                    onBegan: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let startAt = pendingSeekTime ?? clock.currentTime
                        lastTranslationX = 0
                        dragStartTime = startAt
                        dragTrackID = trackID
                        dragValue = startAt
                        progEdge = 0
                        isDragging = true
                    },
                    onMoved: { dx, w in
                        lastTranslationX = dx
                        let base = dragStartTime ?? clock.currentTime
                        let rawPct = (base / total) + Double(dx / max(w, 1))
                        let clampedPct = min(max(rawPct, 0.0), 1.0)
                        dragValue = clampedPct * total

                        if rawPct > 1.0 {
                            let over = CGFloat(rawPct - 1.0) * max(w, 1)
                            let ratio = 1.0 - exp(-over / 58.0)
                            progOverRatio = ratio
                            progStretchPx = 11.0 * ratio
                            if progEdge != 1 {
                                progEdge = 1
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            }
                        } else if rawPct < 0.0 {
                            let over = CGFloat(-rawPct) * max(w, 1)
                            let ratio = 1.0 - exp(-over / 58.0)
                            progOverRatio = ratio
                            progStretchPx = -11.0 * ratio
                            if progEdge != -1 {
                                progEdge = -1
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            }
                        } else {
                            progOverRatio = 0
                            progStretchPx = 0
                            progEdge = 0
                        }
                    },
                    onEnded: { cancelled in
                        let movedDist = abs(lastTranslationX)
                        let target = dragValue
                        dragStartTime = nil
                        progEdge = 0
                        progStretchPx = 0
                        progOverRatio = 0
                        isDragging = false
                        // Si la canción cambió mientras arrastrabas, no saltar en la nueva
                        if !cancelled && movedDist > 1.5 && dragTrackID == trackID {
                            pendingSeekTime = target
                            onSeek(target)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                if pendingSeekTime == target {
                                    pendingSeekTime = nil
                                }
                            }
                        } else {
                            pendingSeekTime = nil
                        }
                    }
                )
            }
        }
        .frame(height: 40)
        .overlay(alignment: .top) {
            ZStack {
                HStack {
                    Text(Self.formatTime(current))
                    Spacer()
                    Text("-\(Self.formatTime(remaining))")
                }
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(timeOpacity))
                .blendMode(textBlend)

                if isCrossfading {
                    CrossfadePulseBadge()
                        .blendMode(textBlend)
                        .transition(
                            .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 4)),
                                removal: .opacity.combined(with: .offset(y: 2))
                            )
                        )
                }
            }
            .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.42), value: isCrossfading)
            .offset(y: 33)
            .allowsHitTesting(false)
        }
        .onChange(of: trackID) { _, _ in
            pendingSeekTime = nil
            dragStartTime = nil
        }
        .onChange(of: self.clock.currentTime) { _, newTime in
            if let pending = pendingSeekTime, abs(newTime - pending) < 0.55 {
                pendingSeekTime = nil
            }
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Equatable Menu Wrappers (prevent flicker on unrelated state changes)
private struct NowPlayingArtistMenu: View, Equatable {
    let trackID: String
    let title: String
    let artist: String
    let collectionTitle: String
    let goToAlbumLabel: String
    let goToArtistLabel: String
    var titleOpacity: Double = 1.0
    var artistOpacity: Double = 0.68
    var titleFontSize: CGFloat = 18.5
    var artistFontSize: CGFloat = 17.5
    var titleFontWeight: Font.Weight = .bold
    var artistFontWeight: Font.Weight = .medium
    var textBlend: BlendMode = .plusLighter
    var isExplicit: Bool = false
    var onGoToAlbum: () -> Void
    var onGoToArtist: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.trackID == rhs.trackID &&
        lhs.title == rhs.title &&
        lhs.artist == rhs.artist &&
        lhs.collectionTitle == rhs.collectionTitle &&
        lhs.goToAlbumLabel == rhs.goToAlbumLabel &&
        lhs.goToArtistLabel == rhs.goToArtistLabel &&
        lhs.titleOpacity == rhs.titleOpacity &&
        lhs.artistOpacity == rhs.artistOpacity &&
        lhs.titleFontSize == rhs.titleFontSize &&
        lhs.artistFontSize == rhs.artistFontSize &&
        lhs.titleFontWeight == rhs.titleFontWeight &&
        lhs.artistFontWeight == rhs.artistFontWeight &&
        lhs.textBlend == rhs.textBlend &&
        lhs.isExplicit == rhs.isExplicit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MarqueeText(
                text: title,
                font: .system(size: titleFontSize, weight: titleFontWeight),
                color: .white.opacity(titleOpacity),
                blendMode: textBlend,
                showExplicitBadge: isExplicit
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: ceil(titleFontSize * 1.28))
            .inspectableLayout(id: "np.meta_title", label: "NowPlaying · Título", screen: "NowPlaying")

            // El texto visible va fuera del Menu para que blendMode tome el vibrancy real del fondo
            MarqueeText(
                text: artist,
                font: .system(size: artistFontSize, weight: artistFontWeight),
                color: Color.white.opacity(artistOpacity),
                blendMode: textBlend
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: ceil(artistFontSize * 1.28))
            .overlay(alignment: .leading) {
                Menu {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onGoToAlbum()
                    } label: {
                        Label {
                            Text(goToAlbumLabel)
                            if !collectionTitle.isEmpty {
                                Text(collectionTitle)
                            }
                        } icon: {
                            Image(systemName: "square.stack")
                        }
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onGoToArtist()
                    } label: {
                        Label {
                            Text(goToArtistLabel)
                            Text(artist)
                        } icon: {
                            Image(systemName: "music.mic")
                        }
                    }
                } label: {
                    Text(artist)
                        .font(.system(size: artistFontSize, weight: artistFontWeight))
                        .lineLimit(1)
                        .hidden()
                        .frame(height: ceil(artistFontSize * 1.28))
                        .contentShape(Rectangle())
                }
            }
            .inspectableLayout(id: "np.meta_artist", label: "NowPlaying · Artista", screen: "NowPlaying")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NowPlayingMoreMenu: View, Equatable {
    @EnvironmentObject private var userStore: UserStore

    let track: PlayableTrack
    let player: AudioPlayerManager
    let isFavorite: Bool
    let crossfadeEnabled: Bool
    let crossfadeDuration: Double
    var iconOpacity: Double = 1.0
    var iconsBlend: BlendMode = .normal
    var isVideoTrack: Bool = false
    var videoQuality: VideoQualityOption = .auto
    var videoQualityTitle: String? = nil
    var lyricsProviderTitle: String? = nil
    var onPlay: () -> Void
    var onAddToPlaylist: () -> Void
    var onChangeLyricsProvider: (() -> Void)? = nil
    var onSelectVideoQuality: ((VideoQualityOption) -> Void)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.track.id == rhs.track.id &&
        lhs.isFavorite == rhs.isFavorite &&
        lhs.crossfadeEnabled == rhs.crossfadeEnabled &&
        lhs.crossfadeDuration == rhs.crossfadeDuration &&
        lhs.iconOpacity == rhs.iconOpacity &&
        lhs.iconsBlend == rhs.iconsBlend &&
        lhs.isVideoTrack == rhs.isVideoTrack &&
        lhs.videoQuality == rhs.videoQuality &&
        lhs.videoQualityTitle == rhs.videoQualityTitle &&
        lhs.lyricsProviderTitle == rhs.lyricsProviderTitle
    }

    var body: some View {
        // El icono visible va fuera del Menu para conservar el mismo vibrancy que la estrella
        Image(systemName: "ellipsis")
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(Color.white.opacity(iconOpacity))
            .blendMode(iconsBlend)
            .frame(width: 34, height: 34)
            .overlay {
                Menu {
                    TrackMenuContent(
                        track: track,
                        player: player,
                        onPlay: onPlay,
                        onAddToPlaylist: onAddToPlaylist,
                        showPlayAction: false
                    )
                    .tint(.white)

                    if isVideoTrack, let onSelectVideoQuality {
                        Divider()
                        Menu {
                            Picker(
                                videoQualityTitle ?? "Calidad",
                                selection: Binding(
                                    get: { videoQuality },
                                    set: { onSelectVideoQuality($0) }
                                )
                            ) {
                                ForEach(VideoQualityOption.allCases) { option in
                                    Text(option.title(language: userStore.language))
                                        .tag(option)
                                }
                            }
                            .pickerStyle(.inline)
                        } label: {
                            Label(
                                "\(videoQualityTitle ?? "Calidad"): \(videoQuality.shortLabel(language: userStore.language))",
                                systemImage: "film.stack"
                            )
                        }
                    } else if !isVideoTrack {
                        if let onChangeLyricsProvider {
                            Divider()
                            Button {
                                onChangeLyricsProvider()
                            } label: {
                                Label(lyricsProviderTitle ?? "Proveedor de letras", systemImage: "quote.bubble")
                            }
                        }
                        if track.code == "yt" {
                            let curOffset = LyricsService.shared.syncOffset(for: track.id)
                            let isOffsetActive = abs(curOffset) >= 0.05
                            Menu {
                                Text(String(format: "Sincronización: %+.1f s", curOffset))
                                Divider()
                                Button {
                                    LyricsService.shared.adjustSyncOffset(by: 0.5, for: track.id)
                                } label: {
                                    Label("Adelantar letra (+0.5 s)", systemImage: "forward.frame")
                                }
                                Button {
                                    LyricsService.shared.adjustSyncOffset(by: -0.5, for: track.id)
                                } label: {
                                    Label("Atrasar letra (-0.5 s)", systemImage: "backward.frame")
                                }
                                Button {
                                    LyricsService.shared.adjustSyncOffset(by: 1.5, for: track.id)
                                } label: {
                                    Label("Adelantar (+1.5 s)", systemImage: "goforward")
                                }
                                Button {
                                    LyricsService.shared.adjustSyncOffset(by: -1.5, for: track.id)
                                } label: {
                                    Label("Atrasar (-1.5 s)", systemImage: "gobackward")
                                }
                                if isOffsetActive {
                                    Button(role: .destructive) {
                                        LyricsService.shared.resetSyncOffset(for: track.id)
                                    } label: {
                                        Label("Restablecer (0.0 s)", systemImage: "arrow.counterclockwise")
                                    }
                                }
                            } label: {
                                Label(
                                    isOffsetActive
                                        ? String(format: "Sincronización (%+.1f s)", curOffset)
                                        : "Sincronización de letra",
                                    systemImage: "timer"
                                )
                            }
                        }
                    }

                } label: {
                    Color.clear
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .menuOrder(.fixed)
            }
    }
}

// MARK: - Volume Icon Pose Keyframes (exact match to index.html)
private struct VolIconPose {
    var x: CGFloat = 0
    var s: CGFloat = 1
}

private let volPxScale: CGFloat = 0.246

@MainActor
private struct QueueDropDelegate: DropDelegate {
    let isActive: () -> Bool
    let onEnter: () -> Void
    let onDrop: () -> Void

    // Ignora arrastres que no vienen de la cola
    func validateDrop(info: DropInfo) -> Bool { isActive() }
    func dropEntered(info: DropInfo) { onEnter() }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        onDrop()
        return true
    }
}

private struct QueueIcon: Identifiable {
    let id: String
    let isCurrent: Bool
    let anchor: Anchor<CGRect>
}

private struct QueueIconKey: PreferenceKey {
    static var defaultValue: [QueueIcon] { [] }
    static func reduce(value: inout [QueueIcon], nextValue: () -> [QueueIcon]) {
        value.append(contentsOf: nextValue())
    }
}

// MARK: - Main NowPlayingView
private struct LegacyDismissDragModifier<G: Gesture>: ViewModifier {
    let isEnabled: Bool
    let gesture: G

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.simultaneousGesture(gesture)
        } else {
            content
        }
    }
}

/// Hooks into LNPopupController's native `LNPopupInteractionPanGestureRecognizer` via its public
/// forwarding delegate so drag-to-dismiss tracks the user's finger smoothly across the entire
/// player on iOS 26/27 (Xcode 27), instead of waiting for SwiftUI recognizers to fail.
private final class PopupInteractionGestureCoordinator: NSObject, UIGestureRecognizerDelegate {
    weak var attachedRecognizer: UIGestureRecognizer?
    var isScrollMode: Bool = false
    var isSliderDragging: Bool = false

    private func isInsideScrubber(_ view: UIView?) -> Bool {
        var current = view
        while let v = current {
            if v is ScrubberTouchUIView { return true }
            current = v.superview
        }
        return false
    }

    private func enclosingScrollView(for view: UIView?, in rootView: UIView?, point: CGPoint) -> UIScrollView? {
        guard let rootView else { return nil }
        let hit = rootView.hitTest(point, with: nil)
        var current = hit ?? view
        while let v = current {
            if let sv = v as? UIScrollView {
                return sv
            }
            if v === rootView { break }
            current = v.superview
        }
        return nil
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if isSliderDragging { return false }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let location = pan.location(in: pan.view)
        if let hit = pan.view?.hitTest(location, with: nil), isInsideScrubber(hit) {
            return false
        }
        let velocity = pan.velocity(in: pan.view)
        if abs(velocity.x) > abs(velocity.y) * 1.25 && abs(velocity.x) > 20 {
            return false
        }
        if velocity.y < -10 {
            return false
        }
        if isScrollMode, let sv = enclosingScrollView(for: pan.view, in: pan.view, point: location) {
            let atTop = sv.contentOffset.y <= -sv.adjustedContentInset.top + 2.0
            if !atTop {
                return false
            }
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if otherGestureRecognizer is ImmediateScrubberGestureRecognizer || isInsideScrubber(otherGestureRecognizer.view) {
            return true
        }
        if let name = otherGestureRecognizer.name, name.hasPrefix("undointeraction") {
            return false
        }
        if let sv = otherGestureRecognizer.view as? UIScrollView {
            let atTop = sv.contentOffset.y <= -sv.adjustedContentInset.top + 2.0
            return !atTop
        }
        // Do NOT wait for internal SwiftUI recognizers to fail (LNPopupController 4.6.7 defaults to YES here,
        // which blocks full-screen drag-to-dismiss on Xcode 27 / iOS 27).
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if otherGestureRecognizer is ImmediateScrubberGestureRecognizer || isInsideScrubber(otherGestureRecognizer.view) {
            return false
        }
        if let sv = otherGestureRecognizer.view as? UIScrollView {
            return sv.contentOffset.y <= -sv.adjustedContentInset.top + 2.0
        }
        return true
    }
}

private final class PopupInteractionAnchorView: UIView {
    let coordinator: PopupInteractionGestureCoordinator
    private var retryWorkItems: [DispatchWorkItem] = []

    init(coordinator: PopupInteractionGestureCoordinator) {
        self.coordinator = coordinator
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachIfNeeded()
        scheduleAttachRetries()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachIfNeeded()
    }

    func scheduleAttachRetries() {
        retryWorkItems.forEach { $0.cancel() }
        retryWorkItems.removeAll()
        // LNPopupController moves `popupInteractionGestureRecognizer` from popupBar.contentView to
        // viewForPopupInteractionGestureRecognizer AFTER the open animation completes.
        for delay in [0.10, 0.30, 0.60, 1.00] {
            let item = DispatchWorkItem { [weak self] in
                self?.attachIfNeeded()
            }
            retryWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func findPopupPanRecognizer(in root: UIView) -> UIGestureRecognizer? {
        if let recognizers = root.gestureRecognizers {
            for gr in recognizers {
                if NSStringFromClass(type(of: gr)).contains("LNPopupInteractionPan") {
                    return gr
                }
            }
        }
        return nil
    }

    func attachIfNeeded() {
        guard let window = self.window else { return }
        // 1. Walk up the superview chain first (covers viewForPopupInteractionGestureRecognizer & LNPopupContentView)
        var current: UIView? = self
        while let v = current {
            if let gr = findPopupPanRecognizer(in: v) {
                if coordinator.attachedRecognizer !== gr {
                    coordinator.attachedRecognizer = gr
                    gr.delegate = coordinator
                }
                return
            }
            current = v.superview
        }
        // 2. Fallback: walk down from the window root to catch sibling/wrapper hosting views in LNPopupUI 4.x
        func search(_ view: UIView, depth: Int) -> UIGestureRecognizer? {
            if depth > 6 { return nil }
            if let gr = findPopupPanRecognizer(in: view) {
                return gr
            }
            for sub in view.subviews {
                if let found = search(sub, depth: depth + 1) {
                    return found
                }
            }
            return nil
        }
        if let gr = search(window, depth: 0) {
            if coordinator.attachedRecognizer !== gr {
                coordinator.attachedRecognizer = gr
                gr.delegate = coordinator
            }
        }
    }
}

private struct PopupInteractionGestureBridge: UIViewRepresentable {
    var isPresented: Bool
    var isScrollMode: Bool
    var isSliderDragging: Bool

    func makeCoordinator() -> PopupInteractionGestureCoordinator {
        PopupInteractionGestureCoordinator()
    }

    func makeUIView(context: Context) -> PopupInteractionAnchorView {
        let v = PopupInteractionAnchorView(coordinator: context.coordinator)
        context.coordinator.isScrollMode = isScrollMode
        context.coordinator.isSliderDragging = isSliderDragging
        return v
    }

    func updateUIView(_ uiView: PopupInteractionAnchorView, context: Context) {
        context.coordinator.isScrollMode = isScrollMode
        context.coordinator.isSliderDragging = isSliderDragging
        uiView.attachIfNeeded()
        if isPresented {
            uiView.scheduleAttachRetries()
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @ObservedObject private var cal = NowPlayingCalibrator.shared
    @ObservedObject private var lyricsService = LyricsService.shared
    @EnvironmentObject private var userStore: UserStore
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    var isPresented: Bool = true
    var safeTop: CGFloat = 54
    var safeBottom: CGFloat = 34
    var onDragChanged: ((CGFloat) -> Void)? = nil
    var onDragEnded: ((CGFloat, CGFloat) -> Void)? = nil
    var onDismiss: (() -> Void)? = nil
    var onGoToAlbum: ((PlayableTrack) -> Void)? = nil
    var onGoToArtist: (() -> Void)? = nil

    private func closeNowPlaying() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    @Namespace private var artworkNS
    @State private var isDragging = false
    @State private var showFullscreenVideo = false
    @State private var showSpeedPopover = false
    @State private var speedRulerMode = false
    @State private var isDraggingVol = false
    @State private var volDragStart: Float?
    @State private var volDragValue: Float = 0
    @State private var volLastTranslationX: CGFloat = 0
    @State private var volStretchPx: CGFloat = 0
    @State private var volOverRatio: CGFloat = 0
    @State private var volEdge: Int = 0
    @State private var lastHwVolWrite: TimeInterval = 0
    @State private var showQueue = false
    @State private var queueHeaderCollapsed = false
    @State private var showQueueHistory = false
    @State private var showLyrics = false
    @State private var showLyricsProviderSheet = false
    /// Borde inferior real de la mini cabecera, medido en pantalla.
    @State private var miniHeaderBottom: CGFloat = 0
    @State private var progressBarTop: CGFloat = 0
    @State private var translateButtonFrame: CGRect = .zero
    @State private var syncButtonFrame: CGRect = .zero
    @State private var translationToastFrame: CGRect = .zero
    @State private var queueStaggerIn = false
    @State private var lyricsStaggerIn = false
    @State private var lyricsControlsHidden = false
    @State private var lyricsShowTranslation = false
    @State private var lyricsIsTranslating = false
    @State private var lyricsHasLoadedLines = false
    @State private var lyricsTranslationMessage: String? = nil
    @State private var lyricsTranslationToggleTick = 0
    @State private var bottomControlsHeight: CGFloat = 290
    @State private var draggingEntryID: String?
    @State private var lastQueueSwapTime: Date = .distantPast
    @State private var dragRowOffsetY: CGFloat = 0
    @State private var dragAccumulatedSteps: Int = 0
    @State private var isDismissDragging = false
    @State private var trackForPlaylist: PlayableTrack?
    @State private var volLowPopCount = 0
    @State private var volHighPopCount = 0
    @State private var animatedPlayerURL: URL?
    @State private var animatedTrackID: String?

    private func trackArtworkKey(for track: PlayableTrack) -> String {
        let cover = (track.coverURL ?? track.thumbURL)?.absoluteString ?? ""
        return "\(track.id)|\(track.collectionTitle)|\(cover)"
    }

    /// Returns the animated `.m3u8` URL ONLY for the currently playing track+edition,
    /// consulting the synchronous cache on frame 0 so skipping tracks immediately
    /// drops the previous video and avoids flashing a square cover for cached tracks.
    private var activeAnimatedPlayerURL: URL? {
        guard userStore.animatedArtworkMode != .off,
              let track = player.currentTrack else {
            return nil
        }
        if animatedTrackID == trackArtworkKey(for: track) {
            return animatedPlayerURL
        }
        return AnimatedArtworkService.cachedTallURLSync(
            artist: track.artist,
            album: track.collectionTitle,
            track: track.title,
            coverHint: (track.coverURL ?? track.thumbURL)?.absoluteString,
            trackID: track.id
        )
    }

    private var useExpandedPlayerHero: Bool {
        if player.isPlayingVideoTrack { return false }
        switch userStore.animatedArtworkMode {
        case .off:
            return false
        case .availableOnly:
            return activeAnimatedPlayerURL != nil
        case .forceExpanded:
            return true
        }
    }

    private let scrubberRestHeight: CGFloat = 7.2
    private let scrubberActiveHeight: CGFloat = 14.5

    var body: some View {
        GeometryReader { outerGeo in
            let topInset = max(safeTop, outerGeo.safeAreaInsets.top)
            let bottomInset = max(safeBottom, outerGeo.safeAreaInsets.bottom)
            let safeW = max(outerGeo.size.width, 320)
            let screenH = max(outerGeo.size.height, 480)
            let artworkSize = min(safeW - 44, max((screenH - topInset - bottomInset) * 0.46, 250))

            ZStack {
                // Single unified full-screen ambient background (pauses when hidden)
                DynamicAmbientBackground(
                    url: player.currentTrack?.coverURL ?? player.currentTrack?.thumbURL,
                    isAnimating: isPresented && player.isPlaying,
                    isCrossfading: player.isCrossfading,
                    tuning: useExpandedPlayerHero ? cal.playerAnimated : cal.playerNormal
                )
                .ignoresSafeArea()

                // Full-bleed expanded/animated artwork layer kept warm while Lyrics/Queue are open
                // so returning to the cover resumes instantly at full resolution with zero re-buffering.
                if let track = player.currentTrack, useExpandedPlayerHero {
                    let heroH = min(screenH * 0.64, safeW * 1.28)
                    let currentVideoURL = activeAnimatedPlayerURL
                    let isHeroShown = !showQueue && !showLyrics
                    ZStack(alignment: .top) {
                        ZStack(alignment: .top) {
                            DirectMirroredStaticArtwork(
                                url: track.coverURL ?? track.thumbURL,
                                reflectionHeight: 230
                            )
                            .id((track.coverURL ?? track.thumbURL)?.absoluteString ?? track.id)
                            .frame(width: safeW, height: heroH, alignment: .top)
                            .opacity(currentVideoURL != nil ? 0.0 : 1.0)

                            if let currentVideoURL {
                                DirectAnimatedArtworkVideo(
                                    url: currentVideoURL,
                                    isVisible: isPresented && isHeroShown,
                                    reflectionHeight: 230
                                )
                                .id(currentVideoURL.absoluteString)
                                .frame(width: safeW, height: heroH, alignment: .top)
                            }
                        }
                        .frame(width: safeW, height: heroH, alignment: .top)
                    }
                    .frame(width: safeW, height: screenH, alignment: .top)
                    .ignoresSafeArea(edges: .top)
                    .opacity(isHeroShown ? 1.0 : 0.0)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }

                if let track = player.currentTrack {
                    // Full-screen lyrics layer: spans right below the grabber all the way to the bottom edge of the screen!
                    NowPlayingLyricsView(
                        track: track,
                        clock: player.clock,
                        player: player,
                        duration: player.duration,
                        isVisible: showLyrics,
                        controlsHidden: lyricsControlsHidden,
                        bottomControlsHeight: bottomControlsHeight,
                        isPlaying: player.isPlaying,
                        isScrubbing: isDragging || player.isUserDraggingVolume,
                        headerBottom: miniHeaderBottom,
                        progressTop: progressBarTop,
                        translateButtonFrame: translateButtonFrame,
                        syncButtonFrame: syncButtonFrame,
                        translationToastFrame: translationToastFrame,
                        screenBottom: outerGeo.frame(in: .global).maxY,
                        containerWidth: outerGeo.size.width,
                        isFavorite: userStore.isFavorite(track.id),
                        crossfadeEnabled: userStore.crossfadeEnabled,
                        crossfadeDuration: userStore.crossfadeDuration,
                        titleOpacity: cal.titleOpacity,
                        artistOpacity: cal.artistOpacity,
                        starOpacity: cal.starOpacity,
                        moreBtnOpacity: cal.moreBtnOpacity,
                        textBlend: cal.textBlend.blendMode,
                        iconsBlend: cal.iconsBlend.blendMode,
                        staggerIn: lyricsStaggerIn,
                        showTranslation: $lyricsShowTranslation,
                        isTranslating: $lyricsIsTranslating,
                        hasLoadedLines: $lyricsHasLoadedLines,
                        translationMessage: $lyricsTranslationMessage,
                        translationToggleTick: lyricsTranslationToggleTick,
                        onToggleFavorite: {
                            userStore.toggleFavorite(track.id)
                        },
                        onPlay: {
                            if !player.isPlaying { player.togglePlayPause() }
                        },
                        onAddToPlaylist: {
                            trackForPlaylist = track
                        },
                        onSeek: { target in
                            player.seek(to: target)
                        },
                        onControlsHiddenChange: { hide in
                            if hide && !showLyrics { return }
                            guard lyricsControlsHidden != hide else { return }
                            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.32)) {
                                lyricsControlsHidden = hide
                            }
                        },
                        onClose: {
                            toggleLyrics()
                        }
                    )
                    .padding(.top, max(topInset, 44) + 36)
                    .frame(width: outerGeo.size.width, height: outerGeo.size.height, alignment: .top)
                    .opacity(showLyrics ? 1 : 0)
                    .allowsHitTesting(showLyrics)
                    .zIndex(0)
                }

                if let track = player.currentTrack {
                    VStack(spacing: 0) {
                        // Apple Music grabber cleanly below Dynamic Island / notch (wider drag zone)
                        Color.clear
                            .frame(height: 30)
                            .overlay(alignment: .bottom) {
                                let hideGrabberForVideo = useExpandedPlayerHero && activeAnimatedPlayerURL != nil && !showQueue && !showLyrics
                                Capsule()
                                    .fill(Color.white.opacity(cal.grabberOpacity))
                                    .blendMode(cal.iconsBlend.blendMode)
                                    .frame(width: cal.grabberWidth, height: cal.grabberHeight)
                                    .padding(.bottom, 6)
                                    .offset(y: cal.grabberOffsetY - 6.0)
                                    .opacity(hideGrabberForVideo ? 0 : 1)
                                    .animation(.easeInOut(duration: 0.25), value: hideGrabberForVideo)
                                    .inspectableLayout(id: "np.grabber", label: "NowPlaying · Rayita", screen: "NowPlaying")
                            }
                            .padding(.top, max(topInset, 44) + 6)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                closeNowPlaying()
                            }

                        // Top area: BOTH states host invisible matchedGeometryEffect source anchors
                        // while a single flying artwork sits in the overlay above them.
                        ZStack(alignment: .top) {
                            // Expanded artwork state
                            VStack(spacing: 0) {
                                Spacer(minLength: 14)

                                let artAdj = SavedLayout.adjustment(for: "np.artwork")
                                let heroSlotSide = artworkSize * cal.artworkScale * 1.12 * CGFloat(artAdj.scale)
                                let isVideoHero = player.isPlayingVideoTrack && !(showLyrics || showQueue)
                                ZStack {
                                    Color.clear
                                        .frame(
                                            width: isVideoHero ? outerGeo.size.width : heroSlotSide,
                                            height: isVideoHero ? (outerGeo.size.width * 9.0 / 16.0) : heroSlotSide
                                        )
                                        .matchedGeometryEffect(id: "big", in: artworkNS)
                                        .offset(
                                            x: isVideoHero ? 0 : CGFloat(artAdj.dx),
                                            y: isVideoHero ? 0 : (cal.artworkOffsetY - 5.5 + CGFloat(artAdj.dy))
                                        )
                                        .inspectableLayoutAnchor(id: "np.artwork", label: "NowPlaying · Portada", screen: "NowPlaying")
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            guard !showQueue && !showLyrics else { return }
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            player.togglePlayPause()
                                        }
                                }
                                .frame(width: outerGeo.size.width, height: heroSlotSide)

                                Spacer(minLength: 20)

                                metaRow(track: track)
                                    .padding(.horizontal, 26)
                                    .padding(.bottom, 22)
                                    .offset(y: cal.metaExtraDrop - 15.0)
                                    .inspectableLayout(id: "np.meta", label: "NowPlaying · Título y artista", screen: "NowPlaying")
                            }
                            .contentShape(Rectangle())
                            .opacity((showQueue || showLyrics) ? 0 : 1)
                            .allowsHitTesting(!showQueue && !showLyrics)

                            // Queue & shared mini-header (header stays visible for BOTH Queue AND Lyrics!)
                            queueSection(track: track)
                                .opacity((showQueue || showLyrics) ? 1 : 0)
                                .allowsHitTesting(showQueue || showLyrics)


                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                        if let err = player.playbackError {
                            Text(err)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.red.opacity(0.45), in: Capsule())
                                .padding(.horizontal, 26)
                                .padding(.bottom, 8)
                                .transition(.opacity)
                        }

                        let hideChrome = showLyrics && lyricsControlsHidden
                        VStack(spacing: 0) {
                        // Isolated progress bar (only subview observing PlaybackClock)
                        NowPlayingProgressBar(
                            clock: player.clock,
                            trackID: track.id,
                            duration: player.duration,
                            isCrossfading: player.isCrossfading,
                            trackRestOpacity: cal.barTrackRestOpacity,
                            trackActiveOpacity: cal.barTrackActiveOpacity,
                            fillRestOpacity: cal.barFillRestOpacity,
                            fillActiveOpacity: cal.barFillActiveOpacity,
                            barRestHeight: CGFloat(cal.barRestHeight),
                            barActiveHeight: CGFloat(cal.barActiveHeight),
                            barsBlend: cal.barsBlend.blendMode,
                            textBlend: cal.textBlend.blendMode,
                            timeOpacity: cal.timeOpacity,
                            isDragging: $isDragging,
                            onSeek: { target in
                                player.seek(to: target)
                            }
                        )
                        .padding(.horizontal, 26)
                        .modifier(GlobalFrameReader { frame in
                            // Con los controles escondidos la barra está fuera: no se guarda
                            if !(showLyrics && lyricsControlsHidden) { progressBarTop = frame.minY }
                        })
                        .offset(y: cal.progressBarOffsetY - 14.5)
                        .inspectableLayout(id: "np.scrubber", label: "NowPlaying · Barra tiempo", screen: "NowPlaying")
                        .padding(.bottom, 42)
                        .overlay(alignment: .bottom) {
                            if player.isPlayingVideoTrack {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
                                        player.isVideoModeActive.toggle()
                                        if player.isPlayingVideoTrack && showLyrics {
                                            showLyrics = false
                                        }
                                    }
                                } label: {
                                    Label(
                                        player.isVideoModeActive
                                            ? userStore.t("Desactivar video", "Turn Off Video", "Desativar vídeo")
                                            : userStore.t("Activar video", "Turn On Video", "Ativar vídeo"),
                                        systemImage: player.isVideoModeActive ? "tv.slash" : "tv"
                                    )
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.82))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 3.5)
                                    .background(.white.opacity(0.10), in: Capsule())
                                    .blendMode(.plusLighter)
                                }
                                .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.94))
                                .offset(y: cal.progressBarOffsetY - 43)
                            }
                        }

                        // Main transport controls
                        let showVideoExtras = player.isPlayingVideoTrack
                        HStack(spacing: showVideoExtras ? 0 : 42) {
                            if showVideoExtras {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    speedRulerMode = false
                                    showSpeedPopover.toggle()
                                } label: {
                                    Text(formatSpeedLabel(player.playbackRate))
                                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.white.opacity(showSpeedPopover ? 1.0 : 0.88))
                                        .blendMode(cal.iconsBlend.blendMode)
                                        .frame(width: 44, height: 40)
                                }
                                .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.88))
                                .popover(isPresented: $showSpeedPopover, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                                    VideoSpeedPopover(
                                        rate: player.playbackRate,
                                        rulerMode: $speedRulerMode,
                                        onChange: { player.setPlaybackRate($0) }
                                    )
                                    .presentationCompactAdaptation(.popover)
                                }
                                Spacer(minLength: 8)
                            }
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.previousTrack()
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 32, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .blendMode(cal.iconsBlend.blendMode)
                                    .frame(width: 48, height: 48)
                            }
                            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.84))
                            if showVideoExtras { Spacer(minLength: 10) }

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.togglePlayPause()
                            } label: {
                                ZStack {
                                    if player.isBuffering {
                                        ProgressView()
                                            .progressViewStyle(.circular)
                                            .tint(.white)
                                            .scaleEffect(1.3)
                                    } else {
                                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: 46, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .blendMode(cal.iconsBlend.blendMode)
                                            .contentTransition(.symbolEffect(.replace))
                                    }
                                }
                                .frame(width: 64, height: 64)
                            }
                            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.82))
                            if showVideoExtras { Spacer(minLength: 10) }

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.nextTrack(userInitiated: true)
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 32, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .blendMode(cal.iconsBlend.blendMode)
                                    .frame(width: 48, height: 48)
                            }
                            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.84))

                            if showVideoExtras {
                                Spacer(minLength: 8)
                                // El icono visible va fuera del Menu para evitar el destello/cuadro de vibrancy (igual que ellipsis)
                                Image(systemName: player.sleepTimerMinutes != 0 ? "moon.zzz.fill" : "moon.zzz")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(player.sleepTimerMinutes != 0 ? 1.0 : 0.82))
                                    .blendMode(cal.iconsBlend.blendMode)
                                    .frame(width: 44, height: 40)
                                    .overlay {
                                        Menu {
                                            Button {
                                                player.setSleepTimer(minutes: -1)
                                            } label: {
                                                if player.sleepTimerMinutes == -1 {
                                                    Label(userStore.t("Al finalizar el video", "When video ends", "Ao finalizar o vídeo"), systemImage: "checkmark")
                                                } else {
                                                    Text(userStore.t("Al finalizar el video", "When video ends", "Ao finalizar o vídeo"))
                                                }
                                            }
                                            ForEach([60, 45, 30, 15, 10, 5], id: \.self) { mins in
                                                let label = mins == 60
                                                    ? userStore.t("1 hora", "1 hour", "1 hora")
                                                    : userStore.t("\(mins) minutos", "\(mins) minutes", "\(mins) minutos")
                                                Button {
                                                    player.setSleepTimer(minutes: mins)
                                                } label: {
                                                    if player.sleepTimerMinutes == mins {
                                                        Label(label, systemImage: "checkmark")
                                                    } else {
                                                        Text(label)
                                                    }
                                                }
                                            }
                                            Divider()
                                            Button {
                                                player.setSleepTimer(minutes: 0)
                                            } label: {
                                                if player.sleepTimerMinutes == 0 {
                                                    Label(userStore.t("Desactivado", "Off", "Desativado"), systemImage: "checkmark")
                                                } else {
                                                    Text(userStore.t("Desactivado", "Off", "Desativado"))
                                                }
                                            }
                                        } label: {
                                            Color.clear
                                                .frame(width: 40, height: 40)
                                                .clipShape(Circle())
                                                .contentShape(Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .menuIndicator(.hidden)
                                    }
                                    .accessibilityLabel(userStore.t("Temporizador de sueño", "Sleep timer", "Temporizador de sono"))
                            }
                        }
                        .padding(.horizontal, showVideoExtras ? 24 : 0)
                        .opacity(cal.transportOpacity)
                        .offset(y: -10.0)
                        .inspectableLayout(id: "np.controls", label: "NowPlaying · Controles", screen: "NowPlaying")
                        .padding(.bottom, 42)

                        // Volume bar with exact SVG speaker shapes & staggered wave ripples
                        volumeBar
                            .padding(.horizontal, 26)
                            .offset(y: cal.volumeBarOffsetY - 10.0)
                            .inspectableLayout(id: "np.volume", label: "NowPlaying · Barra volumen", screen: "NowPlaying")
                            .padding(.bottom, 22)

                        // Bottom 3-button footer (Lyrics, AirPlay/Output, Queue)
                        let lyricsDisabledForVideo = player.isPlayingVideoTrack
                        HStack(spacing: 0) {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                toggleLyrics()
                            } label: {
                                Group {
                                    if showLyrics && !lyricsDisabledForVideo {
                                        ZStack {
                                            Circle()
                                                .fill(Color.white.opacity(0.88))
                                            Image(systemName: "quote.bubble.fill")
                                                .font(.system(size: 20, weight: .semibold))
                                                .blendMode(.destinationOut)
                                        }
                                        .compositingGroup()
                                    } else {
                                        Image(systemName: "quote.bubble")
                                            .font(.system(size: 21, weight: .semibold))
                                            .foregroundStyle(Color.white.opacity(lyricsDisabledForVideo ? 0.28 : cal.queueBtnOpacity))
                                    }
                                }
                                .frame(width: 42, height: 42)
                            }
                            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.88))
                            .disabled(lyricsDisabledForVideo)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel(userStore.t("Letras", "Lyrics", "Letras"))

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                AirPlayPickerBridge.present()
                            } label: {
                                Image(systemName: player.audioOutputIcon)
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundStyle(Color.white.opacity(cal.airplayOpacity))
                                    .frame(width: 48, height: 42)
                                    .overlay(alignment: .bottom) {
                                        if !player.audioOutputName.isEmpty {
                                            Text(player.audioOutputName)
                                                .font(.system(size: 11.5, weight: .semibold))
                                                .foregroundStyle(Color.white.opacity(cal.airplayOpacity))
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                                .frame(width: 200)
                                                .offset(y: 22)
                                        }
                                    }
                            }
                            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.88))
                            .frame(maxWidth: .infinity)

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                toggleQueue()
                            } label: {
                                Group {
                                    if showQueue {
                                        ZStack {
                                            Circle()
                                                .fill(Color.white.opacity(0.88))
                                            Image(systemName: "list.bullet")
                                                .font(.system(size: 21, weight: .semibold))
                                                .blendMode(.destinationOut)
                                        }
                                        .compositingGroup()
                                    } else {
                                        Image(systemName: "list.bullet")
                                            .font(.system(size: 21, weight: .semibold))
                                            .foregroundStyle(Color.white.opacity(cal.queueBtnOpacity))
                                    }
                                }
                                .frame(width: 42, height: 42)
                            }
                            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.88))
                            .frame(maxWidth: .infinity)
                        }
                        .blendMode(cal.iconsBlend.blendMode)
                        .frame(maxWidth: cal.bottomIconsWidth)
                        .offset(y: cal.bottomIconsOffsetY - 6)
                        .padding(.bottom, max(bottomInset, 28) + 14)
                        }
                        .background(
                            GeometryReader { g in
                                Color.clear
                                    .onAppear {
                                        if g.size.height > 120 {
                                            bottomControlsHeight = g.size.height
                                        }
                                    }
                                    .onChange(of: g.size.height) { _, h in
                                        if h > 120 && abs(bottomControlsHeight - h) > 2 {
                                            bottomControlsHeight = h
                                        }
                                    }
                            }
                        )
                        .contentShape(Rectangle())
                        .opacity(hideChrome ? 0 : 1)
                        .offset(y: hideChrome ? 180 : 0)
                        .allowsHitTesting(!hideChrome)
                        .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34), value: hideChrome)
                        .zIndex(2)
                    }
                    .frame(width: outerGeo.size.width, height: outerGeo.size.height)
                    .overlay(alignment: .bottomLeading) {
                        if showLyrics && lyricsHasLoadedLines {
                            let hideBtn = showLyrics && lyricsControlsHidden
                            let btnBottomPad = progressBarTop > 0
                                ? max(0, outerGeo.frame(in: .global).maxY - progressBarTop) + 22
                                : (bottomControlsHeight + 22)
                            Button {
                                lyricsTranslationToggleTick += 1
                            } label: {
                                Group {
                                    if lyricsShowTranslation && !lyricsIsTranslating {
                                        if #available(iOS 26.0, *) {
                                            ZStack {
                                                Circle()
                                                    .fill(Color.white.opacity(0.86))
                                                Image(systemName: "translate")
                                                    .font(.system(size: 17, weight: .semibold))
                                                    .blendMode(.destinationOut)
                                            }
                                            .compositingGroup()
                                            .frame(width: 42, height: 42)
                                            .glassEffect(.clear.interactive(), in: Circle())
                                        } else {
                                            ZStack {
                                                Circle()
                                                    .fill(Color.white.opacity(0.88))
                                                Image(systemName: "translate")
                                                    .font(.system(size: 16, weight: .semibold))
                                                    .blendMode(.destinationOut)
                                            }
                                            .compositingGroup()
                                            .frame(width: 38, height: 38)
                                            .blendMode(cal.iconsBlend.blendMode)
                                        }
                                    } else {
                                        if #available(iOS 26.0, *) {
                                            Group {
                                                if lyricsIsTranslating {
                                                    ProgressView()
                                                        .progressViewStyle(.circular)
                                                        .tint(.white)
                                                        .scaleEffect(0.78)
                                                } else {
                                                    Image(systemName: "translate")
                                                        .font(.system(size: 17, weight: .semibold))
                                                        .foregroundStyle(.white.opacity(0.96))
                                                }
                                            }
                                            .frame(width: 42, height: 42)
                                            .glassEffect(.clear.interactive(), in: Circle())
                                        } else {
                                            ZStack {
                                                Circle()
                                                    .fill(Color.white.opacity(0.22))
                                                if lyricsIsTranslating {
                                                    ProgressView()
                                                        .progressViewStyle(.circular)
                                                        .tint(Color.white.opacity(0.92))
                                                        .scaleEffect(0.75)
                                                } else {
                                                    Image(systemName: "translate")
                                                        .font(.system(size: 16, weight: .semibold))
                                                        .foregroundStyle(Color.white.opacity(0.92))
                                                }
                                            }
                                            .frame(width: 38, height: 38)
                                            .blendMode(cal.iconsBlend.blendMode)
                                        }
                                    }
                                }
                                .contentShape(Circle())
                            }
                            .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.88))
                            .disabled(lyricsIsTranslating)
                            .accessibilityLabel(userStore.t(
                                lyricsShowTranslation ? "Ocultar traducción" : "Traducir letra",
                                lyricsShowTranslation ? "Hide translation" : "Translate lyrics",
                                lyricsShowTranslation ? "Ocultar tradução" : "Traduzir letra"
                            ))
                            .modifier(GlobalFrameReader { frame in
                                if !hideBtn {
                                    translateButtonFrame = frame
                                }
                            })
                            .overlay(alignment: .bottomLeading) {
                                if let msg = lyricsTranslationMessage {
                                    Text(msg)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.white.opacity(0.92))
                                        .fixedSize()
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .modifier(LyricsLiquidGlassCapsuleModifier(fallbackBlend: cal.iconsBlend.blendMode))
                                        .modifier(GlobalFrameReader { frame in
                                            if !hideBtn {
                                                translationToastFrame = frame
                                            }
                                        })
                                        .padding(.bottom, 48)
                                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                                }
                            }
                            .onChange(of: lyricsTranslationMessage) { _, newValue in
                                if newValue == nil {
                                    translationToastFrame = .zero
                                }
                            }
                            .padding(.leading, 26)
                            .padding(.bottom, btnBottomPad)
                            .opacity(hideBtn ? 0 : 1)
                            .offset(y: hideBtn ? 180 : 0)
                            .allowsHitTesting(!hideBtn)
                            .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34), value: hideBtn)
                            .animation(.easeOut(duration: 0.22), value: lyricsShowTranslation)
                            .animation(.easeOut(duration: 0.20), value: lyricsTranslationMessage)
                        }
                    }

                    .background(
                        PopupInteractionGestureBridge(
                            isPresented: isPresented,
                            isScrollMode: showQueue || showLyrics,
                            isSliderDragging: isDragging || isDraggingVol
                        )
                    )
                    .zIndex(1)
                    .modifier(LegacyDismissDragModifier(isEnabled: onDismiss == nil, gesture: dismissDragGesture))
                    // Single flying hero artwork (matches bmToggleQueue in index.html)
                    .overlay(alignment: .topLeading) {
                        let isVideoHeroOverlay = player.isPlayingVideoTrack && !(showLyrics || showQueue)
                        let isShowingInlineVideo = isVideoHeroOverlay && player.isVideoModeActive
                        ZStack {
                            if isVideoHeroOverlay {
                                let videoW = outerGeo.size.width
                                let videoH = videoW * 9.0 / 16.0
                                let edgeToEdge = isShowingInlineVideo && player.isPlaying
                                let visualScale: CGFloat = edgeToEdge ? 1.0 : (player.isPlaying ? 0.90 : 0.78)
                                Group {
                                    if isShowingInlineVideo, let videoPlayer = player.activeVideoPlayer {
                                        NowPlayingVideoPlayerView(
                                            player: videoPlayer,
                                            manager: player,
                                            allowAutoPiP: player.isVideoModeActive
                                        )
                                    } else {
                                        ZStack {
                                            CachedCoverImage(url: track.coverURL ?? track.thumbURL, cornerRadius: 0)
                                                .id(track.id)
                                            if isShowingInlineVideo && player.isBuffering {
                                                ProgressView()
                                                    .tint(.white)
                                                    .scaleEffect(1.1)
                                            }
                                        }
                                    }
                                }
                                .frame(width: videoW, height: videoH)
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: edgeToEdge ? 0 : 10, style: .circular))
                                .scaleEffect(visualScale)
                                .shadow(
                                    color: .black.opacity(edgeToEdge ? 0 : 0.35),
                                    radius: edgeToEdge ? 0 : 18,
                                    x: 0,
                                    y: edgeToEdge ? 0 : 10
                                )
                                .animation(.spring(response: 0.42, dampingFraction: 0.86), value: player.isPlaying)
                                .animation(.spring(response: 0.38, dampingFraction: 0.86), value: isShowingInlineVideo)
                                .frame(width: videoW, height: videoH)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    if isShowingInlineVideo, player.activeVideoPlayer != nil {
                                        showFullscreenVideo = true
                                    } else {
                                        player.togglePlayPause()
                                    }
                                }
                                .transition(.opacity)
                            } else {
                                CachedCoverImage(url: track.coverURL ?? track.thumbURL, cornerRadius: 0)
                                    .id(track.id)
                                    .transition(.opacity)
                                    .clipShape(RoundedRectangle(cornerRadius: (showQueue || showLyrics) ? 6 : 10, style: .circular))
                                AnimatedArtworkOverlay(
                                    artist: track.artist,
                                    album: track.collectionTitle,
                                    trackTitle: track.title,
                                    enabled: userStore.animatedArtworkMode != .off && !showLyrics && !showQueue && !player.isPlayingVideoTrack,
                                    isVisible: isPresented && !showLyrics && !showQueue && !player.isPlayingVideoTrack
                                )
                                .clipShape(RoundedRectangle(cornerRadius: (showQueue || showLyrics) ? 6 : 10, style: .circular))
                            }
                        }
                        .animation(.timingCurve(0.25, 0.1, 0.25, 1.0, duration: player.isCrossfading ? 0.95 : 0.35), value: track.id)
                            .scaleEffect((!(showQueue || showLyrics) && !player.isPlaying && !isVideoHeroOverlay) ? cal.artworkPausedScale : 1.0)
                            .shadow(
                                color: isVideoHeroOverlay ? .clear : .black.opacity((showQueue || showLyrics) ? 0.36 : (player.isPlaying ? cal.artworkShadowOpacity : cal.artworkShadowOpacity * 0.72)),
                                radius: (showQueue || showLyrics) ? 10 : (player.isPlaying ? cal.artworkShadowRadius : cal.artworkShadowRadius * 0.65),
                                x: 0,
                                y: (showQueue || showLyrics) ? 4 : (player.isPlaying ? cal.artworkShadowY : cal.artworkShadowY * 0.55)
                            )
                            .offset(
                                x: (showQueue || showLyrics || isVideoHeroOverlay) ? 0 : CGFloat(SavedLayout.adjustment(for: "np.artwork").dx),
                                y: (showQueue || showLyrics || isVideoHeroOverlay) ? 0 : (cal.artworkOffsetY - 5.5 + CGFloat(SavedLayout.adjustment(for: "np.artwork").dy))
                            )
                            .opacity((useExpandedPlayerHero && !(showQueue || showLyrics)) ? 0.0 : ((showQueue && (queueHeaderCollapsed || showQueueHistory)) ? 0.0 : 1.0))
                            .matchedGeometryEffect(id: (showQueue || showLyrics) ? "thumb" : "big", in: artworkNS, isSource: false)
                            .popupTransitionTarget()
                            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: player.isPlaying)
                            .allowsHitTesting(player.isPlayingVideoTrack && !(showLyrics || showQueue))
                    }
                } else {
                    Button(userStore.t("Cerrar", "Close", "Fechar")) {
                        closeNowPlaying()
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: outerGeo.size.width, height: outerGeo.size.height)
            .fullScreenCover(isPresented: $showFullscreenVideo) {
                if let videoPlayer = player.activeVideoPlayer {
                    FullscreenVideoPlayerView(
                        player: videoPlayer,
                        allowAutoPiP: player.isVideoModeActive
                    )
                        .ignoresSafeArea()
                        .onAppear {
                            OrientationLock.allowLandscape()
                        }
                        .onDisappear {
                            OrientationLock.lockPortrait()
                        }
                }
            }
            // Calibrador visual (apagado: `NowPlayingCalibrator.isEnabled == false`).
            .overlay(alignment: .topTrailing) {
                if NowPlayingCalibrator.isEnabled {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            cal.isPanelOpen.toggle()
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 32, height: 32)
                            .background(Color.black.opacity(0.32), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6))
                    }
                    .padding(.top, max(topInset, 44) + 2)
                    .padding(.trailing, 18)
                }
            }
            .overlay {
                if NowPlayingCalibrator.isEnabled && cal.isPanelOpen {
                    CalibratorPanelOverlay(
                        cal: cal,
                        safeBottom: bottomInset,
                        initialTarget: useExpandedPlayerHero ? .playerAnimated : .playerNormal
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
        }
        .tint(.white)
        .onChange(of: player.currentTrack.map(trackArtworkKey)) { _, newKey in
            guard let newKey,
                  userStore.animatedArtworkMode != .off,
                  let track = player.currentTrack,
                  trackArtworkKey(for: track) == newKey else {
                animatedPlayerURL = nil
                animatedTrackID = newKey
                return
            }
            let cached = AnimatedArtworkService.cachedTallURLSync(
                artist: track.artist,
                album: track.collectionTitle,
                track: track.title,
                coverHint: (track.coverURL ?? track.thumbURL)?.absoluteString,
                trackID: track.id
            )
            animatedTrackID = newKey
            animatedPlayerURL = cached
        }
        .task(id: "\(userStore.animatedArtworkMode.rawValue)|\(player.currentTrack.map(trackArtworkKey) ?? "")") {
            guard userStore.animatedArtworkMode != .off,
                  let track = player.currentTrack else {
                animatedPlayerURL = nil
                animatedTrackID = nil
                return
            }
            let key = trackArtworkKey(for: track)
            let cached = AnimatedArtworkService.cachedTallURLSync(
                artist: track.artist,
                album: track.collectionTitle,
                track: track.title,
                coverHint: (track.coverURL ?? track.thumbURL)?.absoluteString,
                trackID: track.id
            )
            if animatedTrackID != key || animatedPlayerURL != cached {
                animatedTrackID = key
                animatedPlayerURL = cached
            }
            let resolved = await AnimatedArtworkService.shared.resolveTallURL(
                artist: track.artist,
                album: track.collectionTitle,
                track: track.title,
                coverHint: (track.coverURL ?? track.thumbURL)?.absoluteString,
                trackID: track.id
            )
            guard !Task.isCancelled else { return }
            if animatedTrackID != key || resolved != animatedPlayerURL {
                withAnimation(.easeInOut(duration: 0.3)) {
                    animatedTrackID = key
                    animatedPlayerURL = resolved
                }
            }

            // Preload the next track's animated artwork in the background (just like audio preload)
            let nextIdx = player.currentIndex + 1
            if nextIdx < player.queue.count {
                let nextTrack = player.queue[nextIdx]
                if trackArtworkKey(for: nextTrack) != key {
                    let nextCover = (nextTrack.coverURL ?? nextTrack.thumbURL)?.absoluteString
                    Task.detached(priority: .utility) {
                        _ = await AnimatedArtworkService.shared.resolveTallURL(
                            artist: nextTrack.artist,
                            album: nextTrack.collectionTitle,
                            track: nextTrack.title,
                            coverHint: nextCover,
                            trackID: nextTrack.id
                        )
                    }
                }
            }
        }
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
        .sheet(isPresented: $showLyricsProviderSheet) {
            if let track = player.currentTrack {
                LyricsProviderPickerSheet(track: track, duration: player.duration)
            }
        }
    }

    private func toggleQueue() {
        let next = !showQueue
        withAnimation(.timingCurve(0.24, 1.02, 0.36, 1.0, duration: 0.42)) {
            showQueue = next
            if next {
                showLyrics = false
                lyricsStaggerIn = false
                lyricsControlsHidden = false
            }
        }
        if next {
            queueStaggerIn = false
            queueHeaderCollapsed = false
            showQueueHistory = false
            withAnimation(.timingCurve(0.24, 1.02, 0.36, 1.0, duration: 0.38)) {
                queueStaggerIn = true
            }
        } else {
            queueStaggerIn = false
            queueHeaderCollapsed = false
            showQueueHistory = false
        }
    }

    private func toggleLyrics() {
        if !showLyrics && player.isPlayingVideoTrack { return }
        let next = !showLyrics
        withAnimation(.timingCurve(0.24, 1.02, 0.36, 1.0, duration: 0.42)) {
            showLyrics = next
            if next {
                showQueue = false
                queueStaggerIn = false
                queueHeaderCollapsed = false
                showQueueHistory = false
            }
        }
        if next {
            lyricsStaggerIn = false
            withAnimation(.timingCurve(0.24, 1.02, 0.36, 1.0, duration: 0.38)) {
                lyricsStaggerIn = true
            }
        } else {
            lyricsStaggerIn = false
            lyricsControlsHidden = false
        }
    }

    private var dismissDragGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                guard !isDragging, !isDraggingVol else { return }
                // En cola solo desde la barra superior (grabber/mini cabecera) para permitir deslizar y revelar el Historial
                let topLimit: CGFloat = showQueue ? 38 : 200
                guard (!showQueue && !showLyrics) || value.startLocation.y < topLimit else { return }
                if !isDismissDragging {
                    guard value.translation.height > 8,
                          value.translation.height > abs(value.translation.width) * 1.25 else { return }
                    isDismissDragging = true
                }
                onDragChanged?(max(0, value.translation.height))
            }
            .onEnded { value in
                guard isDismissDragging else { return }
                isDismissDragging = false
                let dy = max(0, value.translation.height)
                let vel = value.velocity.height
                if let onDragEnded {
                    onDragEnded(dy, vel)
                } else if dy > 105 || (dy > 45 && vel > 520) {
                    closeNowPlaying()
                }
            }
    }

    private func metaRow(track: PlayableTrack) -> some View {
        HStack(alignment: .center, spacing: 10) {
            NowPlayingArtistMenu(
                trackID: track.id,
                title: track.title,
                artist: track.artist,
                collectionTitle: track.collectionTitle,
                goToAlbumLabel: userStore.t("Ir al álbum", "Go to Album", "Ir para o álbum"),
                goToArtistLabel: userStore.t("Ir al artista", "Go to Artist", "Ir para o artista"),
                titleOpacity: cal.titleOpacity,
                artistOpacity: cal.artistOpacity,
                titleFontSize: CGFloat(cal.titleFontSize),
                artistFontSize: CGFloat(cal.artistFontSize),
                titleFontWeight: cal.titleFontWeight.fontWeight,
                artistFontWeight: cal.artistFontWeight.fontWeight,
                textBlend: cal.textBlend.blendMode,
                isExplicit: track.isExplicit == true,
                onGoToAlbum: { onGoToAlbum?(track) },
                onGoToArtist: { onGoToArtist?() }
            )
            .equatable()
            .id(track.id)
            .transition(
                .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 4)),
                    removal: .opacity.combined(with: .offset(y: -3))
                )
            )
            .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.42), value: track.id)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                userStore.toggleFavorite(track.id)
            } label: {
                Image(systemName: userStore.isFavorite(track.id) ? "star.fill" : "star")
                    .font(.system(size: 17.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(cal.starOpacity))
                    .blendMode(cal.iconsBlend.blendMode)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            NowPlayingMoreMenu(
                track: track,
                player: player,
                isFavorite: userStore.isFavorite(track.id),
                crossfadeEnabled: userStore.crossfadeEnabled,
                crossfadeDuration: userStore.crossfadeDuration,
                iconOpacity: cal.moreBtnOpacity,
                iconsBlend: cal.iconsBlend.blendMode,
                isVideoTrack: player.isPlayingVideoTrack,
                videoQuality: player.videoQuality,
                videoQualityTitle: userStore.t("Calidad", "Quality", "Qualidade"),
                lyricsProviderTitle: userStore.t("Proveedor de letras", "Lyrics provider", "Provedor de letras"),
                onPlay: {
                    if !player.isPlaying { player.togglePlayPause() }
                },
                onAddToPlaylist: { trackForPlaylist = track },
                onChangeLyricsProvider: { showLyricsProviderSheet = true },
                onSelectVideoQuality: { player.setVideoQuality($0) }
            )
            .equatable()
        }
    }

    private var volumeBar: some View {
        let vol = Double(min(max(isDraggingVol ? volDragValue : player.systemVolume, 0), 1))
        let overRight = volStretchPx > 0.1
        let overLeft = volStretchPx < -0.1
        let isVolActive = isDraggingVol
        let nudgeBase: CGFloat = isVolActive ? 4.0 : 0.0
        let edgeNudge: CGFloat = 4.0 + abs(volStretchPx) + 2.5 * volOverRatio
        let edgeScale: CGFloat = 1.16 + 0.12 * volOverRatio
        let lowOffsetX: CGFloat = overLeft ? -edgeNudge : (overRight ? -3.5 : -nudgeBase)
        let highOffsetX: CGFloat = overRight ? edgeNudge : (overLeft ? 3.5 : nudgeBase)
        let lowScale: CGFloat = overLeft ? edgeScale : (overRight ? 1.13 : (isVolActive ? 1.16 : 1.0))
        let highScale: CGFloat = overRight ? edgeScale : (overLeft ? 1.13 : (isVolActive ? 1.16 : 1.0))

        return HStack(spacing: 10) {
            // Exact low speaker SVG with bmVolBounceLow keyframe pop
            VolLowSpeakerShape()
                .fill(Color.white.opacity(isVolActive ? cal.barFillActiveOpacity : cal.speakerRestOpacity))
                .frame(width: 8.3, height: 12.2)
                .keyframeAnimator(initialValue: VolIconPose(), trigger: volLowPopCount) { v, p in
                    v.scaleEffect(p.s, anchor: .center)
                        .offset(x: p.x * volPxScale)
                } keyframes: { _ in
                    KeyframeTrack(\.x) {
                        CubicKeyframe(-3.2, duration: 0.58 * 0.35)
                        CubicKeyframe(0.9, duration: 0.58 * 0.33)
                        CubicKeyframe(0, duration: 0.58 * 0.32)
                    }
                    KeyframeTrack(\.s) {
                        CubicKeyframe(1.26, duration: 0.58 * 0.35)
                        CubicKeyframe(0.96, duration: 0.58 * 0.33)
                        CubicKeyframe(1.0, duration: 0.58 * 0.32)
                    }
                }
                .scaleEffect(lowScale)
                .offset(x: lowOffsetX)
                .blendMode(isVolActive ? cal.barsBlend.blendMode : cal.iconsBlend.blendMode)
                .frame(width: 9, height: 18, alignment: .leading)
                .animation(.timingCurve(0.22, 1.08, 0.32, 1.0, duration: 0.30), value: isVolActive)

            GeometryReader { barGeo in
                let width = max(barGeo.size.width, 1)
                UnifiedScrubberBar(
                    progress: CGFloat(vol),
                    activeAmount: isVolActive ? 1.0 : 0.0,
                    stretchPx: volStretchPx,
                    overRatio: volOverRatio,
                    restHeight: CGFloat(cal.barRestHeight),
                    activeHeight: CGFloat(cal.barActiveHeight),
                    trackRestOpacity: cal.barTrackRestOpacity,
                    trackActiveOpacity: cal.barTrackActiveOpacity,
                    fillRestOpacity: cal.barFillRestOpacity,
                    fillActiveOpacity: cal.barFillActiveOpacity
                )
                .blendMode(cal.barsBlend.blendMode)
                .animation(.timingCurve(0.22, 1.08, 0.32, 1.0, duration: isVolActive ? 0.32 : 0.42), value: isVolActive)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    ScrubberTouchOverlay(
                        onBegan: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.isUserDraggingVolume = true
                            volLastTranslationX = 0
                            volDragStart = player.systemVolume
                            volDragValue = player.systemVolume
                            volEdge = volDragValue <= 0.005 ? -1 : (volDragValue >= 0.995 ? 1 : 0)
                            isDraggingVol = true
                        },
                        onMoved: { dx, w in
                            volLastTranslationX = dx
                            let base = volDragStart ?? player.systemVolume
                            let rawVal = base + Float(dx / max(w, 1))
                            let next = min(max(rawVal, 0.0), 1.0)
                            volDragValue = next

                            let now = Date().timeIntervalSinceReferenceDate
                            if (now - lastHwVolWrite) >= 0.045 || next == 0.0 || next == 1.0 {
                                lastHwVolWrite = now
                                SystemVolumeBridge.setVolume(next)
                            }

                            if rawVal > 1.0 {
                                let over = CGFloat(rawVal - 1.0) * max(w, 1)
                                let ratio = 1.0 - exp(-over / 58.0)
                                volOverRatio = ratio
                                volStretchPx = 11.0 * ratio
                                if volEdge != 1 {
                                    volEdge = 1
                                    triggerVolEdgePop(low: false)
                                }
                            } else if rawVal < 0.0 {
                                let over = CGFloat(-rawVal) * max(w, 1)
                                let ratio = 1.0 - exp(-over / 58.0)
                                volOverRatio = ratio
                                volStretchPx = -11.0 * ratio
                                if volEdge != -1 {
                                    volEdge = -1
                                    triggerVolEdgePop(low: true)
                                }
                            } else {
                                volOverRatio = 0
                                volStretchPx = 0
                                if next <= 0.005 && volEdge != -1 {
                                    volEdge = -1
                                    triggerVolEdgePop(low: true)
                                } else if next >= 0.995 && volEdge != 1 {
                                    volEdge = 1
                                    triggerVolEdgePop(low: false)
                                } else if next > 0.005 && next < 0.995 {
                                    volEdge = 0
                                }
                            }
                        },
                        onEnded: { cancelled in
                            let finalVol = volDragValue
                            volDragStart = nil
                            volStretchPx = 0
                            volOverRatio = 0
                            isDraggingVol = false
                            if !cancelled {
                                player.systemVolume = finalVol
                                SystemVolumeBridge.setVolume(finalVol)
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                player.isUserDraggingVolume = false
                            }
                        }
                    )
                }
            }
            .frame(height: 40)

            // Exact high speaker SVG with cone + 3 staggered wave ripples
            ZStack {
                VolHighConeShape()
                    .fill(Color.white.opacity(isVolActive ? cal.barFillActiveOpacity : cal.speakerRestOpacity))
                    .keyframeAnimator(initialValue: VolIconPose(), trigger: volHighPopCount) { v, p in
                        v.scaleEffect(p.s, anchor: UnitPoint(x: 0.226, y: 0.5))
                            .offset(x: p.x * volPxScale)
                    } keyframes: { _ in
                        KeyframeTrack(\.x) {
                            CubicKeyframe(2.4, duration: 0.60 * 0.35)
                            CubicKeyframe(-0.7, duration: 0.60 * 0.33)
                            CubicKeyframe(0, duration: 0.60 * 0.32)
                        }
                        KeyframeTrack(\.s) {
                            CubicKeyframe(1.22, duration: 0.60 * 0.35)
                            CubicKeyframe(0.96, duration: 0.60 * 0.33)
                            CubicKeyframe(1.0, duration: 0.60 * 0.32)
                        }
                    }

                volWaveLayer(VolHighWave1Shape(), anchor: UnitPoint(x: 0.571, y: 0.5), duration: 0.62, delay: 0.0, active: isVolActive)
                volWaveLayer(VolHighWave2Shape(), anchor: UnitPoint(x: 0.705, y: 0.5), duration: 0.64, delay: 0.055, active: isVolActive)
                volWaveLayer(VolHighWave3Shape(), anchor: UnitPoint(x: 0.840, y: 0.5), duration: 0.66, delay: 0.11, active: isVolActive)
            }
            .frame(width: 18.3, height: 13.5)
            .scaleEffect(highScale)
            .offset(x: highOffsetX)
            .blendMode(isVolActive ? cal.barsBlend.blendMode : cal.iconsBlend.blendMode)
            .frame(width: 19, height: 18, alignment: .trailing)
            .animation(.timingCurve(0.22, 1.08, 0.32, 1.0, duration: 0.30), value: isVolActive)
        }
    }

    @ViewBuilder
    private func volWaveLayer<S: Shape>(_ shape: S, anchor: UnitPoint, duration d: Double, delay: Double, active: Bool) -> some View {
        shape
            .fill(Color.white.opacity(active ? cal.barFillActiveOpacity : cal.speakerRestOpacity))
            .keyframeAnimator(initialValue: VolIconPose(), trigger: volHighPopCount) { v, p in
                v.scaleEffect(p.s, anchor: anchor)
                    .offset(x: p.x * volPxScale)
            } keyframes: { _ in
                KeyframeTrack(\.x) {
                    LinearKeyframe(0, duration: max(delay, 0.001))
                    CubicKeyframe(3.8, duration: d * 0.36)
                    CubicKeyframe(-0.8, duration: d * 0.34)
                    CubicKeyframe(0, duration: d * 0.30)
                }
                KeyframeTrack(\.s) {
                    LinearKeyframe(1, duration: max(delay, 0.001))
                    CubicKeyframe(1.16, duration: d * 0.36)
                    CubicKeyframe(0.96, duration: d * 0.34)
                    CubicKeyframe(1.0, duration: d * 0.30)
                }
            }
    }

    private func triggerVolEdgePop(low: Bool) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if low {
            volLowPopCount += 1
        } else {
            volHighPopCount += 1
        }
    }

    private struct QueueEntry: Identifiable {
        let id: String
        let index: Int
        let track: PlayableTrack
    }

    private var queueEntries: [QueueEntry] {
        var counts: [String: Int] = [:]
        return player.queue.enumerated().map { idx, t in
            let n = counts[t.id, default: 0]
            counts[t.id] = n + 1
            return QueueEntry(id: "\(t.id)#\(n)", index: idx, track: t)
        }
    }

    private struct QueueScrollOffsetKey: PreferenceKey {
        static var defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = nextValue()
        }
    }

    private func handleQueueScrollOffset(_ offset: CGFloat) {
        guard showQueue, !isDismissDragging else { return }
        if offset < -20 && !queueHeaderCollapsed {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                queueHeaderCollapsed = true
                showQueueHistory = false
            }
        }
        if offset > -4 && queueHeaderCollapsed {
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.65)
            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                queueHeaderCollapsed = false
            }
        }
        if offset > 42 && !showQueueHistory {
            // Pull down at top of queue (rubber-band ~42pt): reveal History with soft haptic
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.72)
            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                queueHeaderCollapsed = false
                showQueueHistory = true
            }
        } else if offset < -14 && showQueueHistory {
            // Scroll up slightly to close History and return to anchored mini header
            UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                showQueueHistory = false
            }
        }
    }

    private func queueHistoryTracks(excluding current: PlayableTrack) -> [PlayableTrack] {
        var seen = Set<String>([current.id])
        var result: [PlayableTrack] = []
        let prevQueue = player.queue.prefix(max(0, player.currentIndex)).reversed()
        for t in prevQueue where seen.insert(t.id).inserted {
            result.append(t)
        }
        if current.code == "yt" {
            for t in YouTubeMusicService.shared.recentTracks where seen.insert(t.id).inserted {
                result.append(t)
            }
        }
        return Array(result.prefix(24).reversed())
    }

    private func queueSection(track: PlayableTrack) -> some View {
        let historyItems = queueHistoryTracks(excluding: track)
        return VStack(spacing: 14) {
            // Apple Music-style History drawer revealed when pulling up at top of queue
            if showQueueHistory {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(spacing: 8) {
                        HStack {
                            Button {
                                UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.6)
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                    showQueueHistory = false
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Text(userStore.t("Historial", "History", "Histórico"))
                                        .font(.system(size: 17, weight: .bold))
                                        .foregroundStyle(.white)
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.65))
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            if !historyItems.isEmpty {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                        if track.code == "yt" {
                                            YouTubeMusicService.shared.clearRecentTracks()
                                        }
                                        showQueueHistory = false
                                    }
                                } label: {
                                    Text(userStore.t("Borrar", "Clear", "Limpar"))
                                        .font(.system(size: 15.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.72))
                                        .blendMode(cal.textBlend.blendMode)
                                }
                                .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.90))
                            }
                        }
                        .padding(.horizontal, 26)
                    }

                    if historyItems.isEmpty {
                        Text(userStore.t("Sin historial reciente", "No recent history", "Sem histórico recente"))
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.55))
                            .blendMode(cal.textBlend.blendMode)
                            .padding(.horizontal, 26)
                            .padding(.vertical, 10)
                    } else {
                        ScrollViewReader { histProxy in
                        ScrollView(showsIndicators: false) {
                            LazyVStack(spacing: 4) {
                                ForEach(historyItems) { hTrack in
                                    HStack(spacing: 12) {
                                        CachedCoverImage(url: hTrack.thumbURL ?? hTrack.coverURL, cornerRadius: 6)
                                            .frame(width: hTrack.isMusicVideo ? 82 : 46, height: 46)
                                            .clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: hTrack.isMusicVideo ? 6 : 7, style: .continuous))
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 4) {
                                                Text(hTrack.title)
                                                    .font(.system(size: 15, weight: .medium))
                                                    .foregroundStyle(.white.opacity(0.92))
                                                    .blendMode(cal.textBlend.blendMode)
                                                    .lineLimit(1)
                                                if hTrack.isExplicit == true {
                                                    ExplicitBadge(useVibrancy: cal.textBlend.blendMode == .plusLighter)
                                                }
                                            }
                                            Text(hTrack.artist)
                                                .font(.system(size: 13))
                                                .foregroundStyle(.white.opacity(cal.queueSubtitleOpacity))
                                                .blendMode(cal.textBlend.blendMode)
                                                .lineLimit(1)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                    .onTapGesture {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        if hTrack.code == "yt" {
                                            YouTubeMusicService.shared.recordRecentTrack(hTrack)
                                        }
                                        player.play(track: hTrack, in: historyItems)
                                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                            showQueueHistory = false
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.top, 4)
                            .padding(.bottom, 6)
                        }
                        .frame(maxHeight: .infinity)
                        .clipped()
                        .onAppear {
                            if let lastID = historyItems.last?.id {
                                histProxy.scrollTo(lastID, anchor: .bottom)
                            }
                        }
                        }
                        .mask {
                            VStack(spacing: 0) {
                                LinearGradient(
                                    colors: [.clear, .white],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(height: 14)
                                Rectangle().fill(Color.white)
                                LinearGradient(
                                    colors: [.white, .clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(height: 14)
                            }
                        }
                    }
                }
                .padding(.top, 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if !showQueueHistory {
            // Compact mini header (collapses smoothly when scrolling down into Up Next)
            HStack(spacing: 12) {
                Group {
                    if showQueueHistory {
                        CachedCoverImage(url: track.thumbURL ?? track.coverURL, cornerRadius: 6)
                            .frame(width: track.isMusicVideo ? 86 : 56, height: track.isMusicVideo ? 48 : 56)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    } else {
                        Color.clear
                            .frame(width: 56, height: 56)
                            .matchedGeometryEffect(id: "thumb", in: artworkNS)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard showQueue || showLyrics else { return }
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.65)
                    if showQueueHistory {
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                            showQueueHistory = false
                        }
                    } else if showLyrics {
                        toggleLyrics()
                    } else {
                        toggleQueue()
                    }
                }

                VStack(alignment: .leading, spacing: 0) {
                    let miniTitleSize: CGFloat = 16
                    let miniArtistSize: CGFloat = miniTitleSize * CGFloat(cal.artistFontSize / max(1.0, cal.titleFontSize))
                    MarqueeText(
                        text: track.title,
                        font: .system(size: miniTitleSize, weight: cal.titleFontWeight.fontWeight),
                        color: .white.opacity(cal.titleOpacity),
                        blendMode: cal.textBlend.blendMode,
                        showExplicitBadge: track.isExplicit == true
                    )
                    .frame(height: ceil(miniTitleSize * 1.28))
                    MarqueeText(
                        text: track.artist,
                        font: .system(size: miniArtistSize, weight: cal.artistFontWeight.fontWeight),
                        color: .white.opacity(cal.artistOpacity),
                        blendMode: cal.textBlend.blendMode
                    )
                    .frame(height: ceil(miniArtistSize * 1.28))
                }
                // Reinicia la animación al abrir la cola y al cambiar de canción
                .id("\(track.id)-\(showQueue)-\(showLyrics)")
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .leading) {
                    Menu {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onGoToArtist?()
                        } label: {
                            Label {
                                Text(userStore.t("Ir al artista", "Go to Artist", "Ir para o artista"))
                                Text(track.artist)
                            } icon: {
                                Image(systemName: "music.mic")
                            }
                        }

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onGoToAlbum?(track)
                        } label: {
                            Label {
                                Text(userStore.t("Ir al álbum", "Go to Album", "Ir para o álbum"))
                                if !track.collectionTitle.isEmpty {
                                    Text(track.collectionTitle)
                                }
                            } icon: {
                                Image(systemName: "square.stack")
                            }
                        }
                    } label: {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    userStore.toggleFavorite(track.id)
                } label: {
                    Image(systemName: userStore.isFavorite(track.id) ? "star.fill" : "star")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(cal.starOpacity))
                        .blendMode(cal.iconsBlend.blendMode)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                NowPlayingMoreMenu(
                    track: track,
                    player: player,
                    isFavorite: userStore.isFavorite(track.id),
                    crossfadeEnabled: userStore.crossfadeEnabled,
                    crossfadeDuration: userStore.crossfadeDuration,
                    iconOpacity: cal.moreBtnOpacity,
                    iconsBlend: cal.iconsBlend.blendMode,
                    isVideoTrack: player.isPlayingVideoTrack,
                    videoQuality: player.videoQuality,
                    videoQualityTitle: userStore.t("Calidad", "Quality", "Qualidade"),
                    lyricsProviderTitle: userStore.t("Proveedor de letras", "Lyrics provider", "Provedor de letras"),
                    onPlay: {
                        if !player.isPlaying { player.togglePlayPause() }
                    },
                    onAddToPlaylist: { trackForPlaylist = track },
                    onChangeLyricsProvider: { showLyricsProviderSheet = true },
                    onSelectVideoQuality: { player.setVideoQuality($0) }
                )
                .equatable()
            }
            .padding(.horizontal, 26)
            .padding(.top, queueHeaderCollapsed ? 0 : 2)
            .frame(height: queueHeaderCollapsed ? 0 : nil)
            .opacity(queueHeaderCollapsed ? 0 : 1)
            .clipped()
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [.clear, .white],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: queueHeaderCollapsed ? 18 : 6)
                    Rectangle().fill(Color.white)
                }
            }
            .allowsHitTesting(!queueHeaderCollapsed)
            .modifier(GlobalFrameReader { frame in miniHeaderBottom = frame.maxY })

            // 4 mode pills matching .bm-q-btns in index.html (stagger 40ms)
            HStack(spacing: 8) {
                queueModePill(
                    icon: "shuffle",
                    active: player.isShuffleEnabled
                ) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                        player.toggleShuffle()
                    }
                }

                queueModePill(
                    icon: player.repeatMode == .one ? "repeat.1" : "repeat",
                    active: player.repeatMode != .off
                ) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                        player.cycleRepeatMode()
                    }
                }

                queueModePill(
                    icon: "infinity",
                    active: userStore.autoplayEnabled
                ) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                        userStore.autoplayEnabled.toggle()
                    }
                }

                let crossfadeDisabledForVideo = player.isCrossfadeUnavailableForVideo
                queueModeCustomPill(active: userStore.crossfadeEnabled && !crossfadeDisabledForVideo, applyCutout: false) {
                    CrossfadeIconView(size: 20, isCutout: userStore.crossfadeEnabled && !crossfadeDisabledForVideo)
                } action: {
                    guard !crossfadeDisabledForVideo else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                        userStore.crossfadeEnabled.toggle()
                    }
                }
                .opacity(crossfadeDisabledForVideo ? 0.32 : 1.0)
                .disabled(crossfadeDisabledForVideo)
            }
            .padding(.horizontal, 26)
            .opacity(showQueue && queueStaggerIn ? 1 : 0)
            .allowsHitTesting(showQueue)
            .scaleEffect(queueStaggerIn ? 1 : 0.985)
            .offset(y: queueStaggerIn ? 0 : 20)
            .animation(.timingCurve(0.24, 1.02, 0.36, 1.0, duration: 0.36).delay(queueStaggerIn ? 0.04 : 0), value: queueStaggerIn)

            // Header label (stagger 70ms)
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(userStore.t("Seguir reproduciendo", "Playing Next", "A seguir"))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .blendMode(cal.textBlend.blendMode)
                    if !track.artist.isEmpty {
                        Text(userStore.t("De \(track.artist)", "From \(track.artist)", "De \(track.artist)"))
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.56))
                            .blendMode(.plusLighter)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if player.currentIndex + 1 < player.queue.count {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            player.clearUpcomingQueue()
                        }
                    } label: {
                        Text(userStore.t("Limpiar", "Clear", "Limpar"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.82))
                            .blendMode(cal.textBlend.blendMode)
                    }
                    .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.90))
                }

            }
            .padding(.horizontal, 26)
            .padding(.top, 2)
            .opacity(showQueue && queueStaggerIn ? 1 : 0)
            .allowsHitTesting(showQueue)
            .scaleEffect(queueStaggerIn ? 1 : 0.985)
            .offset(y: queueStaggerIn ? 0 : 20)
            .animation(.timingCurve(0.24, 1.02, 0.36, 1.0, duration: 0.36).delay(queueStaggerIn ? 0.07 : 0), value: queueStaggerIn)

            // Queue list (stagger 90ms)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    GeometryReader { geo in
                        Color.clear
                            .preference(
                                key: QueueScrollOffsetKey.self,
                                value: geo.frame(in: .named("bmQueueScroll")).minY
                            )
                    }
                    .frame(height: 0)
                    LazyVStack(spacing: 4) {
                        ForEach(queueEntries.filter { $0.index > player.currentIndex }) { entry in
                            let idx = entry.index
                            let qTrack = entry.track
                            let isCurrent = idx == player.currentIndex && qTrack.id == track.id
                            HStack(spacing: 12) {
                                CachedCoverImage(url: qTrack.thumbURL ?? qTrack.coverURL, cornerRadius: 6)
                                    .frame(width: qTrack.isMusicVideo ? 82 : 46, height: 46)
                                    .clipped()
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(qTrack.title)
                                            .font(.system(size: 15, weight: isCurrent ? .bold : .medium))
                                            .foregroundStyle(isCurrent ? Color.white : .white.opacity(0.92))
                                            .blendMode(cal.textBlend.blendMode)
                                            .lineLimit(1)
                                        if qTrack.isExplicit == true {
                                            ExplicitBadge(useVibrancy: cal.textBlend.blendMode == .plusLighter)
                                        }
                                    }
                                    Text(qTrack.artist)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.white.opacity(0.56))
                                        .blendMode(.plusLighter)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                // Handle fijo dentro de la fila: sin desfase ni iconos flotantes
                                Image(systemName: "line.3.horizontal")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.white.opacity(draggingEntryID == entry.id ? 0.85 : 0.45))
                                    .blendMode(.plusLighter)
                                    .frame(width: 38, height: 42)
                                    .contentShape(Rectangle())
                                    .highPriorityGesture(
                                        DragGesture(minimumDistance: 2, coordinateSpace: .named("bmQueueScroll"))
                                            .onChanged { value in
                                                if draggingEntryID != entry.id {
                                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                    player.isReorderingQueue = true
                                                    draggingEntryID = entry.id
                                                    dragAccumulatedSteps = 0
                                                    dragRowOffsetY = 0
                                                }
                                                let rowStep: CGFloat = 66
                                                let totalY = value.translation.height
                                                let targetSteps = Int((totalY / rowStep).rounded())
                                                dragRowOffsetY = totalY - CGFloat(dragAccumulatedSteps) * rowStep

                                                if targetSteps != dragAccumulatedSteps {
                                                    let delta = targetSteps > dragAccumulatedSteps ? 1 : -1
                                                    let curIdx = player.queue.firstIndex(where: { $0.id == qTrack.id }) ?? idx
                                                    let destIdx = curIdx + delta
                                                    let minDest = player.currentIndex + 1
                                                    let maxDest = player.queue.count - 1
                                                    if destIdx >= minDest && destIdx <= maxDest {
                                                        withAnimation(.easeOut(duration: 0.16)) {
                                                            player.moveQueueItem(from: curIdx, to: destIdx)
                                                        }
                                                        dragAccumulatedSteps += delta
                                                        dragRowOffsetY = totalY - CGFloat(dragAccumulatedSteps) * rowStep
                                                    }
                                                }
                                            }
                                            .onEnded { _ in
                                                withAnimation(.easeOut(duration: 0.16)) {
                                                    dragRowOffsetY = 0
                                                    draggingEntryID = nil
                                                }
                                                dragAccumulatedSteps = 0
                                                player.isReorderingQueue = false
                                                player.publishWidgetNow()
                                            }
                                    )
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background {
                                if draggingEntryID == entry.id {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.14))
                                        .blendMode(.plusLighter)
                                        .padding(.horizontal, -18)
                                }
                            }
                            .offset(y: draggingEntryID == entry.id ? dragRowOffsetY : 0)
                            .zIndex(draggingEntryID == entry.id ? 10 : 0)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                    player.jumpToQueueIndex(idx)
                                }
                            }
                            .contextMenu {
                                Button {
                                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                                        player.jumpToQueueIndex(idx)
                                    }
                                } label: {
                                    Label(userStore.t("Reproducir ahora", "Play Now", "Tocar agora"), systemImage: "play.fill")
                                }

                                if idx > 0 {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                            player.moveQueueItem(from: idx, to: idx - 1)
                                        }
                                    } label: {
                                        Label(userStore.t("Subir en cola", "Move Up", "Subir na fila"), systemImage: "arrow.up")
                                    }
                                }

                                if idx + 1 < player.queue.count {
                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                            player.moveQueueItem(from: idx, to: idx + 1)
                                        }
                                    } label: {
                                        Label(userStore.t("Bajar en cola", "Move Down", "Descer na fila"), systemImage: "arrow.down")
                                    }
                                }

                                Button {
                                    userStore.toggleFavorite(qTrack.id)
                                } label: {
                                    Label(
                                        userStore.isFavorite(qTrack.id)
                                            ? userStore.t("Quitar de favoritas", "Remove Favorite", "Remover favorita")
                                            : userStore.t("Agregar a favoritas", "Add to Favorites", "Adicionar às favoritas"),
                                        systemImage: userStore.isFavorite(qTrack.id) ? "star.fill" : "star"
                                    )
                                }

                                if qTrack.code == "yt" {
                                    Button {
                                        YouTubeDirectDownloader.shared.downloadAndShare(track: qTrack)
                                    } label: {
                                        Label(userStore.t("Descargar", "Download", "Baixar"), systemImage: "arrow.down.circle")
                                    }
                                } else if (qTrack.downloadURL ?? qTrack.streamURL) != nil {
                                    Button {
                                        YouTubeDirectDownloader.shared.downloadBabydollTrack(qTrack)
                                    } label: {
                                        Label(userStore.t("Descargar", "Download", "Baixar"), systemImage: "arrow.down.circle")
                                    }
                                }

                                let isHidden = userStore.isTrackIDNotRecommended(qTrack.id)
                                Button {
                                    userStore.toggleNotRecommendedTrack(qTrack)
                                } label: {
                                    Label(
                                        isHidden
                                            ? userStore.t("Volver a recomendar", "Recommend Again", "Recomendar novamente")
                                            : userStore.t("Sugerir menos", "Suggest Less", "Sugerir menos"),
                                        systemImage: isHidden ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                                    )
                                }

                                if !isCurrent {
                                    Divider()

                                    Button(role: .destructive) {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                                            player.removeQueueItem(at: idx)
                                        }
                                    } label: {
                                        Label {
                                            Text(userStore.t("Eliminar de la cola", "Remove from Queue", "Remover da fila"))
                                        } icon: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 14, weight: .medium))
                                        }
                                        .foregroundStyle(.red)
                                    }
                                    .tint(.red)
                                }
                            }
                            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))

                            .scrollTransition(.interactive, axis: .vertical) { content, phase in
                                let amount = min(abs(phase.value), 1.0)
                                let eased = amount * amount
                                return content
                                    .opacity(max(0.0, 1.0 - eased * cal.queueEdgeFade))
                                    .blur(radius: eased * cal.queueEdgeBlur)
                                    .scaleEffect(1.0 - eased * 0.04)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 22)
                }
                .scrollBounceBehavior(.always, axes: .vertical)
                .coordinateSpace(name: "bmQueueScroll")
                .modifier(QueueScrollObserverModifier { offset in
                    handleQueueScrollOffset(offset)
                })
                .onPreferenceChange(QueueScrollOffsetKey.self) { offset in
                    if #unavailable(iOS 18.0) {
                        handleQueueScrollOffset(offset)
                    }
                }
                .scrollDisabled(!showQueue)
                .clipped()
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [.clear, .white],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: max(0, cal.queueEdgeFeatherHeight))
                        Rectangle()
                            .fill(Color.white)
                        LinearGradient(
                            colors: [.white, .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: max(0, cal.queueEdgeFeatherHeight))
                    }
                }
                .overlayPreferenceValue(QueueIconKey.self) { icons in
                    queueIconLayer(icons)
                }
                .onChange(of: showQueue) { _, showing in
                    if showing, let targetID = queueEntries.first(where: { $0.index == player.currentIndex })?.id {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                            withAnimation(.easeOut(duration: 0.28)) {
                                proxy.scrollTo(targetID, anchor: .center)
                            }
                        }
                    }
                }
                .onChange(of: player.currentIndex) { _, newIdx in
                    // Al reordenar no se salta a la canción actual
                    if showQueue, draggingEntryID == nil, let targetID = queueEntries.first(where: { $0.index == newIdx })?.id {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                    }
                }
                .onChange(of: player.currentTrack?.id) { _, _ in
                    draggingEntryID = nil
                    player.isReorderingQueue = false
                    if showQueue, let targetID = queueEntries.first(where: { $0.index == player.currentIndex })?.id {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
                            proxy.scrollTo(targetID, anchor: .center)
                        }
                    }
                }
            }
            .opacity(showQueue && queueStaggerIn ? 1 : 0)
            .allowsHitTesting(showQueue)
            .scaleEffect(queueStaggerIn ? 1 : 0.985)
            .offset(y: queueStaggerIn ? 0 : 20)
            .animation(.timingCurve(0.24, 1.02, 0.36, 1.0, duration: 0.36).delay(queueStaggerIn ? 0.09 : 0), value: queueStaggerIn)
            } // end if !showQueueHistory
        }
        .padding(.bottom, 12)
    }

    /// Mueve la canción arrastrada a la posición de la fila sobre la que está.
    private func moveDraggedEntry(over targetID: String) {
        let entries = queueEntries
        guard let dragID = draggingEntryID, dragID != targetID,
              let from = entries.first(where: { $0.id == dragID }),
              let to = entries.first(where: { $0.id == targetID }),
              from.track.id != to.track.id else { return }
        let now = Date()
        guard now.timeIntervalSince(lastQueueSwapTime) >= 0.14 else { return }
        lastQueueSwapTime = now
        withAnimation(.easeOut(duration: 0.18)) {
            player.moveQueueItem(from: from.index, to: to.index)
        }
    }

    /// 3 puntos y ondita de la cola, con la misma vibrancy que el reproductor.
    private func queueIconLayer(_ icons: [QueueIcon]) -> some View {
        GeometryReader { geo in
            ZStack {
                ForEach(icons) { icon in
                    let r = geo[icon.anchor]
                    // Mismo desvanecido de borde que las filas (alto de fila ≈ 62)
                    let outside = max(31 - r.midY, r.midY + 31 - geo.size.height, 0)
                    let amount = min(outside / 62, 1)

                    Group {
                        if icon.isCurrent {
                            AnimatedEQBars(isPlaying: player.isPlaying, tint: .white.opacity(cal.moreBtnOpacity))
                        } else {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(Color.white.opacity(cal.moreBtnOpacity * 0.85))
                        }
                    }
                    .frame(width: 34, height: 34)
                    .opacity(max(0, 1 - amount * amount * cal.queueEdgeFade))
                    .position(x: r.midX, y: r.midY)
                }
            }
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                    .frame(height: max(0, cal.queueEdgeFeatherHeight))
                Rectangle().fill(Color.white)
                LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: max(0, cal.queueEdgeFeatherHeight))
            }
        }
        .blendMode(cal.iconsBlend.blendMode)
        .allowsHitTesting(false)
    }

    private func queueModePill(icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        queueModeCustomPill(active: active) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
        } action: {
            action()
        }
    }

    private func queueModeCustomPill<Content: View>(
        active: Bool,
        applyCutout: Bool = true,
        @ViewBuilder content: () -> Content,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if active {
                    ZStack {
                        Capsule()
                            .fill(Color.white.opacity(cal.queuePillActiveOpacity))
                        if applyCutout {
                            content()
                                .blendMode(.destinationOut)
                        } else {
                            content()
                        }
                    }
                    .compositingGroup()
                    .blendMode(cal.iconsBlend.blendMode)
                } else {
                    ZStack {
                        Capsule()
                            .fill(Color.white.opacity(cal.queuePillInactiveOpacity))
                            .blendMode(cal.iconsBlend.blendMode)
                        content()
                            .blendMode(cal.iconsBlend.blendMode)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .animation(.spring(response: 0.26, dampingFraction: 0.78), value: active)
        }
        .buttonStyle(TactileScaleButtonStyle(pressedScale: 0.91))
    }
}

// MARK: - Exact Volume Speaker Shapes from index.html
private struct VolLowSpeakerShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 33.6
        let sy = rect.height / 49.5
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - 7.6) * sx, y: rect.minY + (y - 8.0) * sy)
        }
        var p = Path()
        p.move(to: pt(37.8, 56.9))
        p.addQuadCurve(to: pt(36.1, 56.5), control: pt(36.9, 56.9))
        p.addQuadCurve(to: pt(34.5, 55.3), control: pt(35.4, 56.1))
        p.addLine(to: pt(22.5, 44.0))
        p.addQuadCurve(to: pt(21.7, 43.7), control: pt(22.2, 43.7))
        p.addLine(to: pt(13.6, 43.7))
        p.addQuadCurve(to: pt(9.6, 42.2), control: pt(11.0, 43.7))
        p.addQuadCurve(to: pt(8.2, 38.0), control: pt(8.2, 40.8))
        p.addLine(to: pt(8.2, 27.6))
        p.addQuadCurve(to: pt(9.6, 23.4), control: pt(8.2, 24.9))
        p.addQuadCurve(to: pt(13.6, 22.0), control: pt(11.0, 22.0))
        p.addLine(to: pt(21.7, 22.0))
        p.addQuadCurve(to: pt(22.5, 21.7), control: pt(22.2, 22.0))
        p.addLine(to: pt(34.5, 10.3))
        p.addQuadCurve(to: pt(36.2, 9.0), control: pt(35.4, 9.5))
        p.addQuadCurve(to: pt(37.7, 8.6), control: pt(36.9, 8.6))
        p.addQuadCurve(to: pt(39.8, 9.5), control: pt(39.0, 8.6))
        p.addQuadCurve(to: pt(40.6, 11.6), control: pt(40.6, 10.4))
        p.addLine(to: pt(40.6, 54.0))
        p.addQuadCurve(to: pt(39.8, 56.1), control: pt(40.6, 55.3))
        p.addQuadCurve(to: pt(37.8, 56.9), control: pt(39.0, 56.9))
        p.closeSubpath()
        return p
    }
}

private struct VolHighConeShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 74.3
        let sy = rect.height / 54.8
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - 7.6) * sx, y: rect.minY + (y - 10.7) * sy)
        }
        var p = Path()
        p.move(to: pt(37.8, 62.2))
        p.addQuadCurve(to: pt(36.1, 61.8), control: pt(36.9, 62.2))
        p.addQuadCurve(to: pt(34.5, 60.6), control: pt(35.4, 61.4))
        p.addLine(to: pt(22.5, 49.3))
        p.addQuadCurve(to: pt(21.7, 49.0), control: pt(22.2, 49.0))
        p.addLine(to: pt(13.6, 49.0))
        p.addQuadCurve(to: pt(9.6, 47.5), control: pt(11.0, 49.0))
        p.addQuadCurve(to: pt(8.2, 43.3), control: pt(8.2, 46.1))
        p.addLine(to: pt(8.2, 32.9))
        p.addQuadCurve(to: pt(9.6, 28.7), control: pt(8.2, 30.2))
        p.addQuadCurve(to: pt(13.6, 27.3), control: pt(11.0, 27.3))
        p.addLine(to: pt(21.7, 27.3))
        p.addQuadCurve(to: pt(22.5, 27.0), control: pt(22.2, 27.3))
        p.addLine(to: pt(34.5, 15.6))
        p.addQuadCurve(to: pt(36.2, 14.4), control: pt(35.4, 14.8))
        p.addQuadCurve(to: pt(37.7, 13.9), control: pt(36.9, 13.9))
        p.addQuadCurve(to: pt(39.8, 14.8), control: pt(39.0, 13.9))
        p.addQuadCurve(to: pt(40.6, 16.9), control: pt(40.6, 15.7))
        p.addLine(to: pt(40.6, 59.3))
        p.addQuadCurve(to: pt(39.8, 61.4), control: pt(40.6, 60.6))
        p.addQuadCurve(to: pt(37.8, 62.2), control: pt(39.0, 62.2))
        p.closeSubpath()
        return p
    }
}

private struct VolHighWave1Shape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 74.3
        let sy = rect.height / 54.8
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - 7.6) * sx, y: rect.minY + (y - 10.7) * sy)
        }
        var p = Path()
        p.move(to: pt(50.9, 49.8))
        p.addQuadCurve(to: pt(50.0, 48.5), control: pt(50.1, 49.2))
        p.addQuadCurve(to: pt(50.5, 46.9), control: pt(50.0, 47.7))
        p.addQuadCurve(to: pt(52.5, 42.9), control: pt(51.8, 45.1))
        p.addQuadCurve(to: pt(53.2, 38.0), control: pt(53.2, 40.6))
        p.addQuadCurve(to: pt(52.5, 33.2), control: pt(53.2, 35.5))
        p.addQuadCurve(to: pt(50.5, 29.2), control: pt(51.8, 31.0))
        p.addQuadCurve(to: pt(50.0, 27.6), control: pt(49.9, 28.4))
        p.addQuadCurve(to: pt(50.9, 26.3), control: pt(50.1, 26.9))
        p.addQuadCurve(to: pt(52.2, 26.0), control: pt(51.5, 25.9))
        p.addQuadCurve(to: pt(53.4, 26.9), control: pt(52.9, 26.2))
        p.addQuadCurve(to: pt(55.9, 31.9), control: pt(55.0, 29.0))
        p.addQuadCurve(to: pt(56.8, 38.0), control: pt(56.8, 34.8))
        p.addQuadCurve(to: pt(55.9, 44.2), control: pt(56.8, 41.3))
        p.addQuadCurve(to: pt(53.4, 49.2), control: pt(55.0, 47.1))
        p.addQuadCurve(to: pt(52.2, 50.0), control: pt(52.9, 49.9))
        p.addQuadCurve(to: pt(50.9, 49.8), control: pt(51.5, 50.2))
        p.closeSubpath()
        return p
    }
}

private struct VolHighWave2Shape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 74.3
        let sy = rect.height / 54.8
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - 7.6) * sx, y: rect.minY + (y - 10.7) * sy)
        }
        var p = Path()
        p.move(to: pt(60.8, 57.0))
        p.addQuadCurve(to: pt(60.0, 55.8), control: pt(60.1, 56.6))
        p.addQuadCurve(to: pt(60.5, 54.3), control: pt(60.0, 55.1))
        p.addQuadCurve(to: pt(64.1, 46.8), control: pt(62.8, 51.0))
        p.addQuadCurve(to: pt(65.4, 38.0), control: pt(65.4, 42.6))
        p.addQuadCurve(to: pt(64.1, 29.3), control: pt(65.4, 33.5))
        p.addQuadCurve(to: pt(60.5, 21.8), control: pt(62.8, 25.1))
        p.addQuadCurve(to: pt(60.0, 20.3), control: pt(59.9, 21.0))
        p.addQuadCurve(to: pt(60.8, 19.1), control: pt(60.1, 19.5))
        p.addQuadCurve(to: pt(62.2, 18.8), control: pt(61.4, 18.6))
        p.addQuadCurve(to: pt(63.4, 19.6), control: pt(62.9, 18.9))
        p.addQuadCurve(to: pt(66.5, 24.9), control: pt(65.2, 22.0))
        p.addQuadCurve(to: pt(68.4, 31.3), control: pt(67.7, 27.9))
        p.addQuadCurve(to: pt(69.1, 38.0), control: pt(69.1, 34.6))
        p.addQuadCurve(to: pt(68.4, 44.8), control: pt(69.1, 41.5))
        p.addQuadCurve(to: pt(66.4, 51.1), control: pt(67.7, 48.1))
        p.addQuadCurve(to: pt(63.4, 56.5), control: pt(65.2, 54.1))
        p.addQuadCurve(to: pt(62.2, 57.3), control: pt(62.9, 57.2))
        p.addQuadCurve(to: pt(60.8, 57.0), control: pt(61.4, 57.4))
        p.closeSubpath()
        return p
    }
}

private struct VolHighWave3Shape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 74.3
        let sy = rect.height / 54.8
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + (x - 7.6) * sx, y: rect.minY + (y - 10.7) * sy)
        }
        var p = Path()
        p.move(to: pt(70.8, 64.4))
        p.addQuadCurve(to: pt(70.1, 63.2), control: pt(70.2, 63.9))
        p.addQuadCurve(to: pt(70.5, 61.7), control: pt(70.0, 62.4))
        p.addQuadCurve(to: pt(74.2, 54.7), control: pt(72.6, 58.4))
        p.addQuadCurve(to: pt(76.7, 46.8), control: pt(75.8, 51.0))
        p.addQuadCurve(to: pt(77.6, 38.0), control: pt(77.6, 42.7))
        p.addQuadCurve(to: pt(76.7, 29.2), control: pt(77.6, 33.4))
        p.addQuadCurve(to: pt(74.2, 21.4), control: pt(75.8, 25.1))
        p.addQuadCurve(to: pt(70.5, 14.4), control: pt(72.6, 17.7))
        p.addQuadCurve(to: pt(70.1, 12.9), control: pt(70.0, 13.7))
        p.addQuadCurve(to: pt(70.8, 11.7), control: pt(70.2, 12.2))
        p.addQuadCurve(to: pt(72.2, 11.4), control: pt(71.5, 11.3))
        p.addQuadCurve(to: pt(73.5, 12.3), control: pt(73.0, 11.6))
        p.addQuadCurve(to: pt(77.6, 19.9), control: pt(75.8, 15.8))
        p.addQuadCurve(to: pt(80.3, 28.5), control: pt(79.3, 23.9))
        p.addQuadCurve(to: pt(81.3, 38.0), control: pt(81.3, 33.0))
        p.addQuadCurve(to: pt(80.3, 47.6), control: pt(81.3, 43.1))
        p.addQuadCurve(to: pt(77.6, 56.2), control: pt(79.3, 52.2))
        p.addQuadCurve(to: pt(73.5, 63.8), control: pt(75.8, 60.3))
        p.addQuadCurve(to: pt(72.2, 64.7), control: pt(73.0, 64.5))
        p.addQuadCurve(to: pt(70.8, 64.4), control: pt(71.5, 64.8))
        p.closeSubpath()
        return p
    }
}

// MARK: - Exact Crossfade Icon from index.html
private struct CrossfadeCurveShape: Shape {
    let descending: Bool

    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24.0
        let sy = rect.height / 24.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy)
        }

        var path = Path()
        if descending {
            path.move(to: pt(3.5, 7.5))
            path.addCurve(to: pt(12.0, 12.0), control1: pt(7.0, 7.5), control2: pt(9.3, 9.4))
            path.addCurve(to: pt(20.5, 16.5), control1: pt(14.7, 14.6), control2: pt(17.0, 16.5))
        } else {
            path.move(to: pt(3.5, 16.5))
            path.addCurve(to: pt(12.0, 12.0), control1: pt(7.0, 16.5), control2: pt(9.3, 14.6))
            path.addCurve(to: pt(20.5, 7.5), control1: pt(14.7, 9.4), control2: pt(17.0, 7.5))
        }
        return path
    }
}

private struct CrossfadeIconView: View {
    var size: CGFloat = 20
    var isCutout: Bool = false

    var body: some View {
        let lw = max(1.6, 2.15 * (size / 24.0))
        let strokeStyle = StrokeStyle(lineWidth: lw, lineCap: .round, lineJoin: .round)
        ZStack {
            CrossfadeCurveShape(descending: true)
                .stroke(
                    isCutout ? Color.black.opacity(0.48) : Color.white.opacity(0.92 * 0.48),
                    style: strokeStyle
                )
                .blendMode(isCutout ? .destinationOut : .normal)
            CrossfadeCurveShape(descending: false)
                .stroke(
                    isCutout ? Color.black : Color.white.opacity(0.92),
                    style: strokeStyle
                )
                .blendMode(isCutout ? .destinationOut : .normal)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Isolated Apple Music-style ELRC Lyrics Panel (LRCLIB API, word-by-word karaoke)
private struct NowPlayingLyricsView: View {
    @EnvironmentObject private var userStore: UserStore
    let track: PlayableTrack
    @ObservedObject var clock: PlaybackClock
    @ObservedObject private var lyricsService = LyricsService.shared
    let player: AudioPlayerManager
    let duration: Double
    let isVisible: Bool
    let controlsHidden: Bool
    let bottomControlsHeight: CGFloat
    let isPlaying: Bool
    /// El dedo está en la barra de tiempo o de volumen: no se ocultan los controles.
    let isScrubbing: Bool
    /// Dónde termina la cabecera: la letra empieza justo ahí.
    let headerBottom: CGFloat
    /// Dónde empieza la barra de tiempo: la letra desaparece antes de llegar.
    let progressTop: CGFloat
    /// Marco real del botón de traducción para recortar un círculo limpio en la letra.
    let translateButtonFrame: CGRect
    /// Marco real del botón de sincronización para recortar un círculo limpio en la letra.
    let syncButtonFrame: CGRect
    /// Marco real del toast de traducción para recortar una cápsula limpia en la letra.
    let translationToastFrame: CGRect
    let screenBottom: CGFloat
    let containerWidth: CGFloat
    let isFavorite: Bool
    let crossfadeEnabled: Bool
    let crossfadeDuration: Double
    let titleOpacity: Double
    let artistOpacity: Double
    let starOpacity: Double
    let moreBtnOpacity: Double
    let textBlend: BlendMode
    let iconsBlend: BlendMode
    let staggerIn: Bool
    @Binding var showTranslation: Bool
    @Binding var isTranslating: Bool
    @Binding var hasLoadedLines: Bool
    @Binding var translationMessage: String?
    let translationToggleTick: Int
    let onToggleFavorite: () -> Void
    let onPlay: () -> Void
    let onAddToPlaylist: () -> Void
    let onSeek: (Double) -> Void
    let onControlsHiddenChange: (Bool) -> Void
    let onClose: () -> Void

    @State private var state: LyricsState = .loading
    @State private var lastClockTime: Double = 0
    @State private var lastClockDate: Date = .now
    @State private var lastScrollOffset: CGFloat = 0
    @State private var scrollAccumulator: CGFloat = 0
    @State private var lastAutoScrollDate: Date = .distantPast
    @State private var lastChromeToggleDate: Date = .distantPast
    @State private var lastUserScrollDate: Date = .distantPast
    @State private var chromeIsHidden: Bool = false
    /// True mientras la persona está recorriendo la letra con el dedo.
    @State private var isBrowsing: Bool = false
    @State private var browseEndTask: Task<Void, Never>? = nil

    /// Líneas que han pasado con los controles a la vista.
    @State private var passedLines: Int = 0
    /// Posición real de esta capa en pantalla (puede no coincidir con el margen calculado).
    @State private var layerLeft: CGFloat = 0
    @State private var layerTop: CGFloat = 0
    @State private var layerBottom: CGFloat = 0
    /// Color claro sacado de la portada, para que la letra no se vea blanca pura.
    @State private var tint = SIMD3<Double>(1, 1, 1)
    @State private var translatedLines: [Int: String] = [:]
    @State private var translationTrigger: Int = 0
    @State private var translationMessageTask: Task<Void, Never>? = nil
    /// Keeps the translation line space reserved while fading out so lines never overlap.
    @State private var translationLayoutExpanded: Bool = false
    /// Controls translation text opacity independently from layout height.
    @State private var translationTextVisible: Bool = false
    @State private var translationAnimTask: Task<Void, Never>? = nil
    /// Backing vocals/coros currently visible (shown 0.5s before start until 0.5s after end, or while browsing).
    @State private var visibleBackingIDs: Set<Int> = []

    /// Parte de abajo de la lista que queda totalmente invisible.
    private var hiddenBottom: CGFloat {
        if controlsHidden { return max(0, layerBottom - screenBottom) }
        guard progressTop > 0, layerBottom > 0 else { return bottomControlsHeight }
        return max(0, layerBottom - progressTop + 10)
    }

    /// Bordes suaves y largos, como en Apple Music.
    private var edgeFade: some View {
        VStack(spacing: 0) {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black.opacity(0.25), location: 0.35),
                    .init(color: .black.opacity(0.75), location: 0.70),
                    .init(color: .black, location: 1.0)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: 44)
            Color.black
            LinearGradient(
                stops: [
                    .init(color: .black, location: 0.0),
                    .init(color: .black.opacity(0.72), location: 0.35),
                    .init(color: .black.opacity(0.30), location: 0.70),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: controlsHidden ? 150 : 78)
            Color.clear
                .frame(height: hiddenBottom)
        }
    }

    private static func lyricTint(from image: UIImage) -> SIMD3<Double> {
        let white = SIMD3<Double>(1, 1, 1)
        guard let cg = image.cgImage,
              let context = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return white }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let data = context.data else { return white }
        let px = data.bindMemory(to: UInt8.self, capacity: 4)
        let rgb = SIMD3<Double>(Double(px[0]), Double(px[1]), Double(px[2])) / 255.0
        let high = max(rgb.x, rgb.y, rgb.z)
        let low = min(rgb.x, rgb.y, rgb.z)
        guard high > 0.02 else { return white }
        // Mismo tono de la portada, muy claro; en blanco y negro queda blanco
        let saturation = min(0.10, (high - low) / high * 0.25)
        let spread = max(0.001, high - low)
        let hueShape = (rgb - SIMD3<Double>(repeating: low)) / spread
        return white - (white - hueShape) * saturation
    }

    private var headerSpace: CGFloat {
        guard headerBottom > 0 else { return 64 }
        return min(200, max(0, headerBottom + 2 - layerTop))
    }
    private static let linesBeforeHiding = 3

    /// La línea actual queda en segunda posición (dejando la anterior visible arriba), como en Apple Music.
    private static let activeLineAnchor = UnitPoint(x: 0.5, y: 0.20)

    var body: some View {
        VStack(spacing: 0) {
            // Reserve exact space for the single shared 56x56 mini-header rendered above
            Color.clear
                .frame(height: headerSpace)
                .allowsHitTesting(false)

            // Body with staggered entrance matching Queue
            Group {
                switch state {
                case .idle, .loading:
                    VStack(spacing: 14) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(.white.opacity(0.85))
                            .scaleEffect(1.15)
                        Text(userStore.t("Buscando letra...", "Finding lyrics...", "Buscando letra..."))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white.opacity(0.62))
                            .blendMode(textBlend)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, hiddenBottom)

                case .instrumental:
                    VStack(spacing: 10) {
                        Image(systemName: "music.note")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                            .blendMode(textBlend)
                        Text(userStore.t("Canción instrumental", "Instrumental track", "Faixa instrumental"))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .blendMode(textBlend)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, hiddenBottom)

                case .disabledForAlbum:
                    VStack(spacing: 10) {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(.white.opacity(0.38))
                            .blendMode(textBlend)
                        Text(userStore.t("Letras deshabilitadas", "Lyrics disabled", "Letras desativadas"))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .blendMode(textBlend)
                        Text(userStore.t(
                            "Las letras están deshabilitadas para álbumes de demos o sessions.",
                            "Lyrics are disabled for demo or session albums.",
                            "As letras estão desativadas para álbuns de demos ou sessions."
                        ))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.52))
                        .blendMode(textBlend)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, hiddenBottom)

                case .notFound:
                    VStack(spacing: 10) {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(.white.opacity(0.38))
                            .blendMode(textBlend)
                        Text(userStore.t("Sin letra disponible", "No lyrics available", "Sem letra disponível"))
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.78))
                            .blendMode(textBlend)
                        Text(userStore.t(
                            "No se encontró coincidencia exacta para esta canción. Demos o sesiones inéditas pueden no tener letra disponible.",
                            "No exact match found for this song. Unreleased demos or sessions may not have lyrics available.",
                            "Nenhuma correspondência exata encontrada. Demos ou sessões inéditas podem não ter letra disponível."
                        ))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.52))
                        .blendMode(textBlend)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 36)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, hiddenBottom)

                case .loaded(let lines, let isSynced, _, _):
                    let syncOffset = (track.code == "yt") ? lyricsService.syncOffset(for: track.id) : 0.0
                    let nowTime = max(0, clock.currentTime + syncOffset)
                    let activeIndex = isSynced ? currentActiveIndex(in: lines, at: nowTime) : nil
                    let activeIDs = isSynced ? activeLineIndices(in: lines, at: nowTime, primaryID: activeIndex) : []
                    let showIntroDots = isSynced && isIntroWaiting(lines: lines, at: nowTime)
                    VStack(alignment: .leading, spacing: 0) {
                        ScrollViewReader { proxy in
                            ScrollView(showsIndicators: false) {
                                let hasVisibleTranslations = translationLayoutExpanded && !translatedLines.isEmpty
                                LazyVStack(alignment: .leading, spacing: isSynced ? (hasVisibleTranslations ? 24 : 20) : (hasVisibleTranslations ? 18 : 12)) {
                                    if showIntroDots {
                                        LyricsWaitingDotsView(
                                            isAnimating: isVisible && isPlaying,
                                            start: 0,
                                            end: (lines.first?.time ?? 0) - 0.25,
                                            timeProvider: { max(0, player.exactPlaybackTime() + syncOffset) }
                                        )
                                        .padding(.vertical, 6)
                                        .id("intro-dots")
                                        .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .leading)))
                                    }

                                    ForEach(lines) { line in
                                        let showGapDots = isSynced && isInstrumentalGapAfter(line: line, in: lines, at: nowTime)
                                        let isActive = isVisible && isSynced && activeIDs.contains(line.id) && !showGapDots
                                        let distance = isActive ? 0 : (activeIndex.map { abs(line.id - $0) } ?? (line.id + 1))
                                        let isPast = isSynced && (activeIndex.map { line.id < $0 } ?? false)
                                        let trimmedText = line.text.trimmingCharacters(in: .whitespaces)
                                        let isBackingVocal = line.isBackground || (trimmedText.hasPrefix("(") && trimmedText.hasSuffix(")") && trimmedText.count > 2)

                                        if true {
                                        Group {
                                            if isSynced {
                                                ELRCLyricLineView(
                                                    line: line,
                                                    isActive: isActive,
                                                    isPast: isPast,
                                                    distanceFromActive: showIntroDots ? (line.id + 1) : distance,
                                                    isBackingVocal: isBackingVocal,
                                                    isPlaying: isPlaying,
                                                    isBrowsing: isBrowsing,
                                                    tint: tint,
                                                    cascadeTrigger: activeIndex ?? -1,
                                                    maxLineWidth: max(180, containerWidth - 52),
                                                    textBlend: textBlend,
                                                    translatedText: translationLayoutExpanded ? translatedLines[line.id] : nil,
                                                    translationOpacity: translationTextVisible ? 1.0 : 0.0,
                                                    timeProvider: { max(0, player.exactPlaybackTime() + syncOffset + 0.16) },
                                                    onSeek: { t in
                                                        lastUserScrollDate = .distantPast
                                                        browseEndTask?.cancel()
                                                        isBrowsing = false
                                                        if chromeIsHidden { setChromeHidden(false) }
                                                        passedLines = 0
                                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                                        onSeek(max(0, t - syncOffset))
                                                        scrollToCurrent(line.id, proxy: proxy)
                                                    }
                                                )
                                            } else {
                                                VStack(alignment: line.isOppositeAligned ? .trailing : .leading, spacing: isBackingVocal ? 2 : 5) {
                                                    Text(line.text)
                                                        .font(.system(size: isBackingVocal ? 18 : 22, weight: isBackingVocal ? .semibold : .bold))
                                                        .foregroundStyle(Color.white.opacity(isBackingVocal ? 0.68 : 0.86))
                                                        .multilineTextAlignment(line.isOppositeAligned ? .trailing : .leading)
                                                        .frame(maxWidth: .infinity, alignment: line.isOppositeAligned ? .trailing : .leading)
                                                    if translationLayoutExpanded, let translated = translatedLines[line.id], !translated.isEmpty {
                                                        Text(translated)
                                                            .font(.system(size: isBackingVocal ? 13 : 16, weight: isBackingVocal ? .medium : .semibold))
                                                            .foregroundStyle(Color.white.opacity(isBackingVocal ? 0.56 : 0.68))
                                                            .lineSpacing(1.5)
                                                            .multilineTextAlignment(line.isOppositeAligned ? .trailing : .leading)
                                                            .frame(maxWidth: .infinity, alignment: line.isOppositeAligned ? .trailing : .leading)
                                                            .fixedSize(horizontal: false, vertical: true)
                                                            .opacity(translationTextVisible ? 1.0 : 0.0)
                                                            .transition(.identity)
                                                    }
                                                }
                                            }
                                        }
                                        .padding(.top, 0)
                                        .id(line.id)
                                        .transition(
                                            .opacity.combined(
                                                with: .scale(scale: 0.92, anchor: line.isOppositeAligned ? .trailing : .leading)
                                            )
                                        )
                                        }

                                        if showGapDots, let nextLineStart = nextLineStartTime(after: line, in: lines) {
                                            LyricsWaitingDotsView(
                                                isAnimating: isVisible && isPlaying,
                                                start: effectiveLineEnd(of: line) + 0.25,
                                                end: nextLineStart - 0.35,
                                                timeProvider: { max(0, player.exactPlaybackTime() + syncOffset) }
                                            )
                                            .padding(.vertical, 4)
                                            .transition(.opacity)
                                        }
                                    }
                                }
                                .padding(.horizontal, 26)
                                .padding(.top, 40)
                                // Espacio al final para que las últimas líneas también puedan subir
                                .padding(.bottom, isSynced ? 600 : (controlsHidden ? 56 : (bottomControlsHeight + 48)))
                                .animation(.spring(response: 0.56, dampingFraction: 0.92), value: showIntroDots)
                            }
                            .mask {
                                GeometryReader { maskGeo in
                                    let maskOrigin = maskGeo.frame(in: .global).origin
                                    ZStack(alignment: .topLeading) {
                                        edgeFade
                                            .frame(width: maskGeo.size.width, height: maskGeo.size.height)
                                            .animation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.34), value: controlsHidden)
                                        // Punch an exact circle using the mask's true global origin so the cutout
                                        // stays centered on the Translate button on every device without manual offsets.
                                        if !controlsHidden && hasLoadedLines && translateButtonFrame.width > 0 {
                                            Circle()
                                                .frame(width: translateButtonFrame.width, height: translateButtonFrame.height)
                                                .position(
                                                    x: translateButtonFrame.midX - maskOrigin.x,
                                                    y: translateButtonFrame.midY - maskOrigin.y
                                                )
                                                .blendMode(.destinationOut)
                                        }
                                        if !controlsHidden && hasLoadedLines && track.code == "yt" && syncButtonFrame.width > 0 {
                                            Circle()
                                                .frame(width: syncButtonFrame.width, height: syncButtonFrame.height)
                                                .position(
                                                    x: syncButtonFrame.midX - maskOrigin.x,
                                                    y: syncButtonFrame.midY - maskOrigin.y
                                                )
                                                .blendMode(.destinationOut)
                                        }
                                        if !controlsHidden && hasLoadedLines && translationMessage != nil && translationToastFrame.width > 0 {
                                            Capsule()
                                                .frame(width: translationToastFrame.width, height: translationToastFrame.height)
                                                .position(
                                                    x: translationToastFrame.midX - maskOrigin.x,
                                                    y: translationToastFrame.midY - maskOrigin.y
                                                )
                                                .blendMode(.destinationOut)
                                        }
                                    }
                                    .frame(width: maskGeo.size.width, height: maskGeo.size.height)
                                    .compositingGroup()
                                }
                            }

                            .modifier(LyricsScrollDirectionModifier(onUserTouch: { touching in
                                userScrollChanged(touching)
                            }) { newOffset in
                                let delta = newOffset - lastScrollOffset
                                lastScrollOffset = newOffset
                                // Ignore tiny jitter, bounce above top, and programmatic auto-scrolls
                                guard abs(delta) > 0.5 && abs(delta) < 120 else { return }
                                guard Date().timeIntervalSince(lastAutoScrollDate) > 0.95 else {
                                    scrollAccumulator = 0
                                    return
                                }
                                // Mark real user browsing so auto-scroll won't yank them back
                                lastUserScrollDate = .now
                                if newOffset <= 18 {
                                    scrollAccumulator = 0
                                    if chromeIsHidden {
                                        chromeIsHidden = false
                                        lastChromeToggleDate = .now
                                        onControlsHiddenChange(false)
                                    }
                                    return
                                }
                                // Require a deliberate continuous scroll before toggling chrome
                                if (delta > 0 && scrollAccumulator < 0) || (delta < 0 && scrollAccumulator > 0) {
                                    scrollAccumulator = 0
                                }
                                scrollAccumulator += delta
                                guard Date().timeIntervalSince(lastChromeToggleDate) > 0.45 else { return }
                                if !chromeIsHidden && scrollAccumulator > 34 && newOffset > 60 {
                                    guard isVisible, case .loaded(_, let isSynced, _, _) = state, isSynced else {
                                        scrollAccumulator = 0
                                        return
                                    }
                                    chromeIsHidden = true
                                    scrollAccumulator = 0
                                    lastChromeToggleDate = .now
                                    onControlsHiddenChange(true)
                                } else if chromeIsHidden && scrollAccumulator < -26 {
                                    chromeIsHidden = false
                                    scrollAccumulator = 0
                                    lastChromeToggleDate = .now
                                    onControlsHiddenChange(false)
                                }
                            })
                            .onChange(of: activeIndex) { oldIdx, newIdx in
                                guard isSynced else { return }
                                if isBrowsing && Date().timeIntervalSince(lastUserScrollDate) > 6 {
                                    isBrowsing = false
                                }
                                countPassedLine(from: oldIdx, to: newIdx)
                                // Don't yank the ScrollView while the user is reading ahead/behind
                                guard !isBrowsing, Date().timeIntervalSince(lastUserScrollDate) > 3.5 else { return }
                                scrollToCurrent(newIdx, proxy: proxy)
                            }
                            .onChange(of: showIntroDots) { _, showing in
                                guard isSynced, showing, !isBrowsing else { return }
                                scrollToCurrent(nil, proxy: proxy)
                            }
                            .onChange(of: isBrowsing) { _, browsing in
                                // Al soltar y esperar un momento, vuelve sola a la línea actual
                                guard isSynced, !browsing, lastUserScrollDate != .distantPast else { return }
                                scrollToCurrent(activeIndex, proxy: proxy)
                            }
                            .onAppear {
                                lastAutoScrollDate = .now
                                scrollAccumulator = 0
                                if isSynced, let idx = activeIndex {
                                    proxy.scrollTo(idx, anchor: Self.activeLineAnchor)
                                }
                            }
                        }
                    }
                }
            }
            .opacity(staggerIn ? 1 : 0)
            .blur(radius: staggerIn ? 0 : 8)
            .scaleEffect(staggerIn ? 1 : 0.975)
            .offset(y: staggerIn ? 0 : 18)
            .blendMode(textBlend)
            .animation(.timingCurve(0.24, 1.02, 0.36, 1.0, duration: 0.38).delay(staggerIn ? 0.05 : 0), value: staggerIn)
        }
        .task(id: track.id) {
            guard let url = track.coverURL ?? track.thumbURL,
                  let image = await ImageCache.shared.load(url: url) else { return }
            withAnimation(.easeInOut(duration: 0.5)) { tint = Self.lyricTint(from: image) }
        }
        .modifier(GlobalFrameReader { frame in
            layerLeft = frame.minX
            layerTop = frame.minY
            layerBottom = frame.maxY
        })
        .onAppear {
            lastClockTime = self.clock.currentTime
            lastClockDate = .now
        }
        .onChange(of: self.clock.currentTime) { _, newTime in
            lastClockTime = newTime
            lastClockDate = .now
            refreshVisibleBackingVocals(at: newTime)
        }
        .onChange(of: isBrowsing) { _, _ in
            refreshVisibleBackingVocals(at: clock.currentTime)
        }
        .onChange(of: isPlaying) { _, playing in
            // En pausa vuelven los controles para poder darle play
            if !playing && chromeIsHidden { setChromeHidden(false) }
        }
        .onChange(of: translationToggleTick) { _, _ in
            toggleTranslation(for: currentLoadedLines)
        }
        .modifier(LyricsTranslationHostModifier(
            trigger: translationTrigger,
            trackId: track.id,
            targetLanguageCode: userStore.language.rawValue,
            lines: currentLoadedLines,
            onResult: { result in
                handleTranslationResult(result, for: track.id, targetLang: userStore.language.rawValue)
            },
            onFailure: { message in
                isTranslating = false
                showTranslation = false
                applyTranslationVisibility(false)
                showTranslationToast(message)
            }
        ))
        .onChange(of: track.id) { _, newTrackId in
            passedLines = 0
            setChromeHidden(false)
            isTranslating = false
            translationAnimTask?.cancel()
            let cached = LyricsTranslationCache.shared.get(trackId: newTrackId, targetLang: userStore.language.rawValue) ?? [:]
            translatedLines = cached
            let shouldShow = showTranslation && !cached.isEmpty
            translationLayoutExpanded = shouldShow
            translationTextVisible = shouldShow
            visibleBackingIDs = []
        }
        .onChange(of: userStore.language) { _, newLang in
            if let cached = LyricsTranslationCache.shared.get(trackId: track.id, targetLang: newLang.rawValue) {
                translatedLines = cached
                if showTranslation && !cached.isEmpty {
                    applyTranslationVisibility(true)
                } else {
                    applyTranslationVisibility(false)
                }
            } else {
                translatedLines = [:]
                applyTranslationVisibility(false)
                if showTranslation, !currentLoadedLines.isEmpty {
                    isTranslating = true
                    translationTrigger += 1
                }
            }
        }
        .onChange(of: state) { _, newState in
            if case .loaded(let loadedLines, let isSynced, _, _) = newState {
                hasLoadedLines = !loadedLines.isEmpty
                if showTranslation && !loadedLines.isEmpty {
                    let lang = userStore.language.rawValue
                    if let cached = LyricsTranslationCache.shared.get(trackId: track.id, targetLang: lang) {
                        translatedLines = cached
                        if !cached.isEmpty {
                            applyTranslationVisibility(true)
                        }
                    } else if !isTranslating {
                        isTranslating = true
                        translationTrigger += 1
                    }
                }
                if isSynced {
                    refreshVisibleBackingVocals(at: clock.currentTime)
                    return
                }
            } else {
                hasLoadedLines = false
                visibleBackingIDs = []
            }
            // Sin letra disponible / instrumental / deshabilitada: controles siempre visibles
            setChromeHidden(false)
        }
        .onChange(of: isVisible) { _, visible in
            passedLines = 0
            scrollAccumulator = 0
            if !visible {
                // Always resync both child & parent so closing lyrics never leaves controls stuck hidden.
                chromeIsHidden = false
                onControlsHiddenChange(false)
            } else {
                if case .loaded(_, let isSynced, _, _) = state, isSynced {
                    // keep current state on synced lyrics
                } else {
                    setChromeHidden(false)
                }
            }
        }
        .task(id: "\(isVisible)|\(track.id)|\(duration > 10 ? 1 : 0)|\(lyricsService.revision)") {
            guard isVisible else { return }
            if track.code == "yt" && duration <= 10 {
                // Wait for the real YouTube stream duration before matching lyrics so music videos
                // never lock onto mismatched studio timestamps at duration == 0.
                state = .loading
                return
            }
            if let cached = LyricsService.shared.cachedLyrics(for: track.id) {
                state = cached
                if case .loaded(let lines, _, _, _) = cached { hasLoadedLines = !lines.isEmpty } else { hasLoadedLines = false }
                if case .loaded(_, let isSynced, _, _) = cached, isSynced {
                    refreshVisibleBackingVocals(at: clock.currentTime)
                    // synced lyrics loaded
                } else {
                    setChromeHidden(false)
                }
                return
            }
            state = .loading
            hasLoadedLines = false
            setChromeHidden(false)
            let result = await LyricsService.shared.fetchLyrics(for: track, duration: duration)
            guard !Task.isCancelled else { return }
            state = result
            if case .loaded(let lines, _, _, _) = result { hasLoadedLines = !lines.isEmpty } else { hasLoadedLines = false }
            if case .loaded(_, let isSynced, _, _) = result, isSynced {
                refreshVisibleBackingVocals(at: clock.currentTime)
                // synced lyrics loaded
            } else {
                setChromeHidden(false)
            }
        }
    }

    private var currentLoadedLines: [LyricLine] {
        if case .loaded(let lines, _, _, _) = state { return lines }
        return []
    }

    /// Two-phase smooth animation:
    /// - Turning ON: expand line space first, then fade text in.
    /// - Turning OFF: fade translation text completely to 0 FIRST while keeping line space locked,
    ///   then smoothly collapse the space/spacing so lines never overlap.
    private func applyTranslationVisibility(_ visible: Bool) {
        translationAnimTask?.cancel()
        if visible {
            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30)) {
                translationLayoutExpanded = true
            }
            withAnimation(.easeOut(duration: 0.26).delay(0.05)) {
                translationTextVisible = true
            }
        } else {
            guard translationLayoutExpanded || translationTextVisible else { return }
            // Exact smooth reverse of activation: fade out quickly, then smoothly collapse space.
            withAnimation(.easeOut(duration: 0.16)) {
                translationTextVisible = false
            }
            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.30).delay(0.08)) {
                translationLayoutExpanded = false
            }
        }
    }

    private func toggleTranslation(for lines: [LyricLine]) {
        guard !lines.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if showTranslation {
            showTranslation = false
            applyTranslationVisibility(false)
            return
        }
        if #available(iOS 18.0, *) {
            let lang = userStore.language.rawValue
            if let cached = LyricsTranslationCache.shared.get(trackId: track.id, targetLang: lang) {
                if cached.isEmpty {
                    showTranslationToast(userStore.t(
                        "La letra ya está en tu idioma",
                        "Lyrics are already in your language",
                        "A letra já está no seu idioma"
                    ))
                    return
                }
                translatedLines = cached
                showTranslation = true
                applyTranslationVisibility(true)
            } else {
                isTranslating = true
                showTranslation = true
                translationTrigger += 1
            }
        } else {
            showTranslationToast(userStore.t(
                "Requiere iOS 18 o superior",
                "Requires iOS 18 or later",
                "Requer iOS 18 ou superior"
            ))
        }
    }

    private func handleTranslationResult(_ result: [Int: String], for trackId: String, targetLang: String) {
        isTranslating = false
        LyricsTranslationCache.shared.set(result, trackId: trackId, targetLang: targetLang)
        guard track.id == trackId else { return }
        if result.isEmpty {
            showTranslation = false
            applyTranslationVisibility(false)
            showTranslationToast(userStore.t(
                "La letra ya está en tu idioma",
                "Lyrics are already in your language",
                "A letra já está no seu idioma"
            ))
            return
        }
        translatedLines = result
        showTranslation = true
        applyTranslationVisibility(true)
    }

    private func showTranslationToast(_ message: String) {
        translationMessageTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) {
            translationMessage = message
        }
        translationMessageTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) {
                translationMessage = nil
            }
        }
    }

    private func scrollToCurrent(_ index: Int?, proxy: ScrollViewProxy) {
        lastAutoScrollDate = .now
        withAnimation(.timingCurve(0.25, 0.1, 0.25, 1.0, duration: 0.55)) {
            if let index {
                proxy.scrollTo(index, anchor: Self.activeLineAnchor)
            } else {
                proxy.scrollTo("intro-dots", anchor: Self.activeLineAnchor)
            }
        }
    }

    private func setChromeHidden(_ hidden: Bool) {
        if hidden {
            guard isVisible, case .loaded(_, let isSynced, _, _) = state, isSynced else {
                return
            }
        }
        chromeIsHidden = hidden
        lastChromeToggleDate = .now
        scrollAccumulator = 0
        passedLines = 0
        onControlsHiddenChange(hidden)
    }

    private func countPassedLine(from old: Int?, to new: Int?) {
        guard isVisible, isPlaying, !isScrubbing, !isBrowsing, !chromeIsHidden,
              case .loaded(_, let isSynced, _, _) = state, isSynced,
              old != nil, new != nil else { return }
        passedLines += 1
        if passedLines >= Self.linesBeforeHiding {
            setChromeHidden(true)
        }
    }

    private func userScrollChanged(_ touching: Bool) {
        if touching {
            passedLines = 0
            browseEndTask?.cancel()
            lastUserScrollDate = .now
            isBrowsing = true
        } else if isBrowsing {
            browseEndTask?.cancel()
            browseEndTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.45)) { isBrowsing = false }
            }
        }
    }

    private func effectiveLineEnd(of line: LyricLine) -> Double {
        let start = line.time ?? 0
        if let lastWordEnd = line.words.compactMap(\.endTime).max(), lastWordEnd > start + 0.1 {
            return lastWordEnd
        }
        if let explicitEnd = line.endTime, explicitEnd > start + 0.1 {
            return explicitEnd
        }
        return start + min(5.0, max(2.6, Double(line.text.count) * 0.09))
    }

    private func nextLineStartTime(after line: LyricLine, in lines: [LyricLine]) -> Double? {
        guard let idx = lines.firstIndex(where: { $0.id == line.id }),
              idx + 1 < lines.count else { return nil }
        return lines[idx + 1].time
    }

    private func currentActiveIndex(in lines: [LyricLine], at time: Double) -> Int? {
        let syncTime = time + 0.16
        var latestID: Int?
        var latestTime: Double = -.infinity
        for line in lines {
            guard let t = line.time else { continue }
            if t <= syncTime && t >= latestTime {
                latestTime = t
                latestID = line.id
            }
        }
        return latestID
    }

    /// Returns ALL lines currently being sung simultaneously (overlapping duet vocals & backing vocals/coros)
    /// so neither a second vocalist nor a coro cuts off abruptly when another line begins.
    /// Shows backing vocals/coros 0.5s before they begin and hides them 0.5s after they end,
    /// animating only when the visible set changes for smooth, zero-overhead Apple Music behavior.
    private func refreshVisibleBackingVocals(at time: Double) {
        // Backing vocals/coros remain steadily visible to keep vertical layout rock-steady
        // and eliminate abrupt screen shifting while singing.
        if !visibleBackingIDs.isEmpty { visibleBackingIDs = [] }
    }

    private func activeLineIndices(in lines: [LyricLine], at time: Double, primaryID: Int?) -> Set<Int> {
        let syncTime = time + 0.16
        var active = Set<Int>()
        for line in lines {
            guard let start = line.time, syncTime >= start else { continue }
            let releaseGrace = line.isBackground ? 0.50 : 0.25
            let effectiveEnd: Double
            if let explicitEnd = line.endTime, explicitEnd > start + 0.15 {
                effectiveEnd = explicitEnd + releaseGrace
            } else if let lastWordEnd = line.words.last?.endTime, lastWordEnd > start + 0.15 {
                effectiveEnd = lastWordEnd + releaseGrace
            } else {
                continue
            }
            if syncTime <= effectiveEnd {
                active.insert(line.id)
            }
        }
        if let primaryID {
            active.insert(primaryID)
        }
        return active
    }

    /// Returns true while waiting for the first lyric line to start (intro break).
    private func isIntroWaiting(lines: [LyricLine], at time: Double) -> Bool {
        guard let firstTime = lines.first?.time, firstTime > 1.5 else { return false }
        return (time + 0.24) < firstTime
    }

    /// Returns true when the song is in a long instrumental gap right after `line`.
    private func isInstrumentalGapAfter(line: LyricLine, in lines: [LyricLine], at time: Double) -> Bool {
        guard let start = line.time,
              let idx = lines.firstIndex(where: { $0.id == line.id }),
              idx + 1 < lines.count,
              let nextStart = lines[idx + 1].time else { return false }
        let lineEnd = effectiveLineEnd(of: line)
        guard lineEnd > start + 0.15, lineEnd < nextStart - 0.5 else { return false }
        let silentGap = nextStart - lineEnd
        guard silentGap >= 4.5 else { return false }
        // Only show dots AFTER the previous paragraph has truly finished singing
        return time >= (lineEnd + 0.25) && time < (nextStart - 0.35)
    }
}

/// iOS 17-safe wrapper around Apple's on-device Translation framework (iOS 18+).
private struct LyricsTranslationHostModifier: ViewModifier {
    let trigger: Int
    let trackId: String
    let targetLanguageCode: String
    let lines: [LyricLine]
    let onResult: ([Int: String]) -> Void
    let onFailure: (String) -> Void

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            content.modifier(LyricsTranslationTaskModifier(
                trigger: trigger,
                trackId: trackId,
                targetLanguageCode: targetLanguageCode,
                lines: lines,
                onResult: onResult,
                onFailure: onFailure
            ))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if canImport(Translation)
@available(iOS 18.0, *)
private struct LyricsTranslationTaskModifier: ViewModifier {
    let trigger: Int
    let trackId: String
    let targetLanguageCode: String
    let lines: [LyricLine]
    let onResult: ([Int: String]) -> Void
    let onFailure: (String) -> Void

    @State private var configuration: TranslationSession.Configuration? = nil

    func body(content: Content) -> some View {
        content
            .onChange(of: trigger) { _, newValue in
                guard newValue > 0, !lines.isEmpty else { return }
                let target = Locale.Language(identifier: targetLanguageCode)
                if configuration?.target != target {
                    configuration = TranslationSession.Configuration(source: nil, target: target)
                } else {
                    configuration?.invalidate()
                }
            }
            .translationTask(configuration) { session in
                let snapshotTrackId = trackId
                let snapshotLines = lines
                guard !snapshotLines.isEmpty else { return }

                var metaByID: [Int: (original: String, wrappedInParens: Bool)] = [:]
                var requests: [TranslationSession.Request] = []
                requests.reserveCapacity(snapshotLines.count)

                for line in snapshotLines {
                    let prepared = LyricsTranslationCache.prepareLineForTranslation(line.text)
                    guard !prepared.core.isEmpty else { continue }
                    metaByID[line.id] = (line.text, prepared.wrappedInParens)
                    requests.append(.init(sourceText: prepared.core, clientIdentifier: String(line.id)))
                }

                guard !requests.isEmpty else {
                    await MainActor.run { onResult([:]) }
                    return
                }

                do {
                    let responses = try await session.translations(from: requests)
                    var mapped: [Int: String] = [:]
                    for resp in responses {
                        guard let idStr = resp.clientIdentifier,
                              let lineID = Int(idStr),
                              let meta = metaByID[lineID] else { continue }
                        let formatted = LyricsTranslationCache.finalizeTranslatedLine(
                            resp.targetText,
                            wrappedInParens: meta.wrappedInParens
                        )
                        if LyricsTranslationCache.shouldDisplayTranslation(original: meta.original, translated: formatted) {
                            mapped[lineID] = formatted
                        }
                    }
                    await MainActor.run {
                        guard snapshotTrackId == trackId else { return }
                        onResult(mapped)
                    }
                } catch {
                    await MainActor.run {
                        guard snapshotTrackId == trackId else { return }
                        let msg: String
                        switch targetLanguageCode {
                        case "en": msg = "Translation unavailable right now"
                        case "pt": msg = "Tradução indisponível no momento"
                        default: msg = "Traducción no disponible ahora"
                        }
                        onFailure(msg)
                    }
                }
            }
    }
}
#endif

/// Renders a single synced lyric line with Apple Music-style depth-of-field blur,
/// precomputed word timings (zero per-frame allocations), and smooth ELRC sweep.
private struct ELRCLyricLineView: View {
    let line: LyricLine
    let isActive: Bool
    let isPast: Bool
    let distanceFromActive: Int
    let isBackingVocal: Bool
    let isPlaying: Bool
    let isBrowsing: Bool
    let tint: SIMD3<Double>
    let cascadeTrigger: Int
    let maxLineWidth: CGFloat
    let textBlend: BlendMode
    let translatedText: String?
    let translationOpacity: Double
    let timeProvider: () -> Double
    let onSeek: (Double) -> Void
    private let cachedTimings: [LyricWordTiming]
    @State private var sungExitFade: Double = 0.0
    @State private var smoothInactiveOpacity: Double = 0.13

    init(
        line: LyricLine,
        isActive: Bool,
        isPast: Bool,
        distanceFromActive: Int,
        isBackingVocal: Bool,
        isPlaying: Bool,
        isBrowsing: Bool,
        tint: SIMD3<Double>,
        cascadeTrigger: Int,
        maxLineWidth: CGFloat,
        textBlend: BlendMode,
        translatedText: String? = nil,
        translationOpacity: Double = 1.0,
        timeProvider: @escaping () -> Double,
        onSeek: @escaping (Double) -> Void
    ) {
        self.line = line
        self.isActive = isActive
        self.isPast = isPast
        self.distanceFromActive = distanceFromActive
        self.isBackingVocal = isBackingVocal
        self.isPlaying = isPlaying
        self.isBrowsing = isBrowsing
        self.tint = tint
        self.cascadeTrigger = cascadeTrigger
        self.maxLineWidth = maxLineWidth
        self.textBlend = textBlend
        self.translatedText = translatedText
        self.translationOpacity = translationOpacity
        self.timeProvider = timeProvider
        self.onSeek = onSeek
        self.cachedTimings = line.wordTimingEntries()
    }

    private var fontSize: CGFloat {
        isBackingVocal ? 20 : 30
    }

    private var wordSpacing: CGFloat {
        isBackingVocal ? 5.0 : 7.2
    }

    private var inactiveOpacity: Double {
        if isBrowsing { return isBackingVocal ? 0.30 : 0.42 }
        if isBackingVocal {
            return distanceFromActive <= 1 ? 0.30 : 0.17
        }
        switch distanceFromActive {
        case 0: return 0.34
        case 1: return isPast ? 0.24 : 0.30
        case 2: return 0.19
        default: return 0.13
        }
    }

    private var blurRadius: CGFloat {
        if isActive || isBrowsing || distanceFromActive > 8 { return 0 }
        switch distanceFromActive {
        case 0, 1: return 0.6
        case 2: return 1.2
        default: return 1.9
        }
    }

    private var tintColor: Color {
        Color(red: tint.x, green: tint.y, blue: tint.z)
    }

    /// Cascada estilo Apple Music: cada línea de abajo arranca un pelín después.
    private var cascadeLag: CGFloat {
        guard !isBrowsing, !isPast, distanceFromActive > 0 else { return 0 }
        return CGFloat(min(distanceFromActive, 3)) * 3.0
    }

    private var lineScale: CGFloat {
        // Constant 1.0 scale keeps vertical line spacing rock-steady while scrolling (zero breathing gap).
        return 1.0
    }

    var body: some View {
        VStack(alignment: line.isOppositeAligned ? .trailing : .leading, spacing: isBackingVocal ? 2 : 5) {
            Group {
                // Las líneas con tiempos por palabra usan siempre el mismo acomodo,
            // así no saltan ni cambian de renglón al volverse activas.
            if line.hasWordTimestamps, !cachedTimings.isEmpty {
                let useSyllableWave = line.hasSyllableTimestamps
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !(isActive && isPlaying))) { _ in
                    let current = isActive ? timeProvider() : 0
                    LyricsWordFlowLayout(horizontalSpacing: wordSpacing, verticalSpacing: 3, alignTrailing: line.isOppositeAligned, fallbackMaxWidth: maxLineWidth) {
                        ForEach(Array(cachedTimings.enumerated()), id: \.offset) { _, item in
                            let progress = isActive ? item.progress(at: current) : 0.0
                            ELRCWordView(
                                word: item.word,
                                progress: progress,
                                duration: max(0.08, item.end - item.start),
                                restingOpacity: isActive ? 0.34 : smoothInactiveOpacity,
                                whiteFade: isActive ? 0.0 : sungExitFade,
                                tint: tint,
                                fontSize: fontSize,
                                textBlend: textBlend,
                                allowLetterWave: useSyllableWave
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onSeek(item.start)
                            }
                        }
                    }
                    .frame(width: maxLineWidth, alignment: line.isOppositeAligned ? .trailing : .leading)
                    .transaction { tx in
                        if isActive && isPlaying {
                            tx.animation = nil
                        }
                    }
                }
            } else {
                Text(line.text)
                    .font(.system(size: fontSize, weight: isBackingVocal ? .semibold : .bold))
                    .lineSpacing(2)
                    .foregroundStyle(isActive ? Color.white.opacity(0.88) : tintColor.opacity(smoothInactiveOpacity))
                    .multilineTextAlignment(line.isOppositeAligned ? .trailing : .leading)
                    .frame(maxWidth: .infinity, alignment: line.isOppositeAligned ? .trailing : .leading)
                    .animation(.easeInOut(duration: 0.68), value: isActive)
                    .animation(.easeInOut(duration: 0.68), value: smoothInactiveOpacity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let t = line.time {
                            onSeek(t)
                        }
                    }
            }
        }
            if let translatedText, !translatedText.isEmpty {
                Text(translatedText)
                    .font(.system(size: isBackingVocal ? 13 : 16, weight: isBackingVocal ? .medium : .semibold))
                    .lineSpacing(1.5)
                    .foregroundStyle(isActive ? Color.white.opacity(isBackingVocal ? 0.65 : 0.72) : tintColor.opacity(inactiveOpacity * (isBackingVocal ? 0.80 : 0.88)))
                    .multilineTextAlignment(line.isOppositeAligned ? .trailing : .leading)
                    .frame(width: maxLineWidth, alignment: line.isOppositeAligned ? .trailing : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(translationOpacity)
                    .animation(.easeInOut(duration: 0.38), value: isActive)
                    .transition(.identity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if let t = line.time {
                            onSeek(t)
                        }
                    }
            }
        }
        .compositingGroup()
        .blur(radius: blurRadius, opaque: false)
        .animation(isBrowsing ? nil : .easeOut(duration: 0.32), value: blurRadius)
        .onAppear {
            smoothInactiveOpacity = inactiveOpacity
            sungExitFade = 0.0
        }
        .onChange(of: inactiveOpacity) { _, newOpacity in
            withAnimation(.easeInOut(duration: 0.68)) {
                smoothInactiveOpacity = newOpacity
            }
        }
        .onChange(of: isActive) { wasActive, nowActive in
            if wasActive && !nowActive {
                sungExitFade = 1.0
                withAnimation(.easeInOut(duration: 0.72)) {
                    sungExitFade = 0.0
                }
            } else if !wasActive && nowActive {
                withAnimation(.easeOut(duration: 0.14)) {
                    sungExitFade = 0.0
                }
            }
        }
    }
}

/// Una palabra que se va "pintando" de izquierda a derecha con un borde difuso.
private struct ELRCWordView: View {
    let word: String
    /// 0 = sin cantar, 1 = ya cantada.
    let progress: Double
    /// Duración de la palabra/nota en segundos (para intensificar el halo en notas largas).
    var duration: Double = 0.4
    var restingOpacity: Double = 0.40
    var whiteFade: Double = 0.0
    var tint = SIMD3<Double>(1, 1, 1)
    var fontSize: CGFloat = 30
    var textBlend: BlendMode = .plusLighter
    /// Enables the per-letter wave lift only for true syllable-synced lines.
    var allowLetterWave: Bool = false

    private static var glyphOffsetCache: [String: [CGFloat]] = [:]

    /// Computes exact CoreText kerned X origin for each character in `word`
    /// so the wave animation moves letters purely vertically (zero horizontal spread/snap).
    private static func characterOffsets(for word: String, fontSize: CGFloat) -> [CGFloat] {
        let key = "\(Int((fontSize * 10).rounded()))|\(word)"
        if let cached = glyphOffsetCache[key] { return cached }
        let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
        let attr = NSAttributedString(string: word, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(attr)
        var offsets: [CGFloat] = []
        offsets.reserveCapacity(word.count)
        var idx = word.startIndex
        while idx < word.endIndex {
            let utf16Offset = word.utf16.distance(from: word.startIndex, to: idx)
            var secondary: CGFloat = 0
            offsets.append(CTLineGetOffsetForStringIndex(line, utf16Offset, &secondary))
            idx = word.index(after: idx)
        }
        if glyphOffsetCache.count > 1024 { glyphOffsetCache.removeAll(keepingCapacity: true) }
        glyphOffsetCache[key] = offsets
        return offsets
    }

    private var fill: LinearGradient {
        let clamped = min(1.0, max(0.0, progress))
        let sungAlpha: Double = 0.84
        let soft: Double = 0.48
        let head: Double = clamped * (1.0 + soft)
        let from: Double = min(1.0, max(0.0, head - soft))
        let to: Double = min(1.0, max(from, head))
        // Entrada y salida continuas para evitar el destello blanco brusco al cruzar 0 o 1
        let enterT = min(1.0, max(0.0, clamped / 0.18))
        let exitT = min(1.0, max(0.0, (clamped - 0.82) / 0.18))
        let enterSmooth = enterT * enterT * (3.0 - 2.0 * enterT)
        let exitSmooth = exitT * exitT * (3.0 - 2.0 * exitT)

        let leftColor = Color(
            red: tint.x + (1.0 - tint.x) * enterSmooth,
            green: tint.y + (1.0 - tint.y) * enterSmooth,
            blue: tint.z + (1.0 - tint.z) * enterSmooth,
            opacity: restingOpacity + (sungAlpha - restingOpacity) * enterSmooth
        )
        let rightColor = Color(
            red: tint.x + (1.0 - tint.x) * exitSmooth,
            green: tint.y + (1.0 - tint.y) * exitSmooth,
            blue: tint.z + (1.0 - tint.z) * exitSmooth,
            opacity: restingOpacity + (sungAlpha - restingOpacity) * exitSmooth
        )
        return LinearGradient(
            stops: [
                .init(color: leftColor, location: CGFloat(from)),
                .init(color: rightColor, location: CGFloat(to))
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    var body: some View {
        let clamped = min(1.0, max(0.0, progress))
        // Solo las palabras largas/sostenidas (>= 0.55s) hacen la ola encadenada letra por letra.
        let holdFactor = allowLetterWave ? min(1.0, max(0.0, (duration - 0.55) / 0.80)) : 0.0

        if holdFactor <= 0.02 || clamped <= 0.001 || clamped >= 0.999 {
            // Palabras rápidas o en reposo: degradado continuo con kerning nativo exacto (cero saltitos)
            let glowWave = (clamped > 0.005 && clamped < 0.995) ? sin(clamped * .pi) : 0.0
            let innerGlow = glowWave * (0.10 + 0.20 * holdFactor)
            let outerGlow = glowWave * (0.06 + 0.24 * holdFactor)
            let hasGlow = innerGlow > 0.004 || outerGlow > 0.004
            if clamped <= 0.001 {
                let wf = min(1.0, max(0.0, whiteFade))
                let baseTint = Color(red: tint.x, green: tint.y, blue: tint.z)
                Text(word)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundStyle(baseTint)
                    .opacity(restingOpacity)
                    .overlay {
                        if wf > 0.001 {
                            Text(word)
                                .font(.system(size: fontSize, weight: .bold))
                                .foregroundStyle(Color.white.opacity(0.84))
                                .opacity(wf)
                        }
                    }
            } else {
                Text(word)
                    .font(.system(size: fontSize, weight: .bold))
                    .foregroundStyle(fill)
                    .shadow(color: hasGlow ? .white.opacity(innerGlow) : .clear, radius: hasGlow ? 4.0 + 4.5 * holdFactor : 0)
                    .shadow(color: hasGlow ? .white.opacity(outerGlow) : .clear, radius: hasGlow ? 10.0 + 13.0 * holdFactor : 0)
                    .blendMode(textBlend)
            }
        } else {
            // Palabras sostenidas estilo Apple Music ("Sweater Weather"):
            // renderizado exacto por glifo en Canvas + CoreText usando un único CTLine
            // (kerning nativo exacto, cero separación entre letras) con ola suave de respiración
            // (+6% de escala y +1.6pt de flote letra por letra) y halo difuso.
            let maxScale = 0.06 * holdFactor
            let maxLift = 1.6 * holdFactor
            let pad: CGFloat = 14

            Text(word)
                .font(.system(size: fontSize, weight: .bold))
                .hidden()
                .overlay {
                    Canvas(rendersAsynchronously: false) { context, canvasSize in
                        let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
                        let ctFont = font as CTFont
                        let attr = NSAttributedString(string: word, attributes: [.font: font])
                        let ctLine = CTLineCreateWithAttributedString(attr)
                        let totalGlyphs = max(1, CTLineGetGlyphCount(ctLine))
                        let runs = CTLineGetGlyphRuns(ctLine) as? [CTRun] ?? []

                        let lineHeight = font.ascender - font.descender
                        let baselineY = pad + (canvasSize.height - pad * 2 - lineHeight) * 0.5 + font.ascender
                        let capMidY = font.capHeight * 0.5

                        let spread = min(0.32, 0.08 * Double(max(0, totalGlyphs - 1)))
                        let riseDur = max(0.30, 0.52 - spread * 0.55)
                        let fallDur = max(0.28, 0.48 - spread * 0.85)
                        let fillSpread = min(0.62, 0.22 + spread)
                        let fillDur = max(0.28, 1.0 - fillSpread)

                        context.withCGContext { cg in
                            cg.saveGState()
                            cg.textMatrix = .identity
                            cg.translateBy(x: pad, y: baselineY)
                            cg.scaleBy(x: 1, y: -1)

                            var globalIdx = 0
                            for run in runs {
                                let count = CTRunGetGlyphCount(run)
                                guard count > 0 else { continue }
                                var glyphs = [CGGlyph](repeating: 0, count: count)
                                var positions = [CGPoint](repeating: .zero, count: count)
                                var advances = [CGSize](repeating: .zero, count: count)
                                let range = CFRangeMake(0, count)
                                CTRunGetGlyphs(run, range, &glyphs)
                                CTRunGetPositions(run, range, &positions)
                                CTRunGetAdvances(run, range, &advances)

                                for i in 0..<count {
                                    let u = (Double(globalIdx) + 0.5) / Double(totalGlyphs)
                                    globalIdx += 1

                                    let riseStart = u * spread
                                    let fallStart = 0.50 + u * spread
                                    let riseT = min(1.0, max(0.0, (clamped - riseStart) / riseDur))
                                    let riseSmooth = riseT * riseT * (3.0 - 2.0 * riseT)
                                    let fallT = min(1.0, max(0.0, (clamped - fallStart) / fallDur))
                                    let fallSmooth = fallT * fallT * (3.0 - 2.0 * fallT)
                                    let breath = max(0.0, riseSmooth - fallSmooth)

                                    let fillStart = max(0.0, u * fillSpread)
                                    let fillT = min(1.0, max(0.0, (clamped - fillStart) / fillDur))
                                    let fillSmooth = fillT * fillT * (3.0 - 2.0 * fillT)

                                    let r = tint.x + (1.0 - tint.x) * fillSmooth
                                    let g = tint.y + (1.0 - tint.y) * fillSmooth
                                    let b = tint.z + (1.0 - tint.z) * fillSmooth
                                    let a = restingOpacity + (0.84 - restingOpacity) * fillSmooth

                                    let s = CGFloat(1.0 + maxScale * breath)
                                    let yLift = CGFloat(maxLift * breath)
                                    let pivotX = positions[i].x + advances[i].width * 0.5
                                    let glowAlpha = breath * (0.34 + 0.30 * holdFactor)

                                    cg.saveGState()
                                    cg.translateBy(x: pivotX, y: capMidY + yLift)
                                    cg.scaleBy(x: s, y: s)
                                    cg.translateBy(x: -pivotX, y: -capMidY)
                                    if glowAlpha > 0.004 {
                                        let glowColor = UIColor.white.withAlphaComponent(glowAlpha).cgColor
                                        cg.setShadow(offset: .zero, blur: CGFloat(9.5 + 11.5 * holdFactor), color: glowColor)
                                    } else {
                                        cg.setShadow(offset: .zero, blur: 0, color: nil)
                                    }
                                    cg.setFillColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
                                    var glyph = glyphs[i]
                                    var pos = positions[i]
                                    CTFontDrawGlyphs(ctFont, &glyph, &pos, 1, cg)
                                    cg.restoreGState()
                                }
                            }
                            cg.restoreGState()
                        }
                    }
                    .padding(-pad)
                }
                .blendMode(textBlend)
        }
    }
}

/// Lightweight wrapping horizontal flow layout for word-by-word ELRC lyrics.
private struct LyricsWordFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 7
    var verticalSpacing: CGFloat = 3
    var alignTrailing: Bool = false
    var fallbackMaxWidth: CGFloat = 340

    private func buildRows(maxWidth: CGFloat, subviews: Subviews) -> [[(LayoutSubview, CGSize)]] {
        var rows: [[(LayoutSubview, CGSize)]] = []
        var currentRow: [(LayoutSubview, CGSize)] = []
        var currentWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let needed = currentRow.isEmpty ? size.width : (currentWidth + horizontalSpacing + size.width)
            if !currentRow.isEmpty && needed > maxWidth {
                rows.append(currentRow)
                currentRow = [(subview, size)]
                currentWidth = size.width
            } else {
                currentRow.append((subview, size))
                currentWidth = needed
            }
        }
        if !currentRow.isEmpty {
            rows.append(currentRow)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedW = proposal.width ?? fallbackMaxWidth
        let maxWidth = (proposedW.isFinite && proposedW > 0) ? min(proposedW, fallbackMaxWidth) : fallbackMaxWidth
        let rows = buildRows(maxWidth: maxWidth, subviews: subviews)
        guard !rows.isEmpty else { return .zero }

        var totalHeight: CGFloat = 0
        for (idx, row) in rows.enumerated() {
            let rowHeight = row.map { $0.1.height }.max() ?? 0
            totalHeight += rowHeight
            if idx + 1 < rows.count {
                totalHeight += verticalSpacing
            }
        }
        return CGSize(width: maxWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = (bounds.width.isFinite && bounds.width > 0) ? min(bounds.width, fallbackMaxWidth) : fallbackMaxWidth
        let rows = buildRows(maxWidth: maxWidth, subviews: subviews)
        var currentY = bounds.minY
        for row in rows {
            let rowWidth = row.reduce(CGFloat(0)) { $0 + $1.1.width } + CGFloat(max(0, row.count - 1)) * horizontalSpacing
            let rowHeight = row.map { $0.1.height }.max() ?? 0
            var currentX = alignTrailing ? max(bounds.minX, bounds.maxX - rowWidth) : bounds.minX
            for (subview, size) in row {
                subview.place(
                    at: CGPoint(x: currentX, y: currentY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                currentX += size.width + horizontalSpacing
            }
            currentY += rowHeight + verticalSpacing
        }
    }
}


/// Detects vertical scroll offset changes inside the lyrics ScrollView to auto-hide/show
/// the bottom player chrome (matching Apple Podcasts transcript behavior).
/// Reliable iOS 18+ scroll-offset observer for the Queue ScrollView so collapsing
/// the mini header / artwork and pulling down to reveal History fire on every frame.
private struct LyricsLiquidGlassCapsuleModifier: ViewModifier {
    let fallbackBlend: BlendMode

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .glassEffect(.clear, in: Capsule())
        } else {
            content
                .background(Capsule().fill(Color.white.opacity(0.22)))
                .blendMode(fallbackBlend)
        }
    }
}

private struct QueueScrollObserverModifier: ViewModifier {
    let onOffsetChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geo in
                -(geo.contentOffset.y + geo.contentInsets.top)
            } action: { _, newValue in
                onOffsetChange(newValue)
            }
        } else {
            content
        }
    }
}

private struct LyricsScrollDirectionModifier: ViewModifier {
    let onUserTouch: (Bool) -> Void
    let onOffsetChange: (CGFloat) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, newValue in
                onOffsetChange(newValue)
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting {
                    onUserTouch(true)
                } else if phase == .idle {
                    onUserTouch(false)
                }
            }
        } else {
            content
        }
    }
}


/// Tres puntos estilo Apple Music: se van llenando durante la intro o el solo,
/// respiran, y hacen un pequeño "pop" justo antes de que entre la voz.
private struct LyricsWaitingDotsView: View {
    let isAnimating: Bool
    let start: Double
    let end: Double
    let timeProvider: () -> Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isAnimating)) { context in
            let now = timeProvider()
            let progress: Double = min(1.0, max(0.0, (now - start) / max(0.5, end - start)))
            let exit: Double = min(1.0, max(0.0, (end - now) / 0.7))
            let breath: Double = 1.0 + 0.08 * sin(context.date.timeIntervalSinceReferenceDate * 2.4)
            let pop: Double = 0.5 + 0.5 * exit + 0.3 * sin(exit * Double.pi)

            HStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { idx in
                    let fill: Double = min(1.0, max(0.0, progress * 3.0 - Double(idx)))
                    Circle()
                        .fill(Color.white.opacity(0.28 + 0.68 * fill))
                        .frame(width: 14, height: 14)
                }
            }
            .scaleEffect(exit < 1.0 ? pop : breath)
            .opacity(exit)
            .padding(.vertical, 6)
            .padding(.leading, 2)
        }
    }
}

// MARK: - Global Frame Reader

private struct GlobalFrameReader: ViewModifier {
    let onChange: (CGRect) -> Void

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    let frame = proxy.frame(in: .global)
                    Color.clear
                        .onAppear {
                            if frame != .zero { onChange(frame) }
                        }
                        .onChange(of: frame) { _, newFrame in
                            if newFrame != .zero { onChange(newFrame) }
                        }
                }
            )
    }
}


// MARK: - Lyrics Provider Picker Sheet (triggered cleanly from the "..." menu)
private struct LyricsProviderPickerSheet: View {
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var lyricsService = LyricsService.shared
    @Environment(\.dismiss) private var dismiss

    let track: PlayableTrack
    let duration: Double

    @State private var loadingProvider: LyricsProvider? = nil
    @State private var isResettingAuto = false

    var body: some View {
        ZStack(alignment: .top) {
            Color(red: 0.08, green: 0.08, blue: 0.09)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(userStore.t("Elegir proveedor de letras", "Choose lyrics provider", "Escolher provedor de letras"))
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                        Text(track.artist.isEmpty ? track.title : "\(track.title) · \(track.artist)")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 20)
                .padding(.top, 22)
                .padding(.bottom, 16)

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 10) {
                        ForEach(LyricsProvider.allCases) { provider in
                            providerRow(for: provider)
                        }

                        Button {
                            guard loadingProvider == nil, !isResettingAuto else { return }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            isResettingAuto = true
                            Task {
                                _ = await lyricsService.resetToAutoProvider(for: track, duration: duration)
                                await MainActor.run {
                                    isResettingAuto = false
                                    dismiss()
                                }
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(Color.white.opacity(0.10))
                                        .frame(width: 40, height: 40)
                                    if isResettingAuto {
                                        ProgressView()
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "wand.and.stars")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(.white.opacity(0.85))
                                    }
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(userStore.t("Automático (recomendado)", "Automatic (recommended)", "Automático (recomendado)"))
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.white)
                                    Text(userStore.t("Elige la mejor sincronización disponible", "Picks the best synced lyrics available", "Escolhe a melhor sincronização disponível"))
                                        .font(.system(size: 13))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color.white.opacity(0.05))
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(loadingProvider != nil || isResettingAuto)
                        .padding(.top, 6)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 28)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func providerRow(for provider: LyricsProvider) -> some View {
        let isActive = lyricsService.activeProvider(for: track.id) == provider
        let cached = lyricsService.cachedProviderResult(for: track.id, provider: provider)
        let isBusy = loadingProvider == provider
        let isLoaded: Bool = {
            if case .loaded = cached { return true }
            return false
        }()
        let isNotFound: Bool = {
            if case .notFound = cached { return true }
            return false
        }()

        let statusText: String = {
            if isBusy {
                return userStore.t("Buscando letra...", "Fetching lyrics...", "Buscando letra...")
            }
            if isActive {
                return userStore.t("Proveedor actual", "Current provider", "Provedor atual")
            }
            if isLoaded {
                return userStore.t("Letra encontrada · Toca para usarla", "Lyrics found · Tap to use", "Letra encontrada · Toque para usar")
            }
            if isNotFound {
                return userStore.t("No encontrada en este proveedor", "Not found on this provider", "Não encontrada neste provedor")
            }
            return userStore.t("Toca para obtener", "Tap to fetch", "Toque para obter")
        }()

        let badgeText: String? = {
            guard case .loaded(_, let isSynced, let isELRC, _) = cached else { return nil }
            if isELRC { return userStore.t("Sílabas", "Syllables", "Sílabas") }
            if isSynced { return userStore.t("Sincronizada", "Synced", "Sincronizada") }
            return userStore.t("Texto", "Plain", "Texto")
        }()

        Button {
            guard loadingProvider == nil, !isResettingAuto else { return }
            if isActive {
                dismiss()
                return
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            loadingProvider = provider
            Task {
                let result = await lyricsService.selectOrFetchLyrics(for: track, duration: duration, from: provider)
                await MainActor.run {
                    loadingProvider = nil
                    if case .loaded = result {
                        dismiss()
                    }
                }
            }
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(isActive ? Color.white : Color.white.opacity(0.11))
                        .frame(width: 40, height: 40)

                    if isBusy {
                        ProgressView()
                            .tint(.white)
                    } else if isActive {
                        Image(systemName: "checkmark")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.black)
                    } else if isLoaded {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                    } else if isNotFound {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.45))
                    } else {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(provider.displayName)
                            .font(.system(size: 16.5, weight: .semibold))
                            .foregroundStyle(.white)
                        if let badgeText {
                            Text(badgeText)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(isActive ? .black : .white.opacity(0.88))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule()
                                        .fill(isActive ? Color.white.opacity(0.92) : Color.white.opacity(0.14))
                                )
                        }
                    }
                    Text(statusText)
                        .font(.system(size: 13))
                        .foregroundStyle(isNotFound ? .white.opacity(0.38) : .white.opacity(0.58))
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isActive ? Color.white.opacity(0.12) : Color.white.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(isActive ? Color.white.opacity(0.24) : Color.clear, lineWidth: 0.8)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loadingProvider != nil || isResettingAuto)
        .opacity(isNotFound ? 0.65 : 1.0)
    }
}


// MARK: - Inline Music Video Player (uses AVPlayerLayer + automatic PiP when video mode is active)
private struct NowPlayingVideoPlayerView: UIViewRepresentable {
    let player: AVPlayer
    let manager: AudioPlayerManager
    let allowAutoPiP: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(manager: manager)
    }

    func makeUIView(context: Context) -> VideoContainerView {
        let view = VideoContainerView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        context.coordinator.manager = manager
        context.coordinator.setupPiP(for: view.playerLayer, allowAutoPiP: allowAutoPiP)
        return view
    }

    func updateUIView(_ uiView: VideoContainerView, context: Context) {
        context.coordinator.manager = manager
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        context.coordinator.setupPiP(for: uiView.playerLayer, allowAutoPiP: allowAutoPiP)
    }

    final class VideoContainerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    final class Coordinator: NSObject, AVPictureInPictureControllerDelegate {
        weak var manager: AudioPlayerManager?
        var pipController: AVPictureInPictureController?

        init(manager: AudioPlayerManager?) {
            self.manager = manager
        }

        func setupPiP(for playerLayer: AVPlayerLayer, allowAutoPiP: Bool) {
            guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
            if let existing = pipController, existing.playerLayer === playerLayer {
                existing.canStartPictureInPictureAutomaticallyFromInline = allowAutoPiP
                return
            }
            let pip = AVPictureInPictureController(playerLayer: playerLayer)
            pip?.canStartPictureInPictureAutomaticallyFromInline = allowAutoPiP
            pip?.delegate = self
            pipController = pip
        }

        func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            Task { @MainActor [weak self] in
                guard let mgr = self?.manager else { return }
                mgr.isPiPActive = true
                mgr.setVideoTracksEnabled(true, on: mgr.activeVideoPlayer?.currentItem)
            }
        }

        func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            Task { @MainActor [weak self] in
                guard let mgr = self?.manager else { return }
                mgr.isPiPActive = false
                // Wait briefly for iOS to finalize PiP close (pause vs restore inline)
                try? await Task.sleep(nanoseconds: 150_000_000)
                mgr.syncPlaybackStateFromPlayer()
                if mgr.isPlaying {
                    mgr.setVideoTracksEnabled(mgr.isVideoModeActive, on: mgr.activeVideoPlayer?.currentItem)
                }
            }
        }

        func pictureInPictureController(
            _ pictureInPictureController: AVPictureInPictureController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            Task { @MainActor [weak self] in
                guard let mgr = self?.manager else { return }
                mgr.setVideoTracksEnabled(true, on: mgr.activeVideoPlayer?.currentItem)
            }
            completionHandler(true)
        }
    }
}


// MARK: - Native iOS Fullscreen Video Player (supports landscape rotation, native controls & auto PiP)
private struct FullscreenVideoPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer
    let allowAutoPiP: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        controller.entersFullScreenWhenPlaybackBegins = false
        controller.exitsFullScreenWhenPlaybackEnds = false
        controller.allowsPictureInPicturePlayback = allowAutoPiP
        controller.canStartPictureInPictureAutomaticallyFromInline = allowAutoPiP
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
        uiViewController.allowsPictureInPicturePlayback = allowAutoPiP
        uiViewController.canStartPictureInPictureAutomaticallyFromInline = allowAutoPiP
    }
}


// MARK: - Playback Speed Popover (Apple Podcasts style)
private func formatSpeedLabel(_ rate: Float) -> String {
    let rounded = (rate * 10).rounded() / 10
    if abs(rounded - rounded.rounded()) < 0.01 {
        return "\(Int(rounded.rounded()))×"
    }
    return String(format: "%.1f×", rounded)
}

private struct VideoSpeedPopover: View {
    let rate: Float
    @Binding var rulerMode: Bool
    let onChange: (Float) -> Void

    private let presets: [Float] = [0.8, 1.0, 1.3, 1.5, 1.8, 2.0]
    private let ticks: [Float] = stride(from: 0.5, through: 2.01, by: 0.1).map { Float(($0 * 10).rounded() / 10) }

    var body: some View {
        VStack(spacing: 14) {
            if !rulerMode {
                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { preset in
                        let selected = abs(rate - preset) < 0.05
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onChange(preset)
                        } label: {
                            Text(selected ? formatSpeedLabel(preset) : (preset == floor(preset) ? "\(Int(preset))" : String(format: "%.1f", preset)))
                                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(selected ? .black : .white.opacity(0.9))
                                .frame(width: 40, height: 40)
                                .background(selected ? Color.white.opacity(0.92) : Color.white.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .simultaneousGesture(
                            LongPressGesture(minimumDuration: 0.25).onEnded { _ in
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                    rulerMode = true
                                }
                            }
                        )
                    }
                }
                Text("Desliza para mostrar más velocidades")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
            } else {
                HStack(spacing: 12) {
                    Image(systemName: "tortoise.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.75))
                    HStack(spacing: 6) {
                        ForEach(ticks, id: \.self) { tick in
                            let isActive = abs(rate - tick) < 0.05
                            let isMajor = abs(tick - 1.0) < 0.01 || abs(tick - 1.5) < 0.01 || abs(tick - 2.0) < 0.01 || abs(tick - 0.5) < 0.01
                            Capsule()
                                .fill(isActive ? Color.white : Color.white.opacity(isMajor ? 0.55 : 0.28))
                                .frame(width: isActive ? 3.5 : 2, height: isActive ? 24 : (isMajor ? 18 : 12))
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let totalW = CGFloat(ticks.count - 1) * 8.0
                                let ratio = max(0, min(1, value.location.x / max(totalW, 1)))
                                let raw = 0.5 + Float(ratio) * 1.5
                                let snapped = (raw * 10).rounded() / 10
                                if abs(snapped - rate) >= 0.05 {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    onChange(snapped)
                                }
                            }
                    )
                    Image(systemName: "hare.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.75))
                }
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        rulerMode = false
                    }
                } label: {
                    Text("Velocidad: \(formatSpeedLabel(rate)) · Volver")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minWidth: 290)
        .preferredColorScheme(.dark)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { _ in
                    if !rulerMode {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            rulerMode = true
                        }
                    }
                }
        )
    }
}
