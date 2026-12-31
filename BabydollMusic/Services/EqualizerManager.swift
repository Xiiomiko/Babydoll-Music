import Foundation
import AVFoundation
import MediaToolbox
import UIKit
import Combine
import os

// MARK: - EQ Modes & Presets

enum EQMode: String, CaseIterable, Identifiable {
    case graphic = "graphic"
    case tone = "tone"

    var id: String { rawValue }
}

enum ToneFocusMode: String, CaseIterable, Identifiable {
    case wide = "wide"
    case focused = "focused"

    var id: String { rawValue }
}

enum EQPreset: String, CaseIterable, Identifiable {
    case off = "off"
    case flat = "flat"
    case acoustic = "acoustic"
    case bassBooster = "bass_booster"
    case bassReducer = "bass_reducer"
    case electronic = "electronic"
    case hipHop = "hip_hop"
    case latin = "latin"
    case loudness = "loudness"
    case pop = "pop"
    case rnb = "rnb"
    case rock = "rock"
    case vocalBooster = "vocal_booster"
    case lateNight = "late_night"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .off: return "Desactivado"
        case .flat: return "Plano"
        case .acoustic: return "Acústico"
        case .bassBooster: return "Más graves"
        case .bassReducer: return "Menos graves"
        case .electronic: return "Electrónica"
        case .hipHop: return "Hip-Hop"
        case .latin: return "Latino"
        case .loudness: return "Volumen alto"
        case .pop: return "Pop"
        case .rnb: return "R&B"
        case .rock: return "Rock"
        case .vocalBooster: return "Refuerzo vocal"
        case .lateNight: return "Nocturno"
        case .custom: return "Personalizado"
        }
    }

    /// 10-band ISO gains (dB): 32, 64, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz
    var gains: [Float] {
        switch self {
        case .off, .flat, .custom:
            return [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .acoustic:
            return [4.5, 4.0, 3.0, 1.0, 2.0, 1.5, 3.0, 3.5, 3.0, 2.0]
        case .bassBooster:
            return [6.0, 5.5, 4.5, 3.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0]
        case .bassReducer:
            return [-6.0, -5.0, -4.0, -2.5, -1.0, 0.0, 0.0, 0.0, 0.0, 0.0]
        case .electronic:
            return [4.5, 4.0, 1.5, 0.0, -2.0, 2.0, 1.0, 2.0, 4.0, 4.5]
        case .hipHop:
            return [5.0, 4.5, 1.5, 3.0, -1.0, -1.0, 1.5, -0.5, 2.0, 3.0]
        case .latin:
            return [4.0, 2.5, 0.0, 0.0, -1.5, -1.5, -1.5, 0.0, 3.0, 4.5]
        case .loudness:
            return [5.5, 4.0, 0.0, 0.0, -2.0, 0.0, -1.0, -4.5, 4.5, 1.0]
        case .pop:
            return [-1.5, -1.0, 0.5, 2.0, 4.0, 4.0, 2.0, 0.0, -1.0, -1.5]
        case .rnb:
            return [3.0, 6.0, 4.5, 1.5, -2.0, -1.5, 2.5, 3.0, 2.5, 3.5]
        case .rock:
            return [4.5, 3.5, 2.5, 0.5, -1.0, -1.5, 0.5, 2.5, 3.5, 4.5]
        case .vocalBooster:
            return [-1.5, -3.0, -3.0, 1.5, 3.5, 4.0, 3.0, 1.5, 0.0, -1.5]
        case .lateNight:
            return [-3.0, -2.0, 0.0, 2.0, 3.0, 3.0, 2.0, 1.0, -1.0, -2.5]
        }
    }

    static var selectableBuiltIns: [EQPreset] {
        allCases.filter { $0 != .custom }
    }
}

struct CustomEQPreset: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var gains: [Float]
}

struct AudioDevicePresetRule: Codable, Identifiable, Equatable {
    var id: String
    var deviceName: String
    var portTypeRaw: String
    var builtInPresetRaw: String?
    var customPresetID: UUID?
}

// MARK: - RBJ Biquad DSP Filter (64-bit Double Precision, Lock-Free Audio Thread)

private struct BiquadCoeffs {
    var b0: Double = 1
    var b1: Double = 0
    var b2: Double = 0
    var a1: Double = 0
    var a2: Double = 0
    var isBypass: Bool = true

    static let identity = BiquadCoeffs()

