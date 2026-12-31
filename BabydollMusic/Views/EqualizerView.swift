import SwiftUI
import UIKit

struct EqualizerView: View {
    @ObservedObject private var eq = EqualizerManager.shared
    @EnvironmentObject private var userStore: UserStore
    @EnvironmentObject private var player: AudioPlayerManager

    @State private var showSaveAlert = false
    @State private var newPresetName = ""
    @State private var activeBand: Int? = nil

    private let minDB: Float = -12
    private let maxDB: Float = 12

    var body: some View {
        List {
            // 1. Toggle principal + Selector de tipo de ecualizador
            Section {
                Toggle(userStore.t("Ecualizador", "Equalizer", "Equalizador"), isOn: $eq.isEnabled)
                    .tint(.green)

                Picker(userStore.t("Modo", "Mode", "Modo"), selection: $eq.mode) {
                    Text(userStore.t("10 bandas", "10 Bands", "10 bandas")).tag(EQMode.graphic)
                    Text(userStore.t("Tono XY", "Tone XY", "Tom XY")).tag(EQMode.tone)
                }
                .pickerStyle(.segmented)
            } footer: {
                Text(userStore.t(
                    "Personaliza tu experiencia auditiva. Cuando está desactivado o plano, el audio pasa intacto directo por AVPlayer (calidad original).",
                    "Personalize your listening experience. When off or flat, audio bypasses all processing straight through AVPlayer (original quality).",
                    "Personalize sua experiência auditiva. Quando desligado, o áudio passa intacto pelo AVPlayer."
                ))
            }

            if eq.mode == .tone {
                toneXYSection
                balanceSection
            } else {
                graphicPresetsSection
                graphicConsoleSection
                savedPresetsSection
            }

            deviceAutoPresetSection
        }
        .navigationTitle(userStore.t("Ecualizador", "Equalizer", "Equalizador"))
        .navigationBarTitleDisplayMode(.inline)
        .alert(userStore.t("Guardar preset", "Save Preset", "Salvar preset"), isPresented: $showSaveAlert) {
            TextField(userStore.t("Nombre del preset", "Preset name", "Nome do preset"), text: $newPresetName)
            Button(userStore.t("Cancelar", "Cancel", "Cancelar"), role: .cancel) {}
            Button(userStore.t("Guardar", "Save", "Salvar")) {
                eq.saveCustomPreset(name: newPresetName)
            }
        } message: {
            Text(userStore.t(
                "Guarda esta curva de 10 bandas para volver a usarla cuando quieras.",
                "Save this 10-band curve to reuse it anytime.",
                "Salve esta curva de 10 bandas para usar novamente."
            ))
        }
    }

    // MARK: - Auto-preset por dispositivo de salida

