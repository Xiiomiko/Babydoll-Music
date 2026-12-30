import SwiftUI
import UIKit

// MARK: - Background Styles & 4 Separate Profiles (Album, Album Animated, Player, Player Animated)

enum BgStyleMode: String, CaseIterable, Identifiable, Codable {
    case lnPopupBlur = "LNPopup Blur"
    case indexMesh = "Index exacto"
    case ikodaMesh = "Mesh iKoda"
    case shaderWarp = "Shader WWDC26"
    case animatedMesh = "Mesh iOS 18"
    case rotatingLayers = "Capas rotando"
    case staticBlurred = "Difuminado fijo"
    case verticalMelt = "Degradado vertical"
    case cornerGradient = "Esquinas suaves"
    case softAura = "Aura suave"
    case solidTint = "Color sólido"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .lnPopupBlur: return "drop.fill"
        case .indexMesh: return "circle.hexagongrid.fill"
        case .ikodaMesh: return "circle.grid.3x3.fill"
        case .shaderWarp: return "water.waves"
        case .animatedMesh: return "wand.and.stars"
        case .rotatingLayers: return "arrow.triangle.2.circlepath"
        case .staticBlurred: return "photo.fill"
        case .verticalMelt: return "rectangle.fill.on.rectangle.angled.fill"
        case .cornerGradient: return "circle.grid.2x2.fill"
        case .softAura: return "sparkles"
        case .solidTint: return "square.fill"
        }
    }
}

enum BgLayerBlend: String, CaseIterable, Identifiable, Codable {
    case normal = "Normal"
    case screen = "Screen"
    case overlay = "Overlay"
    case softLight = "SoftLight"
    case plusLighter = "PlusLighter"

    var id: String { rawValue }
    var blendMode: BlendMode {
        switch self {
        case .normal: return .normal
        case .screen: return .screen
        case .overlay: return .overlay
        case .softLight: return .softLight
        case .plusLighter: return .plusLighter
        }
    }
}

struct BackgroundTuning: Equatable, Codable {
    var style: BgStyleMode
    var animateMotion: Bool
    var blur: Double
    var saturation: Double
    var contrast: Double
    var brightness: Double
    var washOpacity: Double
    var speed: Double
    var scale: Double
    var drift: Double
    var layer2Opacity: Double
    var layer3Opacity: Double
    var layerBlend: BgLayerBlend
    var baseTint: Double
    var scrimOpacity: Double
    var scrimTop: Double
    var scrimMid: Double
    var scrimBottom: Double

    // Clean LNPopupUI MusicScene background default (Image + dark 0.40 veil, compositingGroup + blur(90, opaque: true))
    static let albumNormalDefault = BackgroundTuning(
        style: .lnPopupBlur,
        animateMotion: false,
        blur: 90.0,
        saturation: 1.00,
        contrast: 1.00,
        brightness: 0.00,
        washOpacity: 1.00,
        speed: 0.00,
        scale: 1.00,
        drift: 0.00,
        layer2Opacity: 0.00,
        layer3Opacity: 0.00,
        layerBlend: .normal,
        baseTint: 0.40,
        scrimOpacity: 0.00,
        scrimTop: 0.00,
        scrimMid: 0.00,
        scrimBottom: 0.00
    )

    static let albumAnimatedDefault = albumNormalDefault
    static let playerNormalDefault = albumNormalDefault
    static let playerAnimatedDefault = albumNormalDefault
}

enum BgCalibTarget: String, CaseIterable, Identifiable {
    case albumNormal = "Álbum"
    case albumAnimated = "Álb. Anim."
    case playerNormal = "Reprod."
    case playerAnimated = "Rep. Anim."

    var id: String { rawValue }
    var fullTitle: String {
        switch self {
        case .albumNormal: return "Álbum normal"
        case .albumAnimated: return "Álbum animado"
        case .playerNormal: return "Reproductor normal"
        case .playerAnimated: return "Reproductor animado"
        }
    }
}

enum CalibSectionTab: String, CaseIterable, Identifiable {
    case mode = "Modo"
    case color = "Color"
    case layers = "Capas"
    case scrims = "Scrims"
    case bars = "Barras"