    static func peaking(freq: Double, sampleRate: Double, q: Double, gainDB: Double) -> BiquadCoeffs {
        guard abs(gainDB) > 0.01, sampleRate > 1000 else { return .identity }
        let A = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * .pi * min(max(freq, 20.0), sampleRate * 0.45) / sampleRate
        let cosW0 = cos(w0)
        let alpha = sin(w0) / (2.0 * q)

        let b0 = 1.0 + alpha * A
        let b1 = -2.0 * cosW0
        let b2 = 1.0 - alpha * A
        let a0 = 1.0 + alpha / A
        let a1 = -2.0 * cosW0
        let a2 = 1.0 - alpha / A
        let invA0 = 1.0 / a0

        return BiquadCoeffs(
            b0: b0 * invA0,
            b1: b1 * invA0,
            b2: b2 * invA0,
            a1: a1 * invA0,
            a2: a2 * invA0,
            isBypass: false
        )
    }

    static func lowShelf(freq: Double, sampleRate: Double, gainDB: Double) -> BiquadCoeffs {
        guard abs(gainDB) > 0.01, sampleRate > 1000 else { return .identity }
        let A = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * .pi * min(max(freq, 20.0), sampleRate * 0.45) / sampleRate
        let cosW0 = cos(w0)
        let sqrtA = sqrt(A)
        let alpha = sin(w0) / 2.0 * sqrt(2.0)

        let b0 = A * ((A + 1.0) - (A - 1.0) * cosW0 + 2.0 * sqrtA * alpha)
        let b1 = 2.0 * A * ((A - 1.0) - (A + 1.0) * cosW0)
        let b2 = A * ((A + 1.0) - (A - 1.0) * cosW0 - 2.0 * sqrtA * alpha)
        let a0 = (A + 1.0) + (A - 1.0) * cosW0 + 2.0 * sqrtA * alpha
        let a1 = -2.0 * ((A - 1.0) + (A + 1.0) * cosW0)
        let a2 = (A + 1.0) + (A - 1.0) * cosW0 - 2.0 * sqrtA * alpha
        let invA0 = 1.0 / a0

        return BiquadCoeffs(
            b0: b0 * invA0,
            b1: b1 * invA0,
            b2: b2 * invA0,
            a1: a1 * invA0,
            a2: a2 * invA0,
            isBypass: false
        )
    }

    static func highShelf(freq: Double, sampleRate: Double, gainDB: Double) -> BiquadCoeffs {
        guard abs(gainDB) > 0.01, sampleRate > 1000 else { return .identity }
        let A = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * .pi * min(max(freq, 20.0), sampleRate * 0.45) / sampleRate
        let cosW0 = cos(w0)
        let sqrtA = sqrt(A)
        let alpha = sin(w0) / 2.0 * sqrt(2.0)

        let b0 = A * ((A + 1.0) + (A - 1.0) * cosW0 + 2.0 * sqrtA * alpha)
        let b1 = -2.0 * A * ((A - 1.0) + (A + 1.0) * cosW0)
        let b2 = A * ((A + 1.0) + (A - 1.0) * cosW0 - 2.0 * sqrtA * alpha)
        let a0 = (A + 1.0) - (A - 1.0) * cosW0 + 2.0 * sqrtA * alpha
        let a1 = 2.0 * ((A - 1.0) - (A + 1.0) * cosW0)
        let a2 = (A + 1.0) - (A - 1.0) * cosW0 - 2.0 * sqrtA * alpha
        let invA0 = 1.0 / a0

        return BiquadCoeffs(
            b0: b0 * invA0,
            b1: b1 * invA0,
            b2: b2 * invA0,
            a1: a1 * invA0,
            a2: a2 * invA0,
            isBypass: false
        )
    }

    func magnitudeDB(at freq: Double, sampleRate: Double) -> Double {
        if isBypass { return 0.0 }
        let w = 2.0 * .pi * freq / sampleRate
        let cw1 = cos(w)
        let sw1 = -sin(w)
        let cw2 = cos(2.0 * w)
        let sw2 = -sin(2.0 * w)

        let numRe = b0 + b1 * cw1 + b2 * cw2
        let numIm = b1 * sw1 + b2 * sw2
        let denRe = 1.0 + a1 * cw1 + a2 * cw2
        let denIm = a1 * sw1 + a2 * sw2

        let numSq = numRe * numRe + numIm * numIm
        let denSq = max(denRe * denRe + denIm * denIm, 1e-24)
        return 10.0 * log10(max(numSq / denSq, 1e-24))
    }
}

private struct BiquadState {
    var z1: Double = 0
    var z2: Double = 0
}