    private var deviceAutoPresetSection: some View {
        Section {
            Toggle(
                userStore.t("Auto-preset por dispositivo", "Auto-Preset by Device", "Auto-preset por dispositivo"),
                isOn: $eq.autoRoutePresetEnabled
            )
            .tint(.green)

            HStack(spacing: 12) {
                Image(systemName: EqualizerManager.symbolName(for: eq.currentDevicePortType))
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(eq.currentDeviceName)
                        .font(.body)
                        .lineLimit(1)
                    Text(
                        userStore.t(
                            "Preset activo: \(eq.activeDisplayName)",
                            "Active preset: \(eq.activeDisplayName)",
                            "Preset ativo: \(eq.activeDisplayName)"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Button {
                eq.assignCurrentPresetToCurrentDevice()
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } label: {
                Label(
                    userStore.t(
                        "Asignar a \(eq.currentDeviceName)",
                        "Assign to \(eq.currentDeviceName)",
                        "Atribuir a \(eq.currentDeviceName)"
                    ),
                    systemImage: "link.badge.plus"
                )
            }

            ForEach(eq.devicePresetRules) { rule in
                HStack(spacing: 12) {
                    Image(systemName: EqualizerManager.symbolName(for: rule.portTypeRaw))
                        .foregroundStyle(rule.id == eq.currentDeviceKey ? Color.green : Color.secondary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.deviceName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(eq.ruleDisplayName(rule))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if rule.id == eq.currentDeviceKey {
                        Text(userStore.t("En uso", "Active", "Ativo"))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        eq.deleteDeviceRule(id: rule.id)
                    } label: {
                        Label(userStore.t("Eliminar", "Delete", "Excluir"), systemImage: "trash")
                    }
                }
            }
        } header: {
            Text(userStore.t("Dispositivo de audio", "Audio Device", "Dispositivo de áudio"))
        } footer: {
            Text(userStore.t(
                "Al conectar tus auriculares, bocina Bluetooth o usar el altavoz del iPhone, se aplicará automáticamente el preset que le asignaste.",
                "When connecting headphones, a Bluetooth speaker, or the iPhone speaker, the assigned preset is applied automatically.",
                "Ao conectar fones, caixa Bluetooth ou o alto-falante do iPhone, o preset atribuído será aplicado automaticamente."
            ))
        }
    }

    // MARK: - Modo 2: Tono XY (Estilo Ajustes de iOS)

    private var toneXYSection: some View {
        Section {
            VStack(spacing: 14) {
                ToneXYPad(
                    x: eq.toneX,
                    y: eq.toneY,
                    isEnabled: eq.isEnabled,
                    onChange: { newX, newY in
                        eq.setTone(x: newX, y: newY)
                    }
                )
                .frame(height: 238)
                .opacity(eq.isEnabled ? 1.0 : 0.42)

                // Readout estilo iOS: waveform X ^ Y
                HStack(spacing: 12) {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("\(Int(eq.toneX.rounded()))")
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .frame(minWidth: 34, alignment: .trailing)
                    }
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.secondary)
                        Text("\(Int(eq.toneY.rounded()))")
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .frame(minWidth: 34, alignment: .leading)
                    }
                }
                .foregroundStyle(eq.isEnabled ? .primary : .secondary)
                .padding(.bottom, 2)
                .onTapGesture(count: 2) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        eq.toneX = 0
                        eq.toneY = 0
                    }
                }
            }
            .padding(.vertical, 6)

            // Amplio / Enfocado
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                eq.toneMode = .wide
            } label: {
                HStack {
                    Text(userStore.t("Amplio", "Wide", "Amplo"))
                        .foregroundStyle(.primary)
                    Spacer()
                    if eq.toneMode == .wide {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                }
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                eq.toneMode = .focused
            } label: {
                HStack {
                    Text(userStore.t("Enfocado", "Focused", "Focado"))
                        .foregroundStyle(.primary)
                    Spacer()
                    if eq.toneMode == .focused {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                }
            }
        } header: {
            Text(userStore.t("Tono", "Tone", "Tom"))
        } footer: {
            Text(eq.toneMode == .wide
                 ? userStore.t(
                    "Ajusta el tono y el perfil acústico de forma suave y amplia en toda la canción.",
                    "Adjusts the tone and acoustic profile smoothly across the whole song.",
                    "Ajusta o tom e o perfil acústico de forma ampla."
                 )
                 : userStore.t(
                    "Encuentra una frecuencia específica para realzarla o atenuarla con mayor precisión.",
                    "Pinpoint a specific frequency to boost or soften with greater precision.",
                    "Ajuste uma frequência específica com mais precisão."
                 ))
        }
    }

