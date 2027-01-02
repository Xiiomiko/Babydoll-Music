import Foundation

/// Motor local de recomendaciones estilo Spotify para Babydoll Music (R2 y YouTube Music).
/// Registra señales implícitas (escuchas completas, skips tempranos, replays en sesión,
/// franja horaria, decaimiento temporal y fatiga de artista) y aplica mezcla 70/30 +
/// penalización por repetición para mejorar Autoplay, Radio e Inicio.
@MainActor
final class RecommendationEngine {
    static let shared = RecommendationEngine()

    enum TimeSlot: String, Codable, CaseIterable {
        case morning    // 05:00 - 11:59
        case afternoon  // 12:00 - 17:59
        case evening    // 18:00 - 22:59
        case lateNight  // 23:00 - 04:59

        static func current(date: Date = Date()) -> TimeSlot {
            let hour = Calendar.current.component(.hour, from: date)
            switch hour {
            case 5..<12: return .morning
            case 12..<18: return .afternoon
            case 18..<23: return .evening
            default: return .lateNight
            }
        }
    }

    struct TrackSignals: Codable {
        var fullListens: Int = 0
        var partialListens: Int = 0
        var earlySkips: Int = 0
        var sameSessionReplays: Int = 0
        var lastPlayedAt: TimeInterval = 0
        var lastSkippedAt: TimeInterval = 0
        var timeSlotCounts: [String: Int] = [:]
    }

    private let storageKey = "babydoll.reco.signals.v1"
    private let defaults = UserDefaults.standard
    private var signals: [String: TrackSignals] = [:]

    // Memoria de la sesión actual (ánimo / continuidad y fatiga temporal)
    private var sessionPlayedTrackIDs: Set<String> = []
    private var recentArtists: [String] = []          // últimos 5 artistas reproducidos
    private var sessionArtistSkips: [String: Int] = [:]
    private var sessionSkippedTrackIDs: Set<String> = []
    private var lastSaveWorkItem: DispatchWorkItem?

    private init() {
        load()
    }

    // MARK: - Registro de señales implícitas

    /// Registra la transición desde una canción al avanzar o terminar.
    func recordTransition(
        track: PlayableTrack,
        listenedSeconds: Double,
        duration: Double,
        userInitiated: Bool
    ) {
        let now = Date().timeIntervalSince1970
        let slot = TimeSlot.current().rawValue
        let normalizedArtist = Self.normalizeArtist(track.artist)
        var entry = signals[track.id] ?? TrackSignals()

        let safeDuration = max(duration, 0)
        let ratio: Double = safeDuration > 1 ? min(1.0, max(0.0, listenedSeconds / safeDuration)) : 0
        let isNaturalEnd = !userInitiated && (safeDuration <= 1 || ratio >= 0.72)
        let isFullListen = isNaturalEnd || ratio >= 0.75 || (safeDuration > 0 && listenedSeconds >= safeDuration - 12)
        let isEarlySkip = userInitiated && !isFullListen && (listenedSeconds < 28 && ratio < 0.40)

        if isFullListen {
            entry.fullListens += 1
            entry.lastPlayedAt = now
            entry.timeSlotCounts[slot, default: 0] += 1
            if sessionPlayedTrackIDs.contains(track.id) {
                entry.sameSessionReplays += 1
            }
            sessionPlayedTrackIDs.insert(track.id)
            if !normalizedArtist.isEmpty {
                recentArtists.append(normalizedArtist)
                if recentArtists.count > 5 { recentArtists.removeFirst(recentArtists.count - 5) }
                // Si el usuario escucha completa una canción del artista, reduce la fatiga temporal.
                if let count = sessionArtistSkips[normalizedArtist], count > 0 {
                    sessionArtistSkips[normalizedArtist] = count - 1
                }
            }
        } else if isEarlySkip {
            entry.earlySkips += 1
            entry.lastSkippedAt = now
            sessionSkippedTrackIDs.insert(track.id)
            if !normalizedArtist.isEmpty {
                sessionArtistSkips[normalizedArtist, default: 0] += 1
            }
        } else if listenedSeconds >= 30 || ratio >= 0.40 {
            entry.partialListens += 1
            entry.lastPlayedAt = now
            entry.timeSlotCounts[slot, default: 0] += 1
            sessionPlayedTrackIDs.insert(track.id)
            if !normalizedArtist.isEmpty {
                recentArtists.append(normalizedArtist)
                if recentArtists.count > 5 { recentArtists.removeFirst(recentArtists.count - 5) }
            }
        }

        signals[track.id] = entry
        scheduleSave()
    }