    var id: String { rawValue }
}

enum CalibFontWeight: String, CaseIterable, Identifiable {
    case ultraLight = "UltraLight"
    case thin = "Thin"
    case light = "Light"
    case regular = "Regular"
    case medium = "Medium"
    case semibold = "Semibold"
    case bold = "Bold"
    case heavy = "Heavy"
    case black = "Black"
    var id: String { rawValue }

    var fontWeight: Font.Weight {
        switch self {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        }
    }
}

enum CalibBlendOption: String, CaseIterable, Identifiable, Codable {
    case normal = "Normal"
    case plusLighter = "PlusLighter"
    case screen = "Screen"
    case overlay = "Overlay"
    case softLight = "SoftLight"
    var id: String { rawValue }

    var blendMode: BlendMode {
        switch self {
        case .normal: return .normal
        case .plusLighter: return .plusLighter
        case .screen: return .screen
        case .overlay: return .overlay
        case .softLight: return .softLight
        }
    }
}

@MainActor
final class NowPlayingCalibrator: ObservableObject {
    static let shared = NowPlayingCalibrator()
    static let isEnabled: Bool = false

    private let kAlbumNormal = "bm_bg_v8_album_normal"
    private let kAlbumAnim = "bm_bg_v8_album_animated"
    private let kPlayerNormal = "bm_bg_v8_player_normal"
    private let kPlayerAnim = "bm_bg_v8_player_animated"

    @Published var albumNormal: BackgroundTuning {
        didSet { save(albumNormal, key: kAlbumNormal) }
    }
    @Published var albumAnimated: BackgroundTuning {
        didSet { save(albumAnimated, key: kAlbumAnim) }
    }
    @Published var playerNormal: BackgroundTuning {
        didSet { save(playerNormal, key: kPlayerNormal) }
    }
    @Published var playerAnimated: BackgroundTuning {
        didSet { save(playerAnimated, key: kPlayerAnim) }
    }

    @Published var activeTarget: BgCalibTarget = .playerNormal
    @Published var activeSection: CalibSectionTab = .color
    @Published var isPanelOpen: Bool = false
    @Published var isCollapsed: Bool = false

    // Shared floating widget geometry (non-@Published so drag/resize never invalidates parent views)
    var panelWidth: CGFloat = 344
    var panelHeight: CGFloat = 370
    var panelOffset: CGSize = CGSize(width: 0, height: 130)
    private var saveTasks: [String: Task<Void, Never>] = [:]

    // Legacy read-only background accessors
    var bgBlur: Double { playerNormal.blur }
    var bgSaturation: Double { playerNormal.saturation }
    var bgContrast: Double { playerNormal.contrast }
    var bgBrightness: Double { playerNormal.brightness }
    var bgWashOpacity: Double { playerNormal.washOpacity }
    var bgScrimTop: Double { playerNormal.scrimTop }
    var bgScrimMid: Double { playerNormal.scrimMid }
    var bgScrimBottom: Double { playerNormal.scrimBottom }

    // Live-editable player bars, blend modes, text & icon opacities (restored from v82 pre-animated-artwork)
    @Published var barsBlend: CalibBlendOption = .plusLighter
    @Published var textBlend: CalibBlendOption = .plusLighter
    @Published var iconsBlend: CalibBlendOption = .plusLighter

    @Published var grabberOpacity: Double = 0.20
    let grabberWidth: Double = 68.0
    let grabberHeight: Double = 4.5
    let grabberOffsetY: Double = -16.0

    let artworkScale: Double = 0.94
    let artworkPausedScale: Double = 0.77
    let artworkOffsetY: Double = -5.0
    let artworkShadowOpacity: Double = 0.44
    let artworkShadowRadius: Double = 23.0
    let artworkShadowY: Double = 14.0

    @Published var titleOpacity: Double = 1.00
    @Published var artistOpacity: Double = 0.47
    let titleFontSize: Double = 18.5
    let artistFontSize: Double = 18.5
    let titleFontWeight: CalibFontWeight = .semibold
    let artistFontWeight: CalibFontWeight = .medium
    @Published var timeOpacity: Double = 0.38
    let metaExtraDrop: Double = 13.0