/// Strictly linear up to 0.96, then gently rolls off peaks toward +/-1.0 with zero harsh square clipping.
@inline(__always)
private func softLimit(_ x: Double) -> Float {
    let knee = 0.96
    let ax = abs(x)
    if ax <= knee {
        return Float(x)
    }
    let sign: Double = x >= 0 ? 1.0 : -1.0
    let excess = (ax - knee) / (1.0 - knee)
    return Float(sign * (knee + (1.0 - knee) * tanh(excess)))
}

private struct EQSnapshot {
    var enabled: Bool = false
    var mode: EQMode = .graphic
    var gains: [Float] = Array(repeating: 0, count: 10)
    var toneX: Double = 0
    var toneY: Double = 0
    var toneMode: ToneFocusMode = .wide
    var balance: Double = 0
    var volumeBoostDB: Double = 0
    var version: UInt64 = 0
}

/// Thread-safe parameter snapshot shared across active taps (read-only on audio thread).
private final class EQSharedParams {
    private let lock = os_unfair_lock_t.allocate(capacity: 1)
    private var snapshot = EQSnapshot()

    init() {
        lock.initialize(to: os_unfair_lock())
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    func update(
        enabled: Bool,
        mode: EQMode,
        gains: [Float],
        toneX: Double,
        toneY: Double,
        toneMode: ToneFocusMode,
        balance: Double,
        volumeBoostDB: Double
    ) {
        os_unfair_lock_lock(lock)
        snapshot.enabled = enabled
        snapshot.mode = mode
        var clean = Array(repeating: Float(0), count: 10)
        for i in 0..<min(10, gains.count) {
            clean[i] = max(-12, min(12, gains[i]))
        }
        snapshot.gains = clean
        snapshot.toneX = max(-100, min(100, toneX))
        snapshot.toneY = max(-100, min(100, toneY))
        snapshot.toneMode = toneMode
        snapshot.balance = max(-1.0, min(1.0, balance))
        snapshot.volumeBoostDB = max(0.0, min(9.0, volumeBoostDB))
        snapshot.version &+= 1
        os_unfair_lock_unlock(lock)
    }

    func tryRead(ifNewerThan knownVersion: UInt64) -> EQSnapshot? {
        guard os_unfair_lock_trylock(lock) else { return nil }
        defer { os_unfair_lock_unlock(lock) }
        guard snapshot.version != knownVersion else { return nil }
        return snapshot
    }

    func readBlocking() -> EQSnapshot {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return snapshot
    }
}

/// Per-AVPlayerItem filter context so Deck A and Deck B NEVER share mutable biquad states during crossfade.
private final class EQTapContext {
    let params: EQSharedParams
    var sampleRate: Double = 44100.0
    var isFloat: Bool = true
    var isNonInterleaved: Bool = true
    var enabled: Bool = false
    var isAllBypass: Bool = true
    var preampLinear: Double = 1.0
    var leftGain: Double = 1.0
    var rightGain: Double = 1.0
    var lastVersion: UInt64 = 0
    var coeffs: [BiquadCoeffs] = Array(repeating: .identity, count: 10)
    // Isolated stereo/mono 64-bit Double filter delay lines for this specific track
    var states: [[BiquadState]] = [
        Array(repeating: BiquadState(), count: 10),
        Array(repeating: BiquadState(), count: 10)
    ]

    init(params: EQSharedParams) {
        self.params = params
    }