    /// Incorpora eventos importados (Spotify / Apple Music / Backup) en las señales locales.
    func ingestImportedEvents(_ events: [ListeningEvent]) {
        guard !events.isEmpty else { return }
        for ev in events {
            var entry = signals[ev.trackID] ?? TrackSignals()
            let slot = TimeSlot.current(date: ev.timestamp).rawValue
            let ts = ev.timestamp.timeIntervalSince1970
            if ev.completed {
                entry.fullListens += 1
                entry.lastPlayedAt = max(entry.lastPlayedAt, ts)
                entry.timeSlotCounts[slot, default: 0] += 1
            } else if ev.qualifiedPlay {
                entry.partialListens += 1
                entry.lastPlayedAt = max(entry.lastPlayedAt, ts)
                entry.timeSlotCounts[slot, default: 0] += 1
            } else if ev.skipped {
                entry.earlySkips += 1
                entry.lastSkippedAt = max(entry.lastSkippedAt, ts)
            }
            signals[ev.trackID] = entry
        }
        scheduleSave()
    }

    func resetSession() {
        sessionPlayedTrackIDs.removeAll()
        recentArtists.removeAll()
        sessionArtistSkips.removeAll()
        sessionSkippedTrackIDs.removeAll()
    }

    // MARK: - Cálculo de afinidad y ranking 70/30 + diversidad

    /// Puntaje compuesto de afinidad para una canción en el contexto actual.
    func score(
        for candidate: PlayableTrack,
        seed: PlayableTrack? = nil,
        userStore: UserStore?,
        now: TimeInterval = Date().timeIntervalSince1970,
        allowJitter: Bool = true
    ) -> Double {
        if userStore?.isTrackNotRecommended(candidate) == true {
            return -10_000
        }

        var s: Double = allowJitter ? Double.random(in: 0..<0.9) : 0
        let entry = signals[candidate.id]
        let slot = TimeSlot.current(date: Date(timeIntervalSince1970: now)).rawValue
        let candArtist = Self.normalizeArtist(candidate.artist)
        let candAlbum = candidate.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. Señales implícitas con decaimiento temporal (vida media ~21 días).
        if let entry {
            let daysSincePlay = entry.lastPlayedAt > 0 ? max(0, (now - entry.lastPlayedAt) / 86_400.0) : 999
            let recencyFactor = entry.lastPlayedAt > 0 ? pow(0.5, daysSincePlay / 21.0) : 0.35

            let positiveRaw =
                Double(entry.fullListens) * 3.0 +
                Double(entry.partialListens) * 1.2 +
                Double(entry.sameSessionReplays) * 4.0

            // Log-damping evita que una sola canción quemada monopolice toda la cola.
            s += log2(1.0 + max(0, positiveRaw)) * (0.65 + 0.35 * recencyFactor) * 2.2

            // Penalización fuerte por skips tempranos.
            let skipPenalty = min(9.0, Double(entry.earlySkips) * 2.4)
            s -= skipPenalty

            // Enfriamiento de 48h si se saltó hace poco.
            if entry.lastSkippedAt > 0 {
                let hoursSinceSkip = (now - entry.lastSkippedAt) / 3_600.0
                if hoursSinceSkip < 48 {
                    s -= (1.0 - hoursSinceSkip / 48.0) * 5.0
                }
            }

            // Afinidad con la franja horaria actual (mañana / tarde / noche / madrugada).
            let slotHits = entry.timeSlotCounts[slot] ?? 0
            if slotHits > 0 {
                s += min(3.2, Double(slotHits) * 0.9)
            }
        }

        // 2. Favoritas y señal explícita.
        if userStore?.isFavorite(candidate.id) == true {
            s += 4.5
        }

        // 3. Reproducciones históricas (para canciones reproducidas antes de activar este motor).
        let legacyPlays = userStore?.playCounts[candidate.id] ?? 0
        if legacyPlays == 0 && (entry?.fullListens ?? 0) == 0 {
            // Ligero impulso de descubrimiento para canciones nuevas/poco oídas.
            s += 1.4
        } else if legacyPlays > 12 {
            // Evita sobreexponer canciones ya muy repetidas.
            s -= min(2.0, Double(legacyPlays - 12) * 0.12)
        }

        // 4. Coherencia con la semilla (álbum, era y artista).
        if let seed {
            let seedAlbum = seed.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let seedArtist = Self.normalizeArtist(seed.artist)
            let seedYear = seed.year ?? ""

            if !seedAlbum.isEmpty && candAlbum == seedAlbum {
                s += 3.8
            } else if !seedYear.isEmpty && candidate.year == seedYear {
                s += 2.2
            }
            if !seedArtist.isEmpty && !candArtist.isEmpty && (candArtist.contains(seedArtist) || seedArtist.contains(candArtist)) {
                s += 2.1
            }
        }

        // 5. Ánimo de sesión y fatiga de artista.
        if !candArtist.isEmpty {
            if recentArtists.contains(where: { candArtist.contains($0) || $0.contains(candArtist) }) {
                s += 1.6
            }
            let artistSkips = sessionArtistSkips[candArtist] ?? 0
            if artistSkips >= 2 {
                s -= 5.0
            } else if artistSkips == 1 {
                s -= 1.8
            }
        }
        if sessionSkippedTrackIDs.contains(candidate.id) {
            s -= 6.0
        }

        return s
    }