    @Published var barTrackRestOpacity: Double = 0.16
    @Published var barTrackActiveOpacity: Double = 0.11
    @Published var barFillRestOpacity: Double = 0.43
    @Published var barFillActiveOpacity: Double = 0.73
    @Published var barRestHeight: Double = 7.8
    @Published var barActiveHeight: Double = 15.6
    let progressBarOffsetY: Double = 6.0
    let volumeBarOffsetY: Double = -2.0

    @Published var speakerRestOpacity: Double = 0.48
    @Published var starOpacity: Double = 0.75
    @Published var moreBtnOpacity: Double = 0.75
    @Published var transportOpacity: Double = 0.91
    @Published var downloadOpacity: Double = 0.65
    @Published var airplayOpacity: Double = 0.65
    @Published var queueBtnOpacity: Double = 0.65
    let bottomIconsOffsetY: Double = -11.0
    let bottomIconsWidth: Double = 322.0

    let queueRowActiveBg: Double = 0.00
    let queuePillInactiveOpacity: Double = 0.14
    let queuePillActiveOpacity: Double = 1.00
    let queueSubtitleOpacity: Double = 0.45
    let queueEdgeBlur: Double = 7.0
    let queueEdgeFade: Double = 1.00
    let queueEdgeFeatherHeight: Double = 32.0

    private init() {
        self.albumNormal = Self.load(key: kAlbumNormal) ?? .albumNormalDefault
        self.albumAnimated = Self.load(key: kAlbumAnim) ?? .albumAnimatedDefault
        self.playerNormal = Self.load(key: kPlayerNormal) ?? .playerNormalDefault
        self.playerAnimated = Self.load(key: kPlayerAnim) ?? .playerAnimatedDefault
    }

    private func save(_ value: BackgroundTuning, key: String) {
        saveTasks[key]?.cancel()
        saveTasks[key] = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            if let data = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private static func load(key: String) -> BackgroundTuning? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(BackgroundTuning.self, from: data)
    }

    func resetActive() {
        if activeSection == .bars {
            barsBlend = .plusLighter
            textBlend = .plusLighter
            iconsBlend = .plusLighter
            barTrackRestOpacity = 0.16
            barTrackActiveOpacity = 0.11
            barFillRestOpacity = 0.43
            barFillActiveOpacity = 0.73
            barRestHeight = 7.8
            barActiveHeight = 15.6
            titleOpacity = 1.00
            artistOpacity = 0.47
            timeOpacity = 0.38
            speakerRestOpacity = 0.48
            starOpacity = 0.75
            moreBtnOpacity = 0.75
            transportOpacity = 0.91
            downloadOpacity = 0.65
            airplayOpacity = 0.65
            queueBtnOpacity = 0.65
            grabberOpacity = 0.20
            return
        }
        switch activeTarget {
        case .albumNormal: albumNormal = .albumNormalDefault
        case .albumAnimated: albumAnimated = .albumAnimatedDefault
        case .playerNormal: playerNormal = .playerNormalDefault
        case .playerAnimated: playerAnimated = .playerAnimatedDefault
        }
    }