    private var balanceSection: some View {
        Section {
            VStack(spacing: 8) {
                Text(String(format: "%.2f", eq.balance))
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(eq.isEnabled ? .primary : .secondary)

                HStack(spacing: 12) {
                    Text(userStore.t("I", "L", "E"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Slider(
                        value: Binding(
                            get: { eq.balance },
                            set: { newVal in
                                let snapped = abs(newVal) < 0.03 ? 0.0 : newVal
                                if snapped == 0.0 && abs(eq.balance) >= 0.03 {
                                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.45)
                                }
                                eq.balance = snapped
                                if !eq.isEnabled && snapped != 0 {
                                    eq.isEnabled = true
                                }
                            }
                        ),
                        in: -1.0...1.0
                    )
                    .tint(.blue)

                    Text(userStore.t("D", "R", "D"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text(userStore.t("Balance", "Balance", "Balanço"))
        }
    }

    // MARK: - Modo 1: Ecualizador gráfico de 10 bandas

    private var graphicPresetsSection: some View {
        Section {
            Picker(userStore.t("Preset", "Preset", "Preset"), selection: presetPickerBinding) {
                ForEach(EQPreset.selectableBuiltIns) { preset in
                    Text(preset.displayName).tag(preset)
                }
                if eq.selectedPreset == .custom {
                    Text(eq.activeDisplayName).tag(EQPreset.custom)
                }
            }
        }
    }

    private var graphicConsoleSection: some View {
        Group {
            Section {
                VStack(spacing: 16) {
                    // Official AirPods Equalizer-inspired live track preview row
                    if let track = player.currentTrack {
                        HStack(spacing: 12) {
                            CachedCoverImage(
                                url: track.coverURL ?? track.thumbURL,
                                fallbackURLs: [track.thumbURL].compactMap { $0 },
                                cornerRadius: 10
                            )
                            .frame(width: 46, height: 46)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 8)

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.togglePlayPause()
                            } label: {
                                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.blue)
                                    .frame(width: 42, height: 42)
                                    .background(Color.blue.opacity(0.16), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(player.isPlaying ? userStore.t("Pausar", "Pause", "Pausar") : userStore.t("Reproducir", "Play", "Reproduzir"))
                        }
                        .padding(.top, 2)
                    }

                    // Active readout header
                    HStack {
                        Text(eq.isEffectivelyActive ? eq.activeDisplayName : userStore.t("Desactivado", "Off", "Desligado"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(eq.isEffectivelyActive ? .secondary : .tertiary)

                        Spacer()

                        if let band = activeBand, eq.gains.indices.contains(band) {
                            Text("\(EqualizerManager.frequencyLabels[band]) Hz  \(String(format: "%+.1f dB", eq.gains[band]))")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.primary)
                                .transition(.opacity)
                        } else {
                            Text("±12 dB")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: activeBand)

                    eqConsole
                        .frame(height: 204)
                        .opacity(eq.isEffectivelyActive ? 1.0 : 0.38)
                        .animation(.easeInOut(duration: 0.2), value: eq.isEffectivelyActive)
                }
                .padding(.vertical, 6)

                Button {
                    newPresetName = ""
                    showSaveAlert = true
                } label: {
                    HStack {
                        Text(userStore.t("Guardar preset", "Save Preset", "Salvar preset"))
                            .foregroundStyle(.blue)
                        Spacer()
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.blue)
                    }
                }
            } header: {
                Text(userStore.t("Ajuste manual", "Manual Tuning", "Ajuste manual"))
            }

            // Standalone centered Reset action (exact official AirPods EQ pattern)
            Section {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        eq.resetToFlat()
                    }
                } label: {
                    Text(userStore.t("Restablecer", "Reset", "Redefinir"))
                        .font(.body)
                        .foregroundStyle(.blue)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
    }

    @ViewBuilder
    private var savedPresetsSection: some View {
        if !eq.savedPresets.isEmpty {
            Section {
                ForEach(eq.savedPresets) { custom in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
                            eq.applyCustomPreset(custom)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(custom.name)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(summary(for: custom.gains))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if eq.selectedPreset == .custom && eq.activeCustomPresetID == custom.id && eq.isEnabled {
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.bold))
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            eq.deleteCustomPreset(custom)
                        } label: {
                            Label(userStore.t("Eliminar", "Delete", "Excluir"), systemImage: "trash")
                        }
                    }
                }
            } header: {
                Text(userStore.t("Mis presets guardados", "Saved Presets", "Meus presets salvos"))
            }
        }
    }

    private var presetPickerBinding: Binding<EQPreset> {
        Binding(
            get: { eq.isEffectivelyActive ? eq.selectedPreset : .off },
            set: { newValue in
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    eq.selectedPreset = newValue
                }
            }
        )
    }

    private var eqConsole: some View {
        HStack(spacing: 6) {
            // Minimal dB axis
            GeometryReader { axisGeo in
                let trackTop: CGFloat = 12
                let labelSpace: CGFloat = 24
                let trackHeight = max(90, axisGeo.size.height - trackTop - labelSpace)
                ZStack(alignment: .trailing) {
                    Text("+12")
                        .position(x: 12, y: trackTop)
                    Text("0")
                        .foregroundStyle(.primary.opacity(0.65))
                        .position(x: 14, y: trackTop + trackHeight / 2)
                    Text("-12")
                        .position(x: 12, y: trackTop + trackHeight)
                }
                .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .frame(width: 24)

            // Unified coordinate space: curve passes dead-center through every thumb
            GeometryReader { geo in
                let trackTop: CGFloat = 12
                let labelSpace: CGFloat = 24
                let trackHeight = max(90, geo.size.height - trackTop - labelSpace)
                let midY = trackTop + trackHeight / 2
                let bandWidth = geo.size.width / 10
                let labelY = trackTop + trackHeight + 16

                ZStack(alignment: .topLeading) {
                    // Clean hairline grid at +12, 0, -12 dB
                    ForEach([-12.0, 0.0, 12.0], id: \.self) { db in
                        let y = yFor(gain: Float(db), top: trackTop, trackHeight: trackHeight)
                        Path { p in
                            p.move(to: CGPoint(x: 0, y: y))
                            p.addLine(to: CGPoint(x: geo.size.width, y: y))
                        }
                        .stroke(
                            db == 0 ? Color.primary.opacity(0.22) : Color.primary.opacity(0.08),
                            lineWidth: db == 0 ? 1 : 0.6
                        )
                    }

                    // Subtle Apple monochrome area fill toward 0 dB
                    areaPath(bandWidth: bandWidth, top: trackTop, trackHeight: trackHeight, midY: midY)
                        .fill(Color.primary.opacity(0.065))

                    // Hairline response curve through exact knob centers
                    curvePath(bandWidth: bandWidth, top: trackTop, trackHeight: trackHeight)
                        .stroke(
                            Color.primary.opacity(0.32),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                        )

                    // 10 crisp vertical sliders positioned strictly by exact centerX / knobY
                    ForEach(0..<10, id: \.self) { i in
                        let gain = eq.gains.indices.contains(i) ? eq.gains[i] : 0
                        let cx = bandWidth * (CGFloat(i) + 0.5)
                        let knobY = yFor(gain: gain, top: trackTop, trackHeight: trackHeight)
                        let isDragging = activeBand == i

                        // Subtle active column wash (mirrors official AirPods EQ focus band)
                        if isDragging {
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color.primary.opacity(0.0),
                                            Color.primary.opacity(0.08),
                                            Color.primary.opacity(0.0)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(width: bandWidth + 6, height: trackHeight + 16)
                                .position(x: cx, y: midY)
                                .transition(.opacity)
                        }

                        // Subtle dashed vertical guide
                        Path { p in
                            p.move(to: CGPoint(x: cx, y: trackTop))
                            p.addLine(to: CGPoint(x: cx, y: trackTop + trackHeight))
                        }
                        .stroke(Color.primary.opacity(isDragging ? 0.24 : 0.08), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))

                        // Thin translucent rail
                        Capsule()
                            .fill(Color.primary.opacity(0.12))
                            .frame(width: 3, height: trackHeight)
                            .position(x: cx, y: midY)

                        // Active fill segment from 0 dB to thumb
                        let fillH = abs(midY - knobY)
                        if fillH > 1 {
                            Capsule()
                                .fill(Color.primary.opacity(0.72))
                                .frame(width: 3, height: fillH)
                                .position(x: cx, y: (midY + knobY) / 2)
                        }

                        // Pure solid white Apple-style thumb (zero inner dot)
                        Circle()
                            .fill(Color.white)
                            .shadow(color: .black.opacity(isDragging ? 0.36 : 0.24), radius: isDragging ? 6 : 3.5, y: 1.5)
                            .frame(width: 16, height: 16)
                            .scaleEffect(isDragging ? 1.14 : 1.0)
                            .position(x: cx, y: knobY)
                            .animation(.spring(response: 0.18, dampingFraction: 0.72), value: isDragging)

                        // Frequency label
                        Text(EqualizerManager.frequencyLabels[i])
                            .font(.system(size: 9.5, weight: isDragging ? .semibold : .medium).monospacedDigit())
                            .foregroundStyle(isDragging ? .primary : .secondary)
                            .lineLimit(1)
                            .position(x: cx, y: labelY)

                        // Invisible touch column
                        Color.clear
                            .frame(width: bandWidth, height: trackTop + trackHeight + 12)
                            .contentShape(Rectangle())
                            .position(x: cx, y: (trackTop + trackHeight + 12) / 2)
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { value in
                                        if activeBand != i { activeBand = i }
                                        let ratio = 1 - ((value.location.y - trackTop) / trackHeight)
                                        var db = minDB + Float(max(0, min(1, ratio))) * (maxDB - minDB)
                                        if abs(db) < 0.45 {
                                            if abs(gain) >= 0.45 {
                                                UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.4)
                                            }
                                            db = 0
                                        }
                                        eq.setBand(i, gainDB: (db * 2).rounded() / 2)
                                    }
                                    .onEnded { _ in
                                        activeBand = nil
                                    }
                            )
                    }
                }
            }
        }
    }