    /// Ordena candidatos aplicando mezcla 70% afinidad / 30% descubrimiento + ventana de diversidad.
    func rankCandidates(
        _ candidates: [PlayableTrack],
        seed: PlayableTrack? = nil,
        userStore: UserStore?,
        limit: Int? = nil,
        enforceDiversity: Bool = true,
        maxPerArtistInWindow: Int = 2,
        windowSize: Int = 6
    ) -> [PlayableTrack] {
        guard !candidates.isEmpty else { return [] }
        let targetCount = limit ?? candidates.count
        let now = Date().timeIntervalSince1970
        let seedAlbum = seed?.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""

        let scored = candidates.compactMap { cand -> (track: PlayableTrack, score: Double, isDiscovery: Bool)? in
            let sc = score(for: cand, seed: seed, userStore: userStore, now: now)
            if sc < -5_000 { return nil }
            let plays = (userStore?.playCounts[cand.id] ?? 0) + (signals[cand.id]?.fullListens ?? 0)
            let isFav = userStore?.isFavorite(cand.id) == true
            let isDiscovery = !isFav && plays <= 1
            return (cand, sc, isDiscovery)
        }

        let familiar = scored.filter { !$0.isDiscovery }.sorted { $0.score > $1.score }
        let discovery = scored.filter { $0.isDiscovery }.sorted { $0.score > $1.score }

        // Intercalado 70/30: ~2 de afinidad por cada 1 de descubrimiento.
        var blended: [PlayableTrack] = []
        var fi = 0
        var di = 0
        var slotCounter = 0
        while fi < familiar.count || di < discovery.count {
            let pickDiscovery = (slotCounter % 3 == 2) && di < discovery.count
            if pickDiscovery {
                blended.append(discovery[di].track)
                di += 1
            } else if fi < familiar.count {
                blended.append(familiar[fi].track)
                fi += 1
            } else if di < discovery.count {
                blended.append(discovery[di].track)
                di += 1
            }
            slotCounter += 1
        }

        guard enforceDiversity else {
            return Array(blended.prefix(targetCount))
        }

        // Re-ordenamiento con ventana deslizante de diversidad (artista y álbum).
        var result: [PlayableTrack] = []
        var remaining = blended
        while result.count < targetCount && !remaining.isEmpty {
            let window = result.suffix(windowSize)
            var pickedIndex: Int?

            for idx in remaining.indices {
                let cand = remaining[idx]
                let artist = Self.normalizeArtist(cand.artist)
                let album = cand.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

                let artistCount = artist.isEmpty ? 0 : window.filter { Self.normalizeArtist($0.artist) == artist }.count
                let samePrevAlbum = !album.isEmpty && album != seedAlbum &&
                    result.last?.collectionTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == album

                if artistCount < maxPerArtistInWindow && !samePrevAlbum {
                    pickedIndex = idx
                    break
                }
            }

            let chosen = remaining.remove(at: pickedIndex ?? 0)
            result.append(chosen)
        }

        return result
    }

    // MARK: - Utilidades y persistencia

    private static func normalizeArtist(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func load() {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: TrackSignals].self, from: data) else {
            return
        }
        signals = decoded
    }

    private func scheduleSave() {
        lastSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let encoded = try? JSONEncoder().encode(self.signals) {
                self.defaults.set(encoded, forKey: self.storageKey)
            }
        }
        lastSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }
}