    func exportText() -> String {
        func block(_ title: String, _ t: BackgroundTuning) -> String {
            [
                "[\(title)]",
                "style=\(t.style.rawValue)",
                "animateMotion=\(t.animateMotion)",
                "blur=\(String(format: "%.1f", t.blur))",
                "saturation=\(String(format: "%.2f", t.saturation))",
                "contrast=\(String(format: "%.2f", t.contrast))",
                "brightness=\(String(format: "%.2f", t.brightness))",
                "washOpacity=\(String(format: "%.2f", t.washOpacity))",
                "speed=\(String(format: "%.2f", t.speed))",
                "scale=\(String(format: "%.2f", t.scale))",
                "drift=\(String(format: "%.2f", t.drift))",
                "layer2Opacity=\(String(format: "%.2f", t.layer2Opacity))",
                "layer3Opacity=\(String(format: "%.2f", t.layer3Opacity))",
                "layerBlend=\(t.layerBlend.rawValue)",
                "baseTint=\(String(format: "%.2f", t.baseTint))",
                "scrimOpacity=\(String(format: "%.2f", t.scrimOpacity))",
                "scrimTop=\(String(format: "%.2f", t.scrimTop))",
                "scrimMid=\(String(format: "%.2f", t.scrimMid))",
                "scrimBottom=\(String(format: "%.2f", t.scrimBottom))"
            ].joined(separator: "\n")
        }
        let barsBlock = [
            "[BARRAS E ICONOS]",
            "barsBlend=\(barsBlend.rawValue)",
            "textBlend=\(textBlend.rawValue)",
            "iconsBlend=\(iconsBlend.rawValue)",
            "barTrackRestOpacity=\(String(format: "%.2f", barTrackRestOpacity))",
            "barTrackActiveOpacity=\(String(format: "%.2f", barTrackActiveOpacity))",
            "barFillRestOpacity=\(String(format: "%.2f", barFillRestOpacity))",
            "barFillActiveOpacity=\(String(format: "%.2f", barFillActiveOpacity))",
            "barRestHeight=\(String(format: "%.1f", barRestHeight))",
            "barActiveHeight=\(String(format: "%.1f", barActiveHeight))",
            "titleOpacity=\(String(format: "%.2f", titleOpacity))",
            "artistOpacity=\(String(format: "%.2f", artistOpacity))",
            "timeOpacity=\(String(format: "%.2f", timeOpacity))",
            "transportOpacity=\(String(format: "%.2f", transportOpacity))",
            "speakerRestOpacity=\(String(format: "%.2f", speakerRestOpacity))",
            "starOpacity=\(String(format: "%.2f", starOpacity))",
            "moreBtnOpacity=\(String(format: "%.2f", moreBtnOpacity))",
            "downloadOpacity=\(String(format: "%.2f", downloadOpacity))",
            "airplayOpacity=\(String(format: "%.2f", airplayOpacity))",
            "queueBtnOpacity=\(String(format: "%.2f", queueBtnOpacity))",
            "grabberOpacity=\(String(format: "%.2f", grabberOpacity))"
        ].joined(separator: "\n")

        return [
            block("ALBUM NORMAL", albumNormal),
            block("ALBUM ANIMADO", albumAnimated),
            block("REPRODUCTOR NORMAL", playerNormal),
            block("REPRODUCTOR ANIMADO", playerAnimated),
            barsBlock
        ].joined(separator: "\n\n")
    }
}

// MARK: - iOS Widget-Style Curved Corner Resize Handle

private struct WidgetCornerGripShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let r = min(rect.width, rect.height)
        path.addArc(
            center: CGPoint(x: rect.minX, y: rect.minY),
            radius: r,
            startAngle: .degrees(12),
            endAngle: .degrees(78),
            clockwise: false
        )
        return path
    }
}

// MARK: - Floating Liquid Glass Draggable & Resizable Panel

struct CalibratorPanelOverlay: View {
    @ObservedObject var cal: NowPlayingCalibrator
    var safeBottom: CGFloat = 24
    var initialTarget: BgCalibTarget? = nil

    @State private var copied = false
    // Local @State geometry keeps dragging/resizing at 120fps with zero parent view invalidation
    @State private var liveWidth: CGFloat = 344
    @State private var liveHeight: CGFloat = 370
    @State private var liveOffset: CGSize = CGSize(width: 0, height: 130)
    @State private var dragStartOffset: CGSize? = nil
    @State private var resizeStartRect: (w: CGFloat, h: CGFloat, off: CGSize)? = nil
    @State private var isResizing = false
    @State private var isDragging = false

    private var activeBinding: Binding<BackgroundTuning> {
        switch cal.activeTarget {
        case .albumNormal: return $cal.albumNormal
        case .albumAnimated: return $cal.albumAnimated
        case .playerNormal: return $cal.playerNormal
        case .playerAnimated: return $cal.playerAnimated
        }
    }

