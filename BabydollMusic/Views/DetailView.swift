import SwiftUI
import UIKit

struct DetailView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var userStore: UserStore
    @ObservedObject private var cal = NowPlayingCalibrator.shared
    @ObservedObject private var heroTuning = SplitHeroTuning.shared
    @Environment(\.openURL) private var openURL

    let node: CatalogNode
    var fallbackCoverURL: URL? = nil
    var fallbackThumbURL: URL? = nil
    var isSheet: Bool = false

    @State private var trackForPlaylist: PlayableTrack?
    @State private var showFullDescription = false
    @State private var albumGenre: String? = nil
    @State private var albumQualityLabel: String? = nil
    @State private var heroAppeared = false
    @State private var animatedHeroURL: URL?

    private var useExpandedHero: Bool {
        switch userStore.animatedArtworkMode {
        case .off:
            return false
        case .availableOnly:
            return animatedHeroURL != nil
        case .forceExpanded:
            return true
        }
    }

    private var artworkTaskID: String {
        "\(userStore.animatedArtworkMode.rawValue)|\(node.displayTitle.lowercased())"
    }

    private var heroCoverURL: URL? {
        node.bestCoverURL ?? fallbackCoverURL
    }

    private var directTracks: [PlayableTrack] {
        node.orderedPlayableTracks(fallbackCoverURL: heroCoverURL, fallbackThumbURL: fallbackThumbURL)
    }

    private var allPlayableTracks: [PlayableTrack] {
        node.allTracksRecursive(parentCoverURL: heroCoverURL, parentThumbURL: fallbackThumbURL)
    }

    private var descriptionText: String {
        node.description?.text(for: userStore.language).trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if useExpandedHero {
                    ArtistSolidBottomBackground(
                        imageURL: heroCoverURL,
                        videoURL: userStore.animatedArtworkMode != .off ? animatedHeroURL : nil
                    )
                } else {
                    DynamicAmbientBackground(
                        url: heroCoverURL,
                        isAnimating: true,
                        tuning: cal.albumNormal
                    )
                }
            }
            .overlay(
                Color.black.opacity(useExpandedHero ? heroTuning.ambientDim : 0.0)
                    .allowsHitTesting(false)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(spacing: 20) {
                if useExpandedHero {
                    let activeVideoURL: URL? = userStore.animatedArtworkMode != .off ? animatedHeroURL : nil
                    ZStack(alignment: .bottom) {
                        InlineArtistHeroArtwork(
                            imageURL: heroCoverURL,
                            animatedVideoURL: activeVideoURL,
                            height: CGFloat(heroTuning.heroHeight)
                        )
                        .id("dv_hero_\(node.id)_\(activeVideoURL?.absoluteString ?? heroCoverURL?.absoluteString ?? "")")

                        VStack(spacing: 4) {
                            Text(node.displayTitle)
                                .font(.system(size: 24, weight: .bold))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(heroTuning.textShadowOpacity), radius: CGFloat(heroTuning.textShadowRadius), x: 0, y: 2)
                                .blendMode(.plusLighter)
                                .padding(.horizontal, 20)

                            Text("Ariana Grande")
                                .font(.system(size: 20, weight: .regular))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(heroTuning.textShadowOpacity * 0.75), radius: CGFloat(heroTuning.textShadowRadius * 0.6), x: 0, y: 1)
                                .blendMode(.plusLighter)

                            AlbumMetadataLineView(
                                genre: albumGenre,
                                year: node.year,
                                qualityLabel: albumQualityLabel,
                                qualityIcon: albumQualityLabel == "MP3" ? nil : "waveform"
                            )
                            .shadow(color: .black.opacity(heroTuning.textShadowOpacity * 0.75), radius: CGFloat(heroTuning.textShadowRadius * 0.6), x: 0, y: 1)
                            .padding(.top, 2)
                        }
                        .padding(.bottom, 8)
                        .offset(y: CGFloat(heroTuning.textOffsetY) + 20)
                    }
                }

                // Header artwork (standard mode) + title + Play/Shuffle pills (matches YouTubeCollectionView)
                VStack(spacing: 14) {
                    if !useExpandedHero {
                        CachedCoverImage(
                            url: heroCoverURL,
                            fallbackURLs: node.candidateCoverURLs(preferLarge: true),
                            cornerRadius: 18
                        )
                        .frame(width: 248, height: 248)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(.white.opacity(0.10), lineWidth: 0.6)
                        )
                        .shadow(color: .black.opacity(0.40), radius: 22, x: 0, y: 12)
                        .scaleEffect(heroAppeared ? 1.0 : 0.93)
                        .opacity(heroAppeared ? 1.0 : 0.0)
                        .padding(.top, isSheet ? 44 : 8)
                        .onAppear {
                            withAnimation(.spring(response: 0.48, dampingFraction: 0.84)) {
                                heroAppeared = true
                            }
                        }

                        VStack(spacing: 4) {
                            Text(node.displayTitle)
                                .font(.system(size: 23, weight: .bold))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.26), radius: 10, x: 0, y: 2)
                                .blendMode(.plusLighter)
                                .padding(.horizontal, 20)

                            Text("Ariana Grande")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.20), radius: 8, x: 0, y: 1)
                                .blendMode(.plusLighter)

                            AlbumMetadataLineView(
                                genre: albumGenre,
                                year: node.year,
                                qualityLabel: albumQualityLabel,
                                qualityIcon: albumQualityLabel == "MP3" ? nil : "waveform"
                            )
                            .padding(.top, 2)
                        }
                    }

                    // Babydoll Music album action row: max 3 buttons (Shuffle | «Reproducir» pill | Download)
                    HStack(spacing: 14) {
                        if !allPlayableTracks.isEmpty {
                            VibrantIconCircleButton(
                                systemName: "shuffle",
                                iconSize: 17,
                                accessibilityLabel: userStore.t("Aleatorio", "Shuffle", "Aleatório")
                            ) {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.playShuffled(list: allPlayableTracks, source: node.displayTitle)
                            }

                            VibrantPlayPillButton(
                                title: userStore.t("Reproducir", "Play", "Reproduzir")
                            ) {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                userStore.recordRecentAlbum(node.id)
                                player.play(track: allPlayableTracks[0], in: allPlayableTracks, source: node.displayTitle)
                            }
                        }

                        if let code = node.code, let dlURL = AppConfig.collectionDownloadURL(code: code) {
                            VibrantIconCircleButton(
                                systemName: "arrow.down.to.line",
                                iconSize: 17,
                                accessibilityLabel: userStore.t("Descargar álbum", "Download Album", "Baixar álbum")
                            ) {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                openURL(dlURL)
                            }
                        }
                    }
                    .padding(.top, 4)
                    .offset(y: useExpandedHero ? CGFloat(heroTuning.buttonsOffsetY) : 0)
                }
                .padding(.top, useExpandedHero ? 20 : 18)

                // Description preview matching YouTubeCollectionView / Apple Music style (below action buttons)
                if !descriptionText.isEmpty {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showFullDescription = true
                    } label: {
                        VStack(spacing: 12) {
                            ZStack(alignment: .bottomTrailing) {
                                Text(descriptionText)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.38))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .mask(
                                        VStack(spacing: 0) {
                                            Color.black
                                            LinearGradient(
                                                stops: [
                                                    .init(color: .black, location: 0.0),
                                                    .init(color: .black, location: 0.84),
                                                    .init(color: .clear, location: 0.90),
                                                    .init(color: .clear, location: 1.0)
                                                ],
                                                startPoint: .leading,
                                                endPoint: .trailing
                                            )
                                        }
                                    )
                                    .vibrantSecondary(.plusLighter)

                                Text(userStore.t("MÁS", "MORE", "MAIS"))
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.leading, 6)
                            }

                            Divider()
                                .overlay(Color.white.opacity(0.14))
                                .blendMode(.plusLighter)
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, useExpandedHero ? 2 : 10)
                        .padding(.bottom, -12)
                        .offset(y: useExpandedHero ? CGFloat(heroTuning.buttonsOffsetY) + 8 : 0)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Divider()
                        .overlay(Color.white.opacity(0.14))
                        .blendMode(.plusLighter)
                        .padding(.horizontal, 20)
                        .padding(.top, useExpandedHero ? 6 : 12)
                        .padding(.bottom, -12)
                        .offset(y: useExpandedHero ? CGFloat(heroTuning.buttonsOffsetY) + 8 : 0)
                }

                // Subsections (eras / discs / editions)
                if let sections = node.sections, !sections.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        LazyVStack(spacing: 0) {
                            ForEach(sections) { sec in
                                NavigationLink {
                                    DetailView(
                                        node: sec,
                                        fallbackCoverURL: heroCoverURL,
                                        fallbackThumbURL: node.thumbCoverURL ?? fallbackThumbURL
                                    )
                                } label: {
                                    HStack(spacing: 12) {
                                        CachedCoverImage(
                                            url: sec.thumbCoverURL ?? heroCoverURL,
                                            cornerRadius: 10
                                        )
                                        .frame(width: 54, height: 54)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(sec.displayTitle)
                                                .font(.system(size: 16, weight: .semibold))
                                                .foregroundStyle(.white.opacity(0.92))
                                                .blendMode(.plusLighter)
                                                .lineLimit(1)
                                            if sec.totalTrackCount > 0 {
                                                Text("\(sec.totalTrackCount) " + userStore.t("pistas", "tracks", "faixas"))
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(.white.opacity(0.55))
                                                    .vibrantSecondary(.plusLighter)
                                            }
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white.opacity(0.45))
                                            .vibrantSecondary(.plusLighter)
                                    }
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Divider().overlay(Color.white.opacity(0.14)).blendMode(.plusLighter).padding(.leading, 86).padding(.trailing, 20)
                            }
                        }
                    }
                }

                // Direct tracks
                if !directTracks.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        if node.hasSubsections {
                            Text(userStore.t("Canciones", "Tracks", "Músicas"))
                                .font(.system(size: 18, weight: .bold))
                                .foregroundStyle(.white.opacity(0.95))
                                .padding(.horizontal, 20)
                                .padding(.bottom, 4)
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(Array(directTracks.enumerated()), id: \.offset) { idx, track in
                                TrackRowView(
                                    track: track,
                                    indexNumber: idx + 1,
                                    useVibrancy: true,
                                    onAddToPlaylist: { trackForPlaylist = track },
                                    onTap: {
                                        userStore.recordRecentAlbum(node.id)
                                        player.play(track: track, in: directTracks, source: node.displayTitle)
                                    }
                                )
                                .padding(.horizontal, 20)
                                .environment(\.colorScheme, .dark)
                                Divider().overlay(Color.white.opacity(0.12)).blendMode(.plusLighter).padding(.leading, 68).padding(.trailing, 24)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    if let year = node.year, !year.isEmpty {
                        Text(year)
                    }
                    if node.totalTrackCount > 0 {
                        Text("\(node.totalTrackCount) " + userStore.t(node.totalTrackCount == 1 ? "canción" : "canciones", node.totalTrackCount == 1 ? "song" : "songs", node.totalTrackCount == 1 ? "música" : "músicas"))
                    }
                    if let credits = node.credits?.trimmingCharacters(in: .whitespacesAndNewlines), !credits.isEmpty {
                        Text(credits)
                            .padding(.top, 2)
                    }
                    Text(copyrightLine)
                        .padding(.top, 2)
                }
                .font(.system(size: 12.5))
                .foregroundStyle(.white.opacity(0.50))
                .vibrantSecondary(.plusLighter)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 8)
            }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 34)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(name: "detailScrollSpace")
            .background {
                if isSheet {
                    AlbumSheetDismissBridge()
                } else if useExpandedHero {
                    DisableTopBounceBridge()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if NowPlayingCalibrator.isEnabled && cal.isPanelOpen {
                CalibratorPanelOverlay(
                    cal: cal,
                    safeBottom: 24,
                    initialTarget: useExpandedHero ? .albumAnimated : .albumNormal
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let code = node.code, let shareURL = AppConfig.collectionDownloadURL(code: code) {
                    ShareLink(item: shareURL, message: Text("\(node.displayTitle) — Ariana Grande")) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(y: -1)
                    }
                    .accessibilityLabel(userStore.t("Compartir", "Share", "Compartilhar"))
                } else {
                    ShareLink(item: "\(node.displayTitle) — Ariana Grande") {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(y: -1)
                    }
                    .accessibilityLabel(userStore.t("Compartir", "Share", "Compartilhar"))
                }

                Menu {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        userStore.toggleFavoriteAlbum(node.id)
                    } label: {
                        Label(
                            userStore.isFavoriteAlbum(node.id)
                                ? userStore.t("Quitar de favoritos", "Remove from Favorites", "Remover dos favoritos")
                                : userStore.t("Agregar a favoritos", "Add to Favorites", "Adicionar aos favoritos"),
                            systemImage: userStore.isFavoriteAlbum(node.id) ? "star.fill" : "star"
                        )
                    }

                    if !allPlayableTracks.isEmpty {
                        Button {
                            player.playShuffled(list: allPlayableTracks, source: node.displayTitle)
                        } label: {
                            Label(userStore.t("Reproducir en aleatorio", "Shuffle Play", "Reproduzir aleatoriamente"), systemImage: "shuffle")
                        }
                    }

                    if let code = node.code, let dlURL = AppConfig.collectionDownloadURL(code: code) {
                        Button {
                            openURL(dlURL)
                        } label: {
                            Label(userStore.t("Descargar álbum", "Download Album", "Baixar álbum"), systemImage: "arrow.down.to.line")
                        }
                    }

                    if let code = node.code, let shareURL = AppConfig.collectionDownloadURL(code: code) {
                        ShareLink(item: shareURL, message: Text("\(node.displayTitle) — Ariana Grande")) {
                            Label(userStore.t("Compartir", "Share", "Compartilhar"), systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .tint(.white)
                .accessibilityLabel(userStore.t("Opciones del álbum", "Album Options", "Opções do álbum"))
            }
            if NowPlayingCalibrator.isEnabled {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            cal.activeTarget = useExpandedHero ? .albumAnimated : .albumNormal
                            cal.isCollapsed = false
                            cal.isPanelOpen.toggle()
                        }
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            userStore.recordRecentAlbum(node.id)
        }
        .task(id: artworkTaskID) {
            animatedHeroURL = nil
            guard userStore.animatedArtworkMode != .off else { return }
            let tracksSnapshot = allPlayableTracks
            let resolved = await AnimatedArtworkService.shared.resolveTallURL(
                artist: tracksSnapshot.first?.artist ?? "Ariana Grande",
                album: node.displayTitle,
                track: tracksSnapshot.first?.title,
                coverHint: heroCoverURL?.absoluteString
            )
            guard !Task.isCancelled else { return }
            if let resolved {
                await AnimatedArtworkService.shared.registerTracks(tracksSnapshot.map(\.id), url: resolved)
            }
            withAnimation(.easeInOut(duration: 0.35)) {
                animatedHeroURL = resolved
            }
        }
        .task(id: "\(node.id)|\(userStore.t("es", "en", "pt"))") {
            let meta = await AnimatedArtworkService.shared.fetchAlbumMetadata(
                artist: "Ariana Grande",
                album: node.displayTitle,
                languageCode: userStore.t("es", "en", "pt")
            )
            albumGenre = meta?.genre
            if let first = allPlayableTracks.first {
                albumQualityLabel = await AlbumMetadataLineView.detectAudioQualityLabel(for: first)
            }
        }
        .sheet(item: $trackForPlaylist) { track in
            PlaylistPickerSheet(track: track)
        }
        .sheet(isPresented: $showFullDescription) {
            NavigationStack {
                ScrollView {
                    Text(descriptionText)
                        .font(.body)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .navigationTitle(node.displayTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(userStore.t("Listo", "Done", "OK")) {
                            showFullDescription = false
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    private var copyrightLine: String {
        if let year = node.year, !year.isEmpty {
            return "℗ \(year) Babydoll Music"
        }
        return "℗ Babydoll Music"
    }

}

// Lets downward drags from anywhere inside an album sheet hand off cleanly to UISheetPresentationController.
struct AlbumSheetDismissBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> SheetAnchorView {
        SheetAnchorView()
    }

    func updateUIView(_ uiView: SheetAnchorView, context: Context) {
        uiView.configureSheetAndScrollView()
    }

    final class SheetAnchorView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            configureSheetAndScrollView()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            configureSheetAndScrollView()
        }

        func configureSheetAndScrollView() {
            guard window != nil else { return }

            // Configure enclosing sheet presentation controller so scrolling hands off to dismiss smoothly
            var responder: UIResponder? = self
            while let r = responder {
                if let vc = r as? UIViewController, let sheet = vc.sheetPresentationController {
                    sheet.prefersScrollingExpandsWhenScrolledToEdge = false
                    sheet.prefersGrabberVisible = true
                    break
                }
                responder = r.next
            }

            // Disable top rubber-band bounce on the album's ScrollView when presented as a sheet
            // so pulling down anywhere at the top immediately slides the sheet down with the finger.
            var parent: UIView? = self.superview
            while let v = parent {
                if let scrollView = findMainScrollView(in: v) {
                    if #available(iOS 17.4, *) {
                        scrollView.bouncesVertically = false
                    } else {
                        scrollView.bounces = false
                    }
                    scrollView.alwaysBounceVertical = false
                    break
                }
                parent = v.superview
            }
        }

        private func findMainScrollView(in root: UIView) -> UIScrollView? {
            if let sv = root as? UIScrollView, !(sv is UITextView) {
                return sv
            }
            for sub in root.subviews {
                if let found = findMainScrollView(in: sub) {
                    return found
                }
            }
            return nil
        }
    }
}

// Prevents top rubber-band overscroll / stretching on animated album pages while keeping normal bounce at the bottom.
struct DisableTopBounceBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> AnchorView {
        AnchorView()
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        uiView.attachIfNeeded()
    }

    final class AnchorView: UIView {
        private var offsetObservation: NSKeyValueObservation?
        private weak var observedScrollView: UIScrollView?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachIfNeeded()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            attachIfNeeded()
        }

        func attachIfNeeded() {
            guard window != nil else { return }
            var parent: UIView? = self.superview
            while let v = parent {
                if let sv = findMainScrollView(in: v) {
                    guard observedScrollView !== sv else { return }
                    observedScrollView = sv
                    sv.bounces = true
                    sv.alwaysBounceVertical = true
                    offsetObservation = sv.observe(\.contentOffset, options: [.new]) { scrollView, _ in
                        let minY = -scrollView.adjustedContentInset.top
                        if scrollView.contentOffset.y < minY {
                            scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: minY)
                        }
                    }
                    return
                }
                parent = v.superview
            }
        }

        private func findMainScrollView(in root: UIView) -> UIScrollView? {
            if let sv = root as? UIScrollView, !(sv is UITextView) {
                return sv
            }
            for sub in root.subviews {
                if let found = findMainScrollView(in: sub) {
                    return found
                }
            }
            return nil
        }

        deinit {
            offsetObservation?.invalidate()
        }
    }
}