    func recompute(from snap: EQSnapshot) {
        self.enabled = snap.enabled
        self.lastVersion = snap.version
        let sr = self.sampleRate

        // Stereo balance gains (only active in Tone XY mode)
        if snap.mode == .tone {
            self.leftGain = snap.balance > 0 ? max(0.0, 1.0 - snap.balance) : 1.0
            self.rightGain = snap.balance < 0 ? max(0.0, 1.0 + snap.balance) : 1.0
        } else {
            self.leftGain = 1.0
            self.rightGain = 1.0
        }

        // Reset all 10 filter slots
        for i in 0..<10 { coeffs[i] = .identity }
        var anyActive = false

        if snap.mode == .graphic {
            let freqs = EqualizerManager.frequencies
            for i in 0..<10 {
                let g = i < snap.gains.count ? snap.gains[i] : 0
                if i == 0 {
                    coeffs[i] = BiquadCoeffs.lowShelf(freq: freqs[i], sampleRate: sr, gainDB: Double(g))
                } else if i == 9 {
                    coeffs[i] = BiquadCoeffs.highShelf(freq: freqs[i], sampleRate: sr, gainDB: Double(g))
                } else {
                    coeffs[i] = BiquadCoeffs.peaking(freq: freqs[i], sampleRate: sr, q: 1.41, gainDB: Double(g))
                }
                if !coeffs[i].isBypass { anyActive = true }
            }
        } else {
            // 2D Tone XY Equalizer (iOS Background Sounds style)
            // X (-100..100) maps logarithmically from 80 Hz to 10,000 Hz
            // Y (-100..100) maps linearly from -12 dB to +12 dB
            let normX = (snap.toneX + 100.0) / 200.0
            let centerFreq = 80.0 * pow(125.0, normX)
            let gainDB = snap.toneY * 0.12
            if abs(gainDB) > 0.05 {
                let q = snap.toneMode == .wide ? 0.65 : 2.8
                coeffs[0] = BiquadCoeffs.peaking(freq: centerFreq, sampleRate: sr, q: q, gainDB: gainDB)
                anyActive = !coeffs[0].isBypass
            }
        }

        let hasBalance = abs(leftGain - 1.0) > 0.001 || abs(rightGain - 1.0) > 0.001
        let hasBoost = snap.volumeBoostDB > 0.05
        self.isAllBypass = !anyActive && !hasBalance && !hasBoost

        if !anyActive && !hasBoost {
            self.preampLinear = 1.0
            return
        }

        var eqPreampDB = 0.0
        if anyActive {
            // Exact cumulative peak gain compensation (log-spaced 20 Hz .. 18 kHz)
            let minF = 20.0
            let maxF = min(18000.0, sr * 0.45)
            let steps = 40
            var peakDB = 0.0
            let logRatio = log(maxF / minF)
            for s in 0...steps {
                let f = minF * exp(logRatio * (Double(s) / Double(steps)))
                var sumDB = 0.0
                for b in 0..<10 {
                    if !coeffs[b].isBypass {
                        sumDB += coeffs[b].magnitudeDB(at: f, sampleRate: sr)
                    }
                }
                if sumDB > peakDB { peakDB = sumDB }
            }
            eqPreampDB = peakDB > 0.25 ? -(peakDB + 0.5) : 0.0
        }
        let totalPreampDB = eqPreampDB + (hasBoost ? snap.volumeBoostDB : 0.0)
        self.preampLinear = pow(10.0, totalPreampDB / 20.0)
    }

    func resetStates() {
        for c in 0..<states.count {
            for b in 0..<states[c].count {
                states[c][b] = BiquadState()
            }
        }
    }
}

// MARK: - EqualizerManager

final class EqualizerManager: ObservableObject {
    static let shared = EqualizerManager()
    static let frequencies: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]
    static let frequencyLabels: [String] = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    private enum Keys {
        static let enabled = "bm_eq_enabled"
        static let mode = "bm_eq_mode"
        static let preset = "bm_eq_preset"
        static let customGains = "bm_eq_custom_gains"
        static let savedPresets = "bm_eq_saved_presets"
        static let activeCustomID = "bm_eq_active_custom_id"
        static let toneX = "bm_eq_tone_x"
        static let toneY = "bm_eq_tone_y"
        static let toneMode = "bm_eq_tone_mode"
        static let balance = "bm_eq_balance"
        static let autoRouteEnabled = "bm_eq_auto_route_enabled"
        static let deviceRules = "bm_eq_device_rules"
        static let volumeBoostEnabled = "bm_eq_volume_boost_enabled"
        static let volumeBoostDB = "bm_eq_volume_boost_db"
    }

    private let defaults = UserDefaults.standard
    private let sharedParams = EQSharedParams()
    private var cancellables = Set<AnyCancellable>()
    private var isSyncingFromDefaults = false
    private let trackedItems = NSHashTable<AVPlayerItem>.weakObjects()
    private var lastSyncedActiveState: Bool = false