    var body: some View {
        GeometryReader { geo in
            let maxW = max(240, geo.size.width - 18)
            let maxH = max(200, geo.size.height * 0.76)
            let clampedW = min(max(liveWidth, 236), maxW)
            let clampedH = min(max(liveHeight, 185), maxH)

            ZStack {
                if cal.isCollapsed {
                    collapsedPill
                        .position(
                            x: clampX(geo.size.width / 2 + liveOffset.width, panelW: 168, containerW: geo.size.width),
                            y: clampY(geo.size.height / 2 + liveOffset.height, panelH: 46, containerH: geo.size.height)
                        )
                } else {
                    expandedPanel(width: clampedW, height: clampedH, maxW: maxW, maxH: maxH)
                        .position(
                            x: clampX(geo.size.width / 2 + liveOffset.width, panelW: clampedW, containerW: geo.size.width),
                            y: clampY(geo.size.height / 2 + liveOffset.height, panelH: clampedH, containerH: geo.size.height)
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { tx in
                if isDragging || isResizing {
                    tx.animation = nil
                }
            }
        }
        .onAppear {
            liveWidth = cal.panelWidth
            liveHeight = cal.panelHeight
            liveOffset = cal.panelOffset
            if let initialTarget {
                cal.activeTarget = initialTarget
            }
        }
    }
    private func clampX(_ x: CGFloat, panelW: CGFloat, containerW: CGFloat) -> CGFloat {
        let half = panelW / 2 + 8
        return min(max(x, half), max(half, containerW - half))
    }

    private func clampY(_ y: CGFloat, panelH: CGFloat, containerH: CGFloat) -> CGFloat {
        let topHalf = panelH / 2 + 48
        let botHalf = panelH / 2 + max(safeBottom, 16)
        return min(max(y, topHalf), max(topHalf, containerH - botHalf))
    }

    private var collapsedPill: some View {
        HStack(spacing: 8) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 13, weight: .semibold))
            Text(cal.activeTarget.rawValue)
                .font(.system(size: 13, weight: .semibold))
            Image(systemName: "chevron.up")
                .font(.system(size: 11, weight: .bold))
                .opacity(0.75)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background { liquidGlassBackground(cornerRadius: 24) }
        .shadow(color: .black.opacity(0.32), radius: 14, x: 0, y: 6)
        .onTapGesture {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                cal.isCollapsed = false
            }
        }
        .gesture(dragGesture)
    }

    private func expandedPanel(width: CGFloat, height: CGFloat, maxW: CGFloat, maxH: CGFloat) -> some View {
        VStack(spacing: 8) {
            // Draggable Liquid Glass Header
            VStack(spacing: 6) {
                Capsule()
                    .fill(Color.white.opacity(isDragging ? 0.58 : 0.32))
                    .frame(width: 40, height: 4)

                HStack(spacing: 6) {
                    Text(cal.activeSection == .bars ? "Barras e iconos" : cal.activeTarget.fullTitle)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    pillAction("Reset") {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.2)) {
                            cal.resetActive()
                        }
                    }

                    pillAction(copied ? "OK" : "Copiar", filled: true) {
                        UIPasteboard.general.string = cal.exportText()
                        copied = true
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                            copied = false
                        }
                    }

                    iconAction("minus") {
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                            cal.isCollapsed = true
                        }
                    }

                    iconAction("xmark") {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            cal.isPanelOpen = false
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 9)
            .contentShape(Rectangle())
            .gesture(dragGesture)

            // 4 Separate Profile Tabs
            if cal.activeSection != .bars {
                Picker("", selection: $cal.activeTarget) {
                    ForEach(BgCalibTarget.allCases) { target in
                        Text(target.rawValue).tag(target)
                    }
                }
                .pickerStyle(.segmented)
                .colorScheme(.dark)
                .padding(.horizontal, 12)
            }