    private func yFor(gain: Float, top: CGFloat, trackHeight: CGFloat) -> CGFloat {
        let norm = CGFloat((gain - minDB) / (maxDB - minDB))
        return top + (1 - norm) * trackHeight
    }

    private func curvePath(bandWidth: CGFloat, top: CGFloat, trackHeight: CGFloat) -> Path {
        var points: [CGPoint] = []
        for i in 0..<10 {
            let x = bandWidth * (CGFloat(i) + 0.5)
            let g = eq.gains.indices.contains(i) ? eq.gains[i] : 0
            points.append(CGPoint(x: x, y: yFor(gain: g, top: top, trackHeight: trackHeight)))
        }
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for i in 1..<points.count {
            let prev = points[i - 1]
            let curr = points[i]
            let midX = (prev.x + curr.x) / 2
            path.addCurve(to: curr, control1: CGPoint(x: midX, y: prev.y), control2: CGPoint(x: midX, y: curr.y))
        }
        return path
    }

    private func areaPath(bandWidth: CGFloat, top: CGFloat, trackHeight: CGFloat, midY: CGFloat) -> Path {
        var path = curvePath(bandWidth: bandWidth, top: top, trackHeight: trackHeight)
        let firstX = bandWidth * 0.5
        let lastX = bandWidth * 9.5
        path.addLine(to: CGPoint(x: lastX, y: midY))
        path.addLine(to: CGPoint(x: firstX, y: midY))
        path.closeSubpath()
        return path
    }