    @Published var volumeBoostEnabled: Bool {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(volumeBoostEnabled, forKey: Keys.volumeBoostEnabled)
            pushToDSP()
            syncAudioMixOnTrackedItems()
        }
    }

    @Published var volumeBoostDB: Double {
        didSet {
            let clamped = max(0.0, min(9.0, volumeBoostDB))
            if abs(clamped - volumeBoostDB) > 0.001 {
                volumeBoostDB = clamped
                return
            }
            guard !isSyncingFromDefaults else { return }
            defaults.set(volumeBoostDB, forKey: Keys.volumeBoostDB)
            pushToDSP()
            syncAudioMixOnTrackedItems()
        }
    }

    @Published var isEnabled: Bool {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(isEnabled, forKey: Keys.enabled)
            if isEnabled && mode == .graphic && selectedPreset == .off {
                selectedPreset = .flat
                return
            }
            pushToDSP()
            syncAudioMixOnTrackedItems()
        }
    }

    @Published var mode: EQMode {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(mode.rawValue, forKey: Keys.mode)
            pushToDSP()
            syncAudioMixOnTrackedItems()
        }
    }

    @Published var toneX: Double {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(toneX, forKey: Keys.toneX)
            pushToDSP()
        }
    }

    @Published var toneY: Double {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(toneY, forKey: Keys.toneY)
            pushToDSP()
            syncAudioMixOnTrackedItems()
        }
    }

    @Published var toneMode: ToneFocusMode {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(toneMode.rawValue, forKey: Keys.toneMode)
            pushToDSP()
        }
    }

    @Published var balance: Double {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(balance, forKey: Keys.balance)
            pushToDSP()
            let nowActive = isEffectivelyActive
            if nowActive != lastSyncedActiveState {
                syncAudioMixOnTrackedItems()
            }
        }
    }

    @Published var selectedPreset: EQPreset {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(selectedPreset.rawValue, forKey: Keys.preset)
            if selectedPreset == .off {
                isEnabled = false
            } else if selectedPreset != .custom {
                isEnabled = true
                activeCustomPresetID = nil
                gains = selectedPreset.gains
            }
            pushToDSP()
            syncAudioMixOnTrackedItems()
        }
    }

    @Published var gains: [Float] {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(gains.map { Double($0) }, forKey: Keys.customGains)
            pushToDSP()
        }
    }

    @Published var savedPresets: [CustomEQPreset] = []
    @Published var activeCustomPresetID: UUID? {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(activeCustomPresetID?.uuidString, forKey: Keys.activeCustomID)
        }
    }

    @Published var autoRoutePresetEnabled: Bool = true {
        didSet {
            guard !isSyncingFromDefaults else { return }
            defaults.set(autoRoutePresetEnabled, forKey: Keys.autoRouteEnabled)
            if autoRoutePresetEnabled {
                refreshCurrentAudioRoute(applyRuleIfEnabled: true)
            }
        }
    }

    @Published private(set) var currentDeviceKey: String = AVAudioSession.Port.builtInSpeaker.rawValue
    @Published private(set) var currentDeviceName: String = "Altavoz del iPhone"
    @Published private(set) var currentDevicePortType: String = AVAudioSession.Port.builtInSpeaker.rawValue
    @Published private(set) var devicePresetRules: [AudioDevicePresetRule] = []

    var isEffectivelyActive: Bool {
        if volumeBoostEnabled && volumeBoostDB > 0.05 { return true }
        guard isEnabled else { return false }
        if mode == .tone {
            return abs(toneY) >= 0.5 || abs(balance) >= 0.005
        }
        return selectedPreset != .off
    }

    var activeDisplayName: String {
        if !isEnabled { return "Desactivado" }
        if mode == .tone {
            return toneMode == .wide ? "Tono amplio" : "Tono enfocado"
        }
        if selectedPreset == .off { return "Desactivado" }
        if selectedPreset == .custom,
           let id = activeCustomPresetID,
           let found = savedPresets.first(where: { $0.id == id }) {
            return found.name
        }
        return selectedPreset.displayName
    }

    private init() {
        let initialEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? false
        let initialMode = EQMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .graphic
        let rawPreset = defaults.string(forKey: Keys.preset) ?? EQPreset.off.rawValue
        let initialPreset = EQPreset(rawValue: rawPreset) ?? .off

        var initialGains: [Float] = initialPreset.gains
        if initialPreset == .custom, let arr = defaults.array(forKey: Keys.customGains) as? [Double], arr.count == 10 {
            initialGains = arr.map { Float(max(-12, min(12, $0))) }
        }

        self.mode = initialMode
        self.toneX = max(-100, min(100, defaults.double(forKey: Keys.toneX)))
        self.toneY = max(-100, min(100, defaults.double(forKey: Keys.toneY)))
        self.toneMode = ToneFocusMode(rawValue: defaults.string(forKey: Keys.toneMode) ?? "") ?? .wide
        self.balance = max(-1.0, min(1.0, defaults.double(forKey: Keys.balance)))
        self.volumeBoostEnabled = defaults.object(forKey: Keys.volumeBoostEnabled) as? Bool ?? false
        let storedBoost = defaults.object(forKey: Keys.volumeBoostDB) as? Double ?? 3.0
        self.volumeBoostDB = max(0.0, min(9.0, storedBoost))
        self.isEnabled = initialEnabled && (initialMode == .tone || initialPreset != .off)
        self.selectedPreset = initialPreset
        self.gains = initialGains

        if let rawData = defaults.data(forKey: Keys.savedPresets),
           let decoded = try? JSONDecoder().decode([CustomEQPreset].self, from: rawData) {
            self.savedPresets = decoded
        }
        if let idStr = defaults.string(forKey: Keys.activeCustomID) {
            self.activeCustomPresetID = UUID(uuidString: idStr)
        }

        pushToDSP()

        self.autoRoutePresetEnabled = defaults.object(forKey: Keys.autoRouteEnabled) as? Bool ?? true
        if let rawRules = defaults.data(forKey: Keys.deviceRules),
           let decodedRules = try? JSONDecoder().decode([AudioDevicePresetRule].self, from: rawRules) {
            self.devicePresetRules = decodedRules
        }
        refreshCurrentAudioRoute(applyRuleIfEnabled: true)

        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.refreshCurrentAudioRoute(applyRuleIfEnabled: true)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reloadFromSettingsBundle()
                self?.refreshCurrentAudioRoute(applyRuleIfEnabled: false)
            }
            .store(in: &cancellables)
    }

    func reloadFromSettingsBundle() {
        let extEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? false
        let extPresetRaw = defaults.string(forKey: Keys.preset) ?? EQPreset.off.rawValue
        let extPreset = EQPreset(rawValue: extPresetRaw) ?? .off

        isSyncingFromDefaults = true
        if mode == .graphic {
            if extPreset == .off {
                isEnabled = false
                selectedPreset = .off
            } else {
                isEnabled = extEnabled
                selectedPreset = extPreset
                if extPreset == .custom,
                   let arr = defaults.array(forKey: Keys.customGains) as? [Double],
                   arr.count == 10 {
                    gains = arr.map { Float(max(-12, min(12, $0))) }
                } else if extPreset != .custom {
                    activeCustomPresetID = nil
                    gains = extPreset.gains
                }
            }
        } else {
            isEnabled = extEnabled
        }
        isSyncingFromDefaults = false
        pushToDSP()
        syncAudioMixOnTrackedItems()
    }

    func setBand(_ index: Int, gainDB: Float) {
        guard gains.indices.contains(index) else { return }
        let clamped = max(-12, min(12, gainDB))
        gains[index] = clamped
        if selectedPreset != .custom {
            selectedPreset = .custom
        }
        activeCustomPresetID = nil
        if !isEnabled {
            isEnabled = true
        }
    }

    func setTone(x: Double, y: Double) {
        let wasActive = isEffectivelyActive
        let cx = max(-100, min(100, x))
        let cy = max(-100, min(100, y))
        isSyncingFromDefaults = true
        toneX = cx
        toneY = cy
        if !isEnabled {
            isEnabled = true
        }
        isSyncingFromDefaults = false
        defaults.set(cx, forKey: Keys.toneX)
        defaults.set(cy, forKey: Keys.toneY)
        defaults.set(isEnabled, forKey: Keys.enabled)
        pushToDSP()
        if wasActive != isEffectivelyActive {
            syncAudioMixOnTrackedItems()
        }
    }

    func resetTone() {
        toneX = 0
        toneY = 0
        balance = 0
    }

    func resetToFlat() {
        activeCustomPresetID = nil
        gains = Array(repeating: 0, count: 10)
        selectedPreset = .flat
    }

    func saveCustomPreset(name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let preset = CustomEQPreset(name: clean, gains: gains)
        savedPresets.insert(preset, at: 0)
        activeCustomPresetID = preset.id
        selectedPreset = .custom
        isEnabled = true
        persistSavedPresets()
    }

    func applyCustomPreset(_ preset: CustomEQPreset) {
        guard preset.gains.count == 10 else { return }
        activeCustomPresetID = preset.id
        gains = preset.gains
        selectedPreset = .custom
        isEnabled = true
    }

    func deleteCustomPreset(_ preset: CustomEQPreset) {
        savedPresets.removeAll { $0.id == preset.id }
        if activeCustomPresetID == preset.id {
            activeCustomPresetID = nil
        }
        devicePresetRules.removeAll { $0.customPresetID == preset.id }
        persistDeviceRules()
        persistSavedPresets()
    }

    // MARK: - Auto-preset por dispositivo de salida de audio

    static func symbolName(for portTypeRaw: String) -> String {
        switch AVAudioSession.Port(rawValue: portTypeRaw) {
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            return "headphones"
        case .headphones:
            return "headphones"
        case .airPlay:
            return "airplayaudio"
        case .carAudio:
            return "car.fill"
        case .builtInSpeaker:
            return "iphone.gen3"
        case .usbAudio:
            return "cable.connector"
        default:
            return "hifispeaker.fill"
        }
    }

    func refreshCurrentAudioRoute(applyRuleIfEnabled: Bool) {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let output = outputs.first else {
            currentDeviceKey = AVAudioSession.Port.builtInSpeaker.rawValue
            currentDeviceName = "Altavoz del iPhone"
            currentDevicePortType = AVAudioSession.Port.builtInSpeaker.rawValue
            return
        }
        let portType = output.portType
        let cleanName: String
        if portType == .builtInSpeaker {
            cleanName = "Altavoz del iPhone"
        } else {
            let raw = output.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            cleanName = raw.isEmpty ? "Dispositivo de audio" : raw
        }
        let uid = output.uid.trimmingCharacters(in: .whitespacesAndNewlines)
        let key: String
        if portType == .builtInSpeaker {
            key = AVAudioSession.Port.builtInSpeaker.rawValue
        } else if !uid.isEmpty {
            key = uid
        } else {
            key = "\(portType.rawValue):\(cleanName)"
        }

        let routeChanged = (key != currentDeviceKey)
        currentDeviceKey = key
        currentDeviceName = cleanName
        currentDevicePortType = portType.rawValue

        if applyRuleIfEnabled && autoRoutePresetEnabled && (routeChanged || true) {
            if let rule = devicePresetRules.first(where: { $0.id == key }) {
                applyDeviceRule(rule)
            }
        }
    }

    private func applyDeviceRule(_ rule: AudioDevicePresetRule) {
        if let customID = rule.customPresetID,
           let custom = savedPresets.first(where: { $0.id == customID }) {
            if mode != .graphic { mode = .graphic }
            if activeCustomPresetID != custom.id || selectedPreset != .custom || !isEnabled {
                applyCustomPreset(custom)
            }
            return
        }
        if let raw = rule.builtInPresetRaw,
           let builtIn = EQPreset(rawValue: raw) {
            if mode != .graphic { mode = .graphic }
            if selectedPreset != builtIn || (builtIn != .off && !isEnabled) {
                selectedPreset = builtIn
            }
        }
    }

    func assignCurrentPresetToCurrentDevice() {
        refreshCurrentAudioRoute(applyRuleIfEnabled: false)
        let customID: UUID? = (isEnabled && selectedPreset == .custom) ? activeCustomPresetID : nil
        let builtInRaw: String? = isEnabled
            ? (customID == nil ? selectedPreset.rawValue : nil)
            : EQPreset.off.rawValue

        let rule = AudioDevicePresetRule(
            id: currentDeviceKey,
            deviceName: currentDeviceName,
            portTypeRaw: currentDevicePortType,
            builtInPresetRaw: builtInRaw,
            customPresetID: customID
        )
        devicePresetRules.removeAll { $0.id == rule.id }
        devicePresetRules.insert(rule, at: 0)
        persistDeviceRules()
    }

    func deleteDeviceRule(id: String) {
        devicePresetRules.removeAll { $0.id == id }
        persistDeviceRules()
    }

    func ruleDisplayName(_ rule: AudioDevicePresetRule) -> String {
        if let customID = rule.customPresetID,
           let found = savedPresets.first(where: { $0.id == customID }) {
            return found.name
        }
        if let raw = rule.builtInPresetRaw,
           let builtIn = EQPreset(rawValue: raw) {
            return builtIn.displayName
        }
        return "Desactivado"
    }

    private func persistDeviceRules() {
        if let encoded = try? JSONEncoder().encode(devicePresetRules) {
            defaults.set(encoded, forKey: Keys.deviceRules)
        }
    }

    private func persistSavedPresets() {
        if let encoded = try? JSONEncoder().encode(savedPresets) {
            defaults.set(encoded, forKey: Keys.savedPresets)
        }
    }

    private func pushToDSP() {
        sharedParams.update(
            enabled: isEffectivelyActive,
            mode: mode,
            gains: gains,
            toneX: toneX,
            toneY: toneY,
            toneMode: toneMode,
            balance: balance,
            volumeBoostDB: volumeBoostEnabled ? volumeBoostDB : 0.0
        )
    }

    // MARK: - Bit-Clean Bypass & Dynamic Tap Attachment

    func attachTap(to item: AVPlayerItem) {
        if Thread.isMainThread {
            trackedItems.add(item)
            if isEffectivelyActive {
                installTapIfNeeded(on: item)
            } else {
                item.audioMix = nil
            }
        } else {
            DispatchQueue.main.async { [weak self, weak item] in
                guard let self, let item else { return }
                self.attachTap(to: item)
            }
        }
    }

    private func syncAudioMixOnTrackedItems() {
        let items = trackedItems.allObjects
        let active = isEffectivelyActive
        lastSyncedActiveState = active
        for item in items {
            if active {
                installTapIfNeeded(on: item)
            } else if item.audioMix != nil {
                item.audioMix = nil
            }
        }
    }

    private func installTapIfNeeded(on item: AVPlayerItem) {
        guard item.audioMix == nil else { return }
        let paramsSnapshot = sharedParams
        let asset = item.asset
        Task { [weak item, weak self] in
            do {
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                guard let audioTrack = tracks.first, item != nil else { return }
                let context = EQTapContext(params: paramsSnapshot)
                guard let tap = Self.makeProcessingTap(context: context) else { return }
                let inputParams = AVMutableAudioMixInputParameters(track: audioTrack)
                inputParams.audioTapProcessor = tap
                let mix = AVMutableAudioMix()
                mix.inputParameters = [inputParams]
                await MainActor.run { [weak item, weak self] in
                    guard let self, let item, self.isEffectivelyActive else { return }
                    if item.audioMix == nil {
                        item.audioMix = mix
                    }
                }
            } catch {
                // Fail-safe: leave item.audioMix nil so original playback never fails
            }
        }
    }

    private static func makeProcessingTap(context: EQTapContext) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(context).toOpaque()),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { tap in
                let raw = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<EQTapContext>.fromOpaque(raw).release()
            },
            prepare: { tap, _, processingFormat in
                let ctx = Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let asbd = processingFormat.pointee
                ctx.sampleRate = asbd.mSampleRate > 1000 ? asbd.mSampleRate : 44100.0
                ctx.isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
                ctx.isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
                let snap = ctx.params.readBlocking()
                ctx.recompute(from: snap)
                ctx.resetStates()
            },
            unprepare: { tap in
                let ctx = Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                ctx.resetStates()
            },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                var framesRead: CMItemCount = 0
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    nil,
                    &framesRead
                )
                numberFramesOut.pointee = framesRead
                guard status == noErr, framesRead > 0 else { return }

                let ctx = Unmanaged<EQTapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                if let updated = ctx.params.tryRead(ifNewerThan: ctx.lastVersion) {
                    ctx.recompute(from: updated)
                }
                guard ctx.enabled, !ctx.isAllBypass, ctx.isFloat else { return }

                let frameCount = Int(framesRead)
                let preamp = ctx.preampLinear
                let lGain = ctx.leftGain
                let rGain = ctx.rightGain
                let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)

                if ctx.isNonInterleaved {
                    let chLimit = min(abl.count, ctx.states.count)
                    for ch in 0..<chLimit {
                        guard let mData = abl[ch].mData else { continue }
                        let chScale = (ch == 0 ? lGain : rGain) * preamp
                        let samples = mData.assumingMemoryBound(to: Float.self)
                        for i in 0..<frameCount {
                            var y = Double(samples[i]) * chScale
                            for b in 0..<10 {
                                let c = ctx.coeffs[b]
                                if c.isBypass { continue }
                                let x = y
                                let z1 = ctx.states[ch][b].z1
                                let z2 = ctx.states[ch][b].z2
                                y = c.b0 * x + z1
                                ctx.states[ch][b].z1 = c.b1 * x - c.a1 * y + z2
                                ctx.states[ch][b].z2 = c.b2 * x - c.a2 * y
                            }
                            samples[i] = softLimit(y)
                        }
                    }
                } else if let first = abl.first, let mData = first.mData {
                    let chCount = max(1, Int(first.mNumberChannels))
                    let chLimit = min(chCount, ctx.states.count)
                    let samples = mData.assumingMemoryBound(to: Float.self)
                    for ch in 0..<chLimit {
                        let chScale = (ch == 0 ? lGain : rGain) * preamp
                        var idx = ch
                        for _ in 0..<frameCount {
                            var y = Double(samples[idx]) * chScale
                            for b in 0..<10 {
                                let c = ctx.coeffs[b]
                                if c.isBypass { continue }
                                let x = y
                                let z1 = ctx.states[ch][b].z1
                                let z2 = ctx.states[ch][b].z2
                                y = c.b0 * x + z1
                                ctx.states[ch][b].z1 = c.b1 * x - c.a1 * y + z2
                                ctx.states[ch][b].z2 = c.b2 * x - c.a2 * y
                            }
                            samples[idx] = softLimit(y)
                            idx += chCount
                        }
                    }
                }
            }
        )

        var tapOut: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapOut
        )
        guard status == noErr else { return nil }
        return tapOut
    }
}