            // Inner Section Tabs so sliders are IMMEDIATELY visible without scrolling
            HStack(spacing: 5) {
                ForEach(CalibSectionTab.allCases) { tab in
                    let sel = cal.activeSection == tab
                    Button {
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        cal.activeSection = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(sel ? Color.black : Color.white.opacity(0.86))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                            .background(
                                sel ? Color.white : Color.white.opacity(0.11),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)

            // Active Section Controls
            ScrollView(showsIndicators: true) {
                VStack(alignment: .leading, spacing: 9) {
                    switch cal.activeSection {
                    case .mode:
                        modeSection
                    case .color:
                        colorSection
                    case .layers:
                        layersSection
                    case .scrims:
                        scrimsSection
                    case .bars:
                        barsSection
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 2)
                .padding(.bottom, 26)
            }
        }
        .frame(width: width, height: height)
        .background { liquidGlassBackground(cornerRadius: 28) }
        .overlay(alignment: .bottomTrailing) {
            WidgetCornerGripShape()
                .stroke(
                    Color.white.opacity(isResizing ? 0.95 : 0.50),
                    style: StrokeStyle(lineWidth: isResizing ? 4.5 : 3.6, lineCap: .round)
                )
                .frame(width: 28, height: 28)
                .padding(4)
                .contentShape(Rectangle().inset(by: -14))
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if resizeStartRect == nil {
                                resizeStartRect = (w: liveWidth, h: liveHeight, off: liveOffset)
                                isResizing = true
                                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                            }
                            guard let start = resizeStartRect else { return }
                            let nextW = min(max(start.w + value.translation.width, 236), maxW)
                            let nextH = min(max(start.h + value.translation.height, 185), maxH)
                            let dw = nextW - start.w
                            let dh = nextH - start.h
                            // Keep top-left corner anchored while resizing bottom-right handle
                            liveWidth = nextW
                            liveHeight = nextH
                            liveOffset = CGSize(width: start.off.width + dw * 0.5, height: start.off.height + dh * 0.5)
                        }
                        .onEnded { _ in
                            cal.panelWidth = liveWidth
                            cal.panelHeight = liveHeight
                            cal.panelOffset = liveOffset
                            resizeStartRect = nil
                            isResizing = false
                        }
                )
        }
        .shadow(color: .black.opacity(0.36), radius: 20, x: 0, y: 10)
    }