    private func summary(for gains: [Float]) -> String {
        guard gains.count == 10 else { return "" }
        let low = (gains[0] + gains[1]) / 2
        let mid = (gains[4] + gains[5]) / 2
        let high = (gains[8] + gains[9]) / 2
        return String(format: "Graves %+.0f · Medios %+.0f · Agudos %+.0f dB", low, mid, high)
    }
}

// MARK: - 2D Dot-Matrix Tone XY Pad (iOS Background Sounds Equalizer Style)

private struct ToneXYPad: View {
    let x: Double // -100 ... 100
    let y: Double // -100 ... 100
    let isEnabled: Bool
    let onChange: (Double, Double) -> Void

    @State private var isDragging = false
    private let gridCount = 11

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let pad: CGFloat = 14
            let inner = max(100, side - pad * 2)
            let step = inner / CGFloat(gridCount - 1)
            let originX = (geo.size.width - inner) / 2
            let originY = (geo.size.height - inner) / 2

            let normX = CGFloat((x + 100.0) / 200.0)
            let normY = CGFloat(1.0 - (y + 100.0) / 200.0)
            let knobX = originX + normX * inner
            let knobY = originY + normY * inner

            ZStack {
                // 11x11 Dot Matrix with subtle center axis emphasis
                Canvas { context, _ in
                    let center = gridCount / 2
                    for row in 0..<gridCount {
                        for col in 0..<gridCount {
                            let isAxis = (row == center || col == center)
                            let r: CGFloat = isAxis ? 2.0 : 1.45
                            let cx = originX + CGFloat(col) * step
                            let cy = originY + CGFloat(row) * step
                            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                            let opacity: Double = isAxis ? 0.50 : 0.28
                            context.fill(Path(ellipseIn: rect), with: .color(Color.primary.opacity(opacity)))
                        }
                    }
                }

                // Crisp white draggable puck
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(isDragging ? 0.42 : 0.28), radius: isDragging ? 8 : 5, y: 2)
                    .frame(width: 24, height: 24)
                    .scaleEffect(isDragging ? 1.15 : 1.0)
                    .position(x: knobX, y: knobY)
                    .animation(.spring(response: 0.18, dampingFraction: 0.72), value: isDragging)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isDragging = true
                        let rawX = ((value.location.x - originX) / inner) * 200.0 - 100.0
                        let rawY = (1.0 - (value.location.y - originY) / inner) * 200.0 - 100.0
                        var clampedX = max(-100.0, min(100.0, Double(rawX)))
                        var clampedY = max(-100.0, min(100.0, Double(rawY)))

                        // Gentle snap to zero on center crosshair
                        if abs(clampedX) < 3.5 {
                            if abs(x) >= 3.5 {
                                UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.35)
                            }
                            clampedX = 0
                        }
                        if abs(clampedY) < 3.5 {
                            if abs(y) >= 3.5 {
                                UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.35)
                            }
                            clampedY = 0
                        }
                        onChange(clampedX, clampedY)
                    }
                    .onEnded { _ in
                        isDragging = false
                    }
            )
        }
    }
}