    @ViewBuilder
    private var modeSection: some View {
        Text("Motor de fondo")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.65))

        LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 6)], spacing: 6) {
            ForEach(BgStyleMode.allCases) { mode in
                let selected = activeBinding.wrappedValue.style == mode
                Button {
                    UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                    withAnimation(.easeInOut(duration: 0.22)) {
                        activeBinding.wrappedValue.style = mode
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: mode.icon)
                            .font(.system(size: 10, weight: .semibold))
                        Text(mode.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? Color.black : Color.white.opacity(0.9))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 6)
                    .background(
                        selected ? Color.white : Color.white.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
            }
        }

        Toggle(isOn: activeBinding.animateMotion) {
            Text("Movimiento del fondo")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
        }
        .tint(.green)
        .padding(.top, 2)

        Text("Mezcla de capas")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.65))

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(BgLayerBlend.allCases) { blend in
                    let isSel = activeBinding.wrappedValue.layerBlend == blend
                    Button {
                        activeBinding.wrappedValue.layerBlend = blend
                    } label: {
                        Text(blend.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isSel ? .black : .white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(isSel ? Color.white : Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var colorSection: some View {
        calibSlider("Blur", value: activeBinding.blur, range: 0...140, format: "%.0f")
        calibSlider("Saturación", value: activeBinding.saturation, range: 0.0...3.0, format: "%.2f")
        calibSlider("Contraste", value: activeBinding.contrast, range: 0.30...1.80, format: "%.2f")
        calibSlider("Brillo", value: activeBinding.brightness, range: -0.50...0.50, format: "%.2f")
        calibSlider("Opacidad fondo", value: activeBinding.washOpacity, range: 0.0...1.0, format: "%.2f")
        calibSlider("Tinte base", value: activeBinding.baseTint, range: 0.0...1.0, format: "%.2f")
    }

    @ViewBuilder
    private var layersSection: some View {
        calibSlider("Velocidad", value: activeBinding.speed, range: 0.0...3.5, format: "%.2f")
        calibSlider("Escala / Zoom", value: activeBinding.scale, range: 0.85...2.00, format: "%.2f")
        calibSlider("Desplazamiento (Drift)", value: activeBinding.drift, range: 0.0...2.0, format: "%.2f")
        calibSlider("Opacidad capa 2", value: activeBinding.layer2Opacity, range: 0.0...1.0, format: "%.2f")
        calibSlider("Opacidad capa 3", value: activeBinding.layer3Opacity, range: 0.0...1.0, format: "%.2f")
    }

    @ViewBuilder
    private var scrimsSection: some View {
        calibSlider("Opacidad general scrim", value: activeBinding.scrimOpacity, range: 0.0...1.0, format: "%.2f")
        calibSlider("Scrim superior", value: activeBinding.scrimTop, range: 0.0...0.95, format: "%.2f")
        calibSlider("Scrim medio", value: activeBinding.scrimMid, range: 0.0...0.95, format: "%.2f")
        calibSlider("Scrim inferior", value: activeBinding.scrimBottom, range: 0.0...0.95, format: "%.2f")
    }

    @ViewBuilder
    private var barsSection: some View {
        Text("Mezcla de barras")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.65))
        blendRow(selection: $cal.barsBlend)

        Text("Mezcla de textos / iconos")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.65))
        blendRow(selection: $cal.iconsBlend)

        calibSlider("Pista reposo (track)", value: $cal.barTrackRestOpacity, range: 0.0...1.0, format: "%.2f")
        calibSlider("Pista activa (track)", value: $cal.barTrackActiveOpacity, range: 0.0...1.0, format: "%.2f")
        calibSlider("Relleno reposo (fill)", value: $cal.barFillRestOpacity, range: 0.0...1.0, format: "%.2f")
        calibSlider("Relleno activo (fill)", value: $cal.barFillActiveOpacity, range: 0.0...1.0, format: "%.2f")
        calibSlider("Altura barra reposo", value: $cal.barRestHeight, range: 4.0...16.0, format: "%.1f")
        calibSlider("Altura barra activa", value: $cal.barActiveHeight, range: 8.0...24.0, format: "%.1f")
        calibSlider("Opacidad controles play", value: $cal.transportOpacity, range: 0.2...1.0, format: "%.2f")
        calibSlider("Opacidad título", value: $cal.titleOpacity, range: 0.2...1.0, format: "%.2f")
        calibSlider("Opacidad artista", value: $cal.artistOpacity, range: 0.2...1.0, format: "%.2f")
        calibSlider("Opacidad tiempos", value: $cal.timeOpacity, range: 0.2...1.0, format: "%.2f")
        calibSlider("Opacidad altavoces", value: $cal.speakerRestOpacity, range: 0.2...1.0, format: "%.2f")
        calibSlider("Opacidad estrella", value: $cal.starOpacity, range: 0.2...1.0, format: "%.2f")
        calibSlider("Opacidad botón (...)", value: $cal.moreBtnOpacity, range: 0.2...1.0, format: "%.2f")
        calibSlider("Opacidad botones abajo", value: $cal.queueBtnOpacity, range: 0.2...1.0, format: "%.2f")
        calibSlider("Opacidad grabber", value: $cal.grabberOpacity, range: 0.05...1.0, format: "%.2f")
    }

    private func blendRow(selection: Binding<CalibBlendOption>) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(CalibBlendOption.allCases) { opt in
                    let isSel = selection.wrappedValue == opt
                    Button {
                        selection.wrappedValue = opt
                    } label: {
                        Text(opt.rawValue)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isSel ? .black : .white.opacity(0.88))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(isSel ? Color.white : Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if dragStartOffset == nil {
                    dragStartOffset = liveOffset
                    isDragging = true
                }
                guard let start = dragStartOffset else { return }
                liveOffset = CGSize(
                    width: start.width + value.translation.width,
                    height: start.height + value.translation.height
                )
            }
            .onEnded { _ in
                cal.panelOffset = liveOffset
                dragStartOffset = nil
                isDragging = false
            }
    }

    private func liquidGlassBackground(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.18),
                        Color.white.opacity(0.05),
                        Color.black.opacity(0.24)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.45),
                        Color.white.opacity(0.12),
                        Color.white.opacity(0.22)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.9
            )
        }
        .clipShape(shape)
    }

    private func pillAction(_ title: String, filled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(filled ? Color.black : Color.white.opacity(0.9))
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(filled ? Color.white : Color.white.opacity(0.15), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func iconAction(_ systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(0.16), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private func calibSlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        VStack(spacing: 1) {
            HStack {
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
            Slider(value: value, in: range)
                .tint(.green)
        }
    }
}
