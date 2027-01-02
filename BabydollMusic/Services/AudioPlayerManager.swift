import AVFoundation
import Combine
import CryptoKit
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
final class PlaybackClock: ObservableObject {
    @Published fileprivate(set) var currentTime: Double = 0
}

@MainActor
final class AudioPlayerManager: ObservableObject {
    let clock = PlaybackClock()
    @Published private(set) var currentTrack: PlayableTrack? {
        didSet { Task { @MainActor [weak self] in self?.publishWidget() } }
    }
    @Published private(set) var queue: [PlayableTrack] = [] {
        didSet {
            if queueItemIDs.count != queue.count {
                reconcileQueueItemIDs()
            }
            Task { @MainActor [weak self] in self?.publishWidget() }
        }
    }
    /// Identidad estable por ocurrencia de cada elemento en `queue` (evita colisiones con duplicados).
    @Published private(set) var queueItemIDs: [UUID] = []

    private func resetQueueItemIDs() {
        queueItemIDs = queue.map { _ in UUID() }
    }

    private func reconcileQueueItemIDs() {
        if queueItemIDs.count < queue.count {
            queueItemIDs.append(contentsOf: (0..<(queue.count - queueItemIDs.count)).map { _ in UUID() })
        } else if queueItemIDs.count > queue.count {
            queueItemIDs.removeLast(queueItemIDs.count - queue.count)
        }
    }
    var isReorderingQueue: Bool = false
    @Published private(set) var currentIndex: Int = 0 {
        didSet { Task { @MainActor [weak self] in self?.publishWidget() } }
    }

    // Prefetched next track for instant skipping
    private var preloadedNextTrackID: String?
    private var preloadedNextItem: AVPlayerItem?
    private var preloadArtworkTask: Task<Void, Never>?
    private var preloadStatusObserver: NSKeyValueObservation?
    private var preloadDownloadTask: Task<Void, Never>?
    private var ytResolveTask: Task<Void, Never>?
    private var authoritativeYTDuration: Double?
    private var preloadedNextYTDuration: Double?
    /// Últimas canciones que sonaron (la actual primero): se quedan en caché para volver sin esperar.
    private var recentTrackIDs: [String] = []
    @Published private(set) var isPlaying = false {
        didSet {
            if oldValue && !isPlaying { savePlaybackPosition() }
            Task { @MainActor [weak self] in self?.publishWidget() }
        }
    }
    @Published var isVideoModeActive: Bool = true {
        didSet {
            UserDefaults.standard.set(isVideoModeActive, forKey: lastVideoModeDefaultsKey)
        }
    }
    @Published private(set) var activeVideoPlayer: AVPlayer? = nil
    @Published private(set) var lastVideoDiagnosticNote: String? = nil
    @Published var videoQuality: VideoQualityOption = VideoQualityOption.current
    var isPiPActive: Bool = false
    private var separateVideoPlayer: AVPlayer? = nil
    private var bgObserver: NSObjectProtocol? = nil
    private var fgObserver: NSObjectProtocol? = nil

    func setVideoQuality(_ quality: VideoQualityOption) {
        videoQuality = quality
        UserDefaults.standard.set(quality.rawValue, forKey: VideoQualityOption.storageKey)

        // Apply immediately to active video player item (switches HLS adaptively in place)
        if let vp = activeVideoPlayer, let item = vp.currentItem {
            item.preferredMaximumResolution = quality.preferredMaximumResolution
            item.preferredPeakBitRate = quality.preferredPeakBitRate
            if let urlAsset = item.asset as? AVURLAsset {
                let u = urlAsset.url
                let isHLS = u.pathExtension.lowercased() == "m3u8" || u.absoluteString.lowercased().contains(".m3u8")
                if !isHLS, !u.isFileURL, let track = currentTrack, track.isMusicVideo, track.code == "yt" {
                    let resumeTime = exactPlaybackTime()
                    let wasPlaying = isPlaying
                    Task { @MainActor [weak self] in
                        YouTubeMusicService.shared.invalidateStreamCache(for: track.msgID)
                        guard let self, self.currentTrack?.id == track.id else { return }
                        do {
                            let stream = try await YouTubeMusicService.shared.resolveStream(videoId: track.msgID)
                            guard self.currentTrack?.id == track.id else { return }
                            if let muxed = stream.muxedVideoURL {
                                self.teardownSeparateVideoPlayer()
                                self.startItem(
                                    url: muxed,
                                    mimeOverride: nil,
                                    recordPlay: false,
                                    track: track,
                                    httpHeaders: ["User-Agent": stream.muxedVideoUserAgent ?? stream.userAgent],
                                    mimeHint: "video/mp4",
                                    isMuxedVideo: true
                                )
                                if resumeTime > 0.3 {
                                    self.seek(to: resumeTime)
                                }
                                if !wasPlaying && self.isPlaying {
                                    self.togglePlayPause()
                                }
                            } else if let videoOnly = stream.videoOnlyURL {
                                self.startSeparateVideoPlayer(
                                    url: videoOnly,
                                    userAgent: stream.muxedVideoUserAgent ?? stream.userAgent
                                )
                            }
                        } catch {
                            self.lastVideoDiagnosticNote = "QualitySwitch error: \(error.localizedDescription)"
                        }
                    }
                }
            }
        }
    }

    var isPlayingVideoTrack: Bool {
        currentTrack?.isMusicVideo == true
    }

    var isNextTrackVideo: Bool {
        guard let nextIdx = nextAutoIndex(),
              queue.indices.contains(nextIdx) else { return false }
        return queue[nextIdx].isMusicVideo
    }

    var isCrossfadeUnavailableForVideo: Bool {
        isPlayingVideoTrack || isNextTrackVideo
    }
    @Published private(set) var isBuffering = false
    @Published private(set) var playbackError: String?

    func clearPlaybackError() {
        playbackError = nil
    }
    @Published private(set) var isCrossfading = false
    var currentTime: Double {
        get { clock.currentTime }
        set {
            if abs(clock.currentTime - newValue) > 0.001 || newValue == 0 {
                clock.currentTime = newValue
            }
        }
    }

    /// Reads AVPlayer's exact clock directly without waiting for the 0.25s periodic observer.
    func exactPlaybackTime() -> Double {
        if let seekTarget = activeSeekTarget {
            return seekTarget
        }
        let secs = CMTimeGetSeconds(player.currentTime())
        if secs.isFinite && secs >= 0 {
            return secs
        }
        return clock.currentTime
    }
    @Published private(set) var duration: Double = 0
    @Published var isShuffleEnabled = false
    @Published var repeatMode: RepeatMode = .off
    @Published var isNowPlayingPresented = false
    @Published private(set) var sleepTimerMinutes: Int = 0
    @Published private(set) var playbackRate: Float = 1.0
    @Published private(set) var sleepTimerEndDate: Date?
    @Published private(set) var audioOutputIcon: String = "airplayaudio"
    @Published private(set) var audioOutputName: String = ""
    @Published var systemVolume: Float = AVAudioSession.sharedInstance().outputVolume
    var isUserDraggingVolume = false
    private var seekGeneration: Int = 0
    private var activeSeekTarget: Double?
    private var activeSeekStartedAt: TimeInterval = 0

    private let playerA = AVPlayer()
    private let playerB = AVPlayer()
    private var activeIsA = true
    private var player: AVPlayer { activeIsA ? playerA : playerB }
    private var standbyPlayer: AVPlayer { activeIsA ? playerB : playerA }

    private var timeObserver: Any?
    private weak var observedPlayer: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var itemStatusObserver: NSKeyValueObservation?
    private var volumeObserver: NSKeyValueObservation?
    private var lastNowPlayingSync: TimeInterval = 0
    /// Real accumulated listening seconds for the current play session (immune to scrubbing/skips).
    private var trackedPlayTrackID: String?
    private var playAccumulatedSeconds: Double = 0
    private var playCountedForCurrentRun: Bool = false
    private var lastPlaySampleSeconds: Double?
    private var lastPlaySampleUptime: TimeInterval?
    private var resumeAfterInterruption = false
    private var mimeRetryIndex = 0
    private var ytPlaybackRetryCount = 0
    private let maxYTPlaybackRetries = 2
    private var workingMime: [String: String] =
        (UserDefaults.standard.dictionary(forKey: "bm.workingMime.v1") as? [String: String]) ?? [:] {
        didSet { UserDefaults.standard.set(workingMime, forKey: "bm.workingMime.v1") }
    }
    private var needsReload = false
    private var failObserver: NSObjectProtocol?
    private var controlStatusObservers: [NSKeyValueObservation] = []
    private let mimeFallbacks: [String] = ["audio/mpeg", "audio/mp4", "audio/x-m4a"]
    private var fadeTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var crossfadeTriggeredForTrackID: String?

    private var originalQueue: [PlayableTrack] = []
    private(set) var isArtistRadioQueue: Bool = false
    private var artistRadioArtistName: String? = nil
    /// Desde dónde se empezó a reproducir (artista, álbum, playlist…). No cambia con cada canción.
    @Published private(set) var queueSourceName: String?
    /// Canciones agregadas por el autoplay (no son parte del álbum o playlist original).
    @Published private(set) var autoplayTrackIDs: Set<String> = []
    /// Punto donde retomar la canción cuando termine de cargar.
    private var pendingResume: (trackID: String, seconds: Double)?
    private let lastPositionDefaultsKey = "bm_last_position"
    var currentArtistOnly: String? { isArtistRadioQueue ? artistRadioArtistName : nil }
    private var isFetchingRadioRecommendations: Bool = false
    /// La cola se acabó mientras se precargaban canciones: avanzar apenas lleguen
    private var pendingAutoplayAdvance = false
    private var artistRadioTask: Task<Void, Never>? = nil
    private weak var userStore: UserStore?
    private var remoteConfigured = false
    private var artworkImage: UIImage? {
        didSet { Task { @MainActor [weak self] in self?.publishWidget() } }
    }
    private var artworkTrackID: String?

    private let lastTrackDefaultsKey = "bm.lastTrack.v1"
    private let lastQueueDefaultsKey = "bm.lastQueue.v1"
    private let lastIndexDefaultsKey = "bm.lastIndex.v1"
    private let lastVideoModeDefaultsKey = "bm.lastVideoMode.v1"
    private let lastShuffleDefaultsKey = "bm.lastShuffle.v1"
    private let lastRepeatModeDefaultsKey = "bm.lastRepeatMode.v1"

    private struct PersistedPlaybackState: Codable {
        let track: PlayableTrack
        let queue: [PlayableTrack]
        let originalQueue: [PlayableTrack]?
        let currentIndex: Int
        let isVideoModeActive: Bool
        let isShuffleEnabled: Bool
        let repeatModeRawValue: String
        var queueSourceName: String? = nil
        var artistRadioArtistName: String? = nil
        var autoplayTrackIDs: [String]? = nil
    }

    private final class SaveGenerationBox: @unchecked Sendable {
        var lastWritten: Int = 0
    }

    private let playbackStateSaveQueue = DispatchQueue(label: "com.babydollmusic.playback-state-save", qos: .utility)
    private var playbackSaveGeneration: Int = 0
    private let saveGenerationBox = SaveGenerationBox()

    private static var playbackStateFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("BabydollMusic", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("last_playback_state.json")
    }

    init() {
        configureAudioSession()
        configureAudioNotifications()
        configureRemoteCommands()
        attachTimeObserver()
        observeBuffering()
        updateAudioOutputRoute()
        observeSystemVolume()
        restoreLastPlaybackState()
    }

    private func savePlaybackPosition() {
        guard let id = currentTrack?.id, currentTime.isFinite else { return }
        UserDefaults.standard.set(["id": id, "t": currentTime] as [String: Any], forKey: lastPositionDefaultsKey)
    }

    private func saveLastPlaybackState() {
        guard let track = currentTrack else { return }
        UserDefaults.standard.set(isVideoModeActive, forKey: lastVideoModeDefaultsKey)
        UserDefaults.standard.set(isShuffleEnabled, forKey: lastShuffleDefaultsKey)
        UserDefaults.standard.set(repeatMode.rawValue, forKey: lastRepeatModeDefaultsKey)

        playbackSaveGeneration += 1
        let generation = playbackSaveGeneration
        let snapshot = PersistedPlaybackState(
            track: track,
            queue: queue,
            originalQueue: isShuffleEnabled ? originalQueue : nil,
            currentIndex: currentIndex,
            isVideoModeActive: isVideoModeActive,
            isShuffleEnabled: isShuffleEnabled,
            repeatModeRawValue: repeatMode.rawValue,
            queueSourceName: queueSourceName,
            artistRadioArtistName: isArtistRadioQueue ? artistRadioArtistName : nil,
            autoplayTrackIDs: Array(autoplayTrackIDs)
        )
        let fileURL = Self.playbackStateFileURL
        let genBox = saveGenerationBox
        playbackStateSaveQueue.async {
            // Al correr en una cola serial, `genBox.lastWritten` solo se lee/escribe aquí
            // sin acceder a estado @MainActor ni bloquear el hilo principal.
            guard generation >= genBox.lastWritten else { return }
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            genBox.lastWritten = generation
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func restoreLastPlaybackState() {
        let decoder = JSONDecoder()

        // Restaura shuffle y repetir guardados
        if UserDefaults.standard.object(forKey: lastShuffleDefaultsKey) != nil {
            isShuffleEnabled = UserDefaults.standard.bool(forKey: lastShuffleDefaultsKey)
        }
        if let rawRepeat = UserDefaults.standard.string(forKey: lastRepeatModeDefaultsKey),
           let savedRepeat = RepeatMode(rawValue: rawRepeat) {
            repeatMode = savedRepeat
        }

        // 1. Formato nuevo en Application Support (cola completa + originalQueue si shuffle)
        let fileURL = Self.playbackStateFileURL
        if let fileData = try? Data(contentsOf: fileURL),
           let state = try? decoder.decode(PersistedPlaybackState.self, from: fileData) {
            currentTrack = state.track
            duration = state.track.duration
            artworkTrackID = state.track.id
            isShuffleEnabled = state.isShuffleEnabled
            queueSourceName = state.queueSourceName
            artistRadioArtistName = state.artistRadioArtistName
            isArtistRadioQueue = state.artistRadioArtistName != nil
            autoplayTrackIDs = Set(state.autoplayTrackIDs ?? [])
            // Retoma donde se quedó (salvo que estuviera prácticamente terminada)
            if let saved = UserDefaults.standard.dictionary(forKey: lastPositionDefaultsKey),
               saved["id"] as? String == state.track.id,
               let seconds = saved["t"] as? Double,
               seconds > 1, state.track.duration <= 0 || seconds < state.track.duration - 3 {
                currentTime = seconds
            }
            if let mode = RepeatMode(rawValue: state.repeatModeRawValue) {
                repeatMode = mode
            }
            if state.track.isMusicVideo {
                isVideoModeActive = state.isVideoModeActive
                needsReload = true
            }

            let savedQueue = state.queue
            if !savedQueue.isEmpty {
                if savedQueue.indices.contains(state.currentIndex), savedQueue[state.currentIndex].id == state.track.id {
                    queue = savedQueue
                    currentIndex = state.currentIndex
                } else if let matchedIndex = savedQueue.firstIndex(where: { $0.id == state.track.id }) {
                    queue = savedQueue
                    currentIndex = matchedIndex
                } else {
                    var repaired = savedQueue
                    repaired.insert(state.track, at: 0)
                    queue = repaired
                    currentIndex = 0
                }
                resetQueueItemIDs()
                if state.isShuffleEnabled, let savedOriginal = state.originalQueue, !savedOriginal.isEmpty {
                    originalQueue = savedOriginal
                } else {
                    originalQueue = queue
                }
            } else {
                queue = [state.track]
                resetQueueItemIDs()
                originalQueue = [state.track]
                currentIndex = 0
            }
            return
        }

        // 2. Migración desde el formato anterior en UserDefaults
        guard let trackData = UserDefaults.standard.data(forKey: lastTrackDefaultsKey),
              let savedTrack = try? decoder.decode(PlayableTrack.self, from: trackData) else {
            return
        }
        currentTrack = savedTrack
        duration = savedTrack.duration
        artworkTrackID = savedTrack.id
        if savedTrack.isMusicVideo {
            if UserDefaults.standard.object(forKey: lastVideoModeDefaultsKey) != nil {
                isVideoModeActive = UserDefaults.standard.bool(forKey: lastVideoModeDefaultsKey)
            } else {
                isVideoModeActive = true
            }
            needsReload = true
        }

        if let queueData = UserDefaults.standard.data(forKey: lastQueueDefaultsKey),
           let savedQueue = try? decoder.decode([PlayableTrack].self, from: queueData),
           !savedQueue.isEmpty {
            let savedIndex = UserDefaults.standard.integer(forKey: lastIndexDefaultsKey)
            if savedQueue.indices.contains(savedIndex), savedQueue[savedIndex].id == savedTrack.id {
                queue = savedQueue
                resetQueueItemIDs()
                originalQueue = savedQueue
                currentIndex = savedIndex
            } else if let matchedIndex = savedQueue.firstIndex(where: { $0.id == savedTrack.id }) {
                queue = savedQueue
                resetQueueItemIDs()
                originalQueue = savedQueue
                currentIndex = matchedIndex
            } else {
                var repaired = savedQueue
                repaired.insert(savedTrack, at: 0)
                queue = repaired
                resetQueueItemIDs()
                originalQueue = repaired
                currentIndex = 0
            }
        } else {
            queue = [savedTrack]
            resetQueueItemIDs()
            originalQueue = [savedTrack]
            currentIndex = 0
        }
        // Migra al archivo nuevo inmediatamente
        saveLastPlaybackState()
    }

    private weak var catalogService: CatalogService?

    func configure(userStore: UserStore, catalogService: CatalogService? = nil) {
        self.userStore = userStore
        // Al cambiar "Portadas animadas" se republica la pantalla de bloqueo al momento
        artworkModeObserver = userStore.$animatedArtworkMode
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.lastAnimatedPreloadTrackID = nil
                    self?.updateNowPlayingInfo()
                }
            }
        if let catalogService {
            self.catalogService = catalogService
        }
    }

    func setPlaybackRate(_ rate: Float) {
        let clamped = max(0.5, min(2.0, (rate * 10).rounded() / 10))
        playbackRate = clamped
        if isPlaying {
            player.rate = clamped
            if isVideoModeActive {
                separateVideoPlayer?.rate = clamped
            }
        }
        updateNowPlayingInfo()
    }

    func setSleepTimer(minutes: Int) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerMinutes = minutes
        sleepTimerEndDate = nil

        guard minutes > 0 else { return }
        let targetDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerEndDate = targetDate
        let nanos = UInt64(minutes) * 60 * 1_000_000_000
        sleepTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard let self, !Task.isCancelled else { return }
            self.sleepTimerMinutes = 0
            self.sleepTimerEndDate = nil
            self.sleepTimerTask = nil
            if self.isPlaying {
                self.togglePlayPause()
            }
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
        } catch {
            // Audio session activation will retry on playback start.
        }
        setupBackgroundVideoObservers()
    }

    private func setupBackgroundVideoObservers() {
        if bgObserver == nil {
            bgObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    // Give automatic PiP a moment to activate before disabling the video track for background audio
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard self.isPlayingVideoTrack, !self.isPiPActive else { return }
                    if self.activeVideoPlayer === self.player {
                        self.setVideoTracksEnabled(false, on: self.player.currentItem)
                    } else if let vp = self.separateVideoPlayer {
                        vp.pause()
                    }
                    if self.isPlaying && self.player.timeControlStatus != .playing {
                        self.player.play()
                    }
                }
            }
        }
        if fgObserver == nil {
            fgObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.willEnterForegroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.syncPlaybackStateFromPlayer()
                    self.setVideoTracksEnabled(self.isVideoModeActive, on: self.player.currentItem)
                    if self.isPlaying && self.isVideoModeActive, let vp = self.separateVideoPlayer {
                        self.syncSeparateVideoPlayer(audioSeconds: self.exactPlaybackTime())
                        if vp.timeControlStatus == .paused {
                            vp.play()
                        }
                    }
                }
            }
        }
    }

    /// Keeps UI play/pause state in sync when iOS pauses AVPlayer externally (e.g. closing PiP or leaving the app).
    func syncPlaybackStateFromPlayer() {
        let actuallyPlaying = player.timeControlStatus == .playing
            || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            || player.rate > 0
        if isPlaying && !actuallyPlaying {
            isPlaying = false
            separateVideoPlayer?.pause()
            isBuffering = false
            updateNowPlayingInfo()
        } else if !isPlaying && player.timeControlStatus == .playing && player.rate > 0 {
            isPlaying = true
            updateNowPlayingInfo()
        }
    }

    func setVideoTracksEnabled(_ enabled: Bool, on item: AVPlayerItem?) {
        guard let item else { return }
        for track in item.tracks {
            if track.assetTrack?.mediaType == .video {
                track.isEnabled = enabled
            }
        }
    }

    private func attachTimeObserver() {
        if let timeObserver, let observedPlayer {
            observedPlayer.removeTimeObserver(timeObserver)
        }
        let target = player
        observedPlayer = target
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserver = target.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self, self.observedPlayer === target else { return }
                let secs = CMTimeGetSeconds(time)
                if secs.isFinite && secs >= 0 {
                    if let seekTarget = self.activeSeekTarget {
                        let age = Date().timeIntervalSinceReferenceDate - self.activeSeekStartedAt
                        let ready = target.currentItem?.status == .readyToPlay
                        if (ready && abs(secs - seekTarget) < 0.65) || age > 2.5 {
                            self.activeSeekTarget = nil
                            self.currentTime = secs
                        }
                    } else {
                        self.currentTime = secs
                    }
                }
                if let item = target.currentItem {
                    let d = CMTimeGetSeconds(item.duration)
                    if self.currentTrack?.code == "yt",
                       let authYT = self.authoritativeYTDuration, authYT > 0 {
                        if abs(self.duration - authYT) > 0.05 {
                            self.duration = authYT
                        }
                        if d.isFinite && d > authYT + 5.0 && !item.forwardPlaybackEndTime.isValid {
                            item.forwardPlaybackEndTime = CMTime(seconds: authYT + 0.5, preferredTimescale: 600)
                        }
                    } else {
                        let catalog = self.currentTrack?.duration ?? 0
                        if d.isFinite && d > 0 && abs(self.duration - d) > 0.05
                            && (catalog <= 0 || secs > self.duration + 1) {
                            self.duration = d
                        }
                    }
                }
                let now = Date().timeIntervalSinceReferenceDate
                if self.isPlaying && (now - self.lastNowPlayingSync) >= 5.0 {
                    self.updateNowPlayingElapsedOnly()
                    self.savePlaybackPosition()
                }
                if secs.isFinite && secs >= 0 {
                    self.updatePlayStats(currentSeconds: secs, nowUptime: ProcessInfo.processInfo.systemUptime)
                }
                if secs.isFinite && secs >= 0 {
                    self.syncSeparateVideoPlayer(audioSeconds: secs)
                }
                self.preloadWhenCurrentIsReady()
                self.checkAutoCrossfade()
            }
        }
    }

    /// Muestra el indicador de carga también si la red se corta a mitad de canción.
    private func observeBuffering() {
        controlStatusObservers = [playerA, playerB].map { deck in
            deck.observe(\.timeControlStatus, options: [.new]) { [weak self] deck, _ in
                Task { @MainActor [weak self] in
                    guard let self, deck === self.player else { return }
                    self.refreshBuffering()
                }
            }
        }
    }

    private func refreshBuffering() {
        let waiting = isPlaying && player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        if isBuffering != waiting { isBuffering = waiting }
    }

    /// Threshold matching standard music streaming apps (Apple Music / Spotify):
    /// - Unknown duration: 30s of real listening
    /// - Tracks < 60s: 50% of duration (minimum 5s if duration >= 5s)
    /// - Tracks >= 60s: 30s of real listening
    private func requiredPlayThreshold(for trackDuration: Double) -> Double {
        guard trackDuration.isFinite && trackDuration > 0 else { return 30.0 }
        if trackDuration < 60.0 {
            return max(min(5.0, trackDuration), trackDuration * 0.5)
        }
        return 30.0
    }

    private func resetPlayStatsTracker(for trackID: String) {
        trackedPlayTrackID = trackID
        playAccumulatedSeconds = 0
        playCountedForCurrentRun = false
        lastPlaySampleSeconds = nil
        lastPlaySampleUptime = nil
    }

    private func updatePlayStats(currentSeconds secs: Double, nowUptime: TimeInterval) {
        guard let track = currentTrack else { return }
        if trackedPlayTrackID != track.id {
            resetPlayStatsTracker(for: track.id)
        }
        guard !playCountedForCurrentRun else { return }
        guard isPlaying,
              player.timeControlStatus == .playing,
              activeSeekTarget == nil,
              !isBuffering else {
            // Break the sample chain while paused, buffering, or seeking so jumps never count.
            lastPlaySampleSeconds = nil
            lastPlaySampleUptime = nil
            return
        }

        if let prevSecs = lastPlaySampleSeconds, let prevUptime = lastPlaySampleUptime {
            let deltaPlay = secs - prevSecs
            let deltaWall = nowUptime - prevUptime
            // Only accumulate forward real-time listening (reject seeks/skips/stalls).
            if deltaPlay > 0 && deltaPlay <= 1.25 && deltaWall > 0 {
                playAccumulatedSeconds += min(deltaPlay, deltaWall + 0.15)
            }
        }
        lastPlaySampleSeconds = secs
        lastPlaySampleUptime = nowUptime

        let threshold = requiredPlayThreshold(for: max(duration, track.duration))
        if playAccumulatedSeconds >= threshold {
            playCountedForCurrentRun = true
            userStore?.recordPlay(for: track.id)
        }
    }

    private func checkAutoCrossfade() {
        guard let store = userStore,
              store.crossfadeEnabled,
              isPlaying,
              !isCrossfading,
              sleepTimerMinutes != -1,
              repeatMode != .one,
              let cur = currentTrack,
              !cur.isMusicVideo,
              crossfadeTriggeredForTrackID != cur.id else { return }

        guard player.currentItem?.status == .readyToPlay else { return }
        let cf = max(1.0, min(store.crossfadeDuration, 12.0))
        guard duration > cf + 2.0 else { return }
        let remaining = duration - currentTime
        guard remaining <= cf && remaining > 0.2 else { return }

        syncCurrentIndex()
        guard let nextIdx = nextAutoIndex(),
              queue.indices.contains(nextIdx),
              !queue[nextIdx].isMusicVideo else { return }

        // Solo se mezcla si la siguiente ya está descargada; si no, se reintenta en el próximo aviso
        guard preloadedNextTrackID == queue[nextIdx].id,
              let nextItem = preloadedNextItem,
              isBuffered(nextItem, seconds: cf + 2.0),
              let readyItem = takePreload(for: queue[nextIdx].id) else { return }

        crossfadeTriggeredForTrackID = cur.id
        startCrossfade(toIndex: nextIdx, item: readyItem, fadeSeconds: max(0.2, min(cf, remaining - 0.15)))
    }

    /// Ventana de caché: las 3 últimas que sonaron, la anterior de la cola y las 2 que siguen.
    private func refreshAudioCache() {
        guard let current = currentTrack else { return }
        recentTrackIDs.removeAll { $0 == current.id }
        recentTrackIDs.insert(current.id, at: 0)
        recentTrackIDs = Array(recentTrackIDs.prefix(8))
        var keep = Set(recentTrackIDs)
        for index in (currentIndex - 2)...(currentIndex + 3) where queue.indices.contains(index) {
            keep.insert(queue[index].id)
        }
        if let next = nextAutoIndex(), queue.indices.contains(next) {
            keep.insert(queue[next].id)
        }
        AudioCache.shared.trim(keeping: keep)
    }

    private func preloadWhenCurrentIsReady() {
        // Precargar en cuanto la actual esté lista (sin esperar 2 segundos)
        guard isPlaying,
              let item = player.currentItem,
              item.status == .readyToPlay else { return }
        preloadNextTrack()

        // Si la descarga va lenta y quedan < 40s, preparar streaming en paralelo para transición fluida
        if preloadedNextItem == nil, !isCrossfading, duration > 0, duration - currentTime < 40,
           let id = preloadedNextTrackID,
           let next = queue.first(where: { $0.id == id }), next.code != "yt", let url = next.streamURL {
            loadStandbyItem(url: url, mimeIndex: -1)
        }
    }

    private func isBuffered(_ item: AVPlayerItem, seconds: Double) -> Bool {
        guard item.status == .readyToPlay else { return false }
        if item.isPlaybackLikelyToKeepUp || item.isPlaybackBufferFull { return true }
        guard let range = item.loadedTimeRanges.first?.timeRangeValue else { return false }
        return CMTimeGetSeconds(range.duration) >= seconds
    }

    /// La siguiente canción se carga en el segundo reproductor (en pausa) para que se descargue de verdad.
    private func preloadNextTrack() {
        guard !isCrossfading else { return } // el segundo reproductor aún suena
        guard let nextIdx = nextAutoIndex(),
              queue.indices.contains(nextIdx) else {
            discardPreload()
            return
        }
        let nextTrack = queue[nextIdx]
        if nextTrack.code == "yt" {
            // Music videos must resolve fresh video streams instead of preloading audio-only .m4a cache.
            if nextTrack.isMusicVideo {
                discardPreload()
                preloadArtworkTask?.cancel()
                preloadArtworkTask = Task {
                    if let coverURL = nextTrack.coverURL ?? nextTrack.thumbURL {
                        _ = await ImageCache.shared.load(url: coverURL)
                    }
                }
                return
            }
            // Isolated YouTube Music preload so crossfade works seamlessly without touching Babydoll (R2)
            guard preloadedNextTrackID != nextTrack.id else { return }
            discardPreload()
            preloadedNextTrackID = nextTrack.id
            preloadedNextYTDuration = YouTubeMusicService.shared.cachedDuration(for: nextTrack.msgID)
                ?? (nextTrack.duration > 0 ? nextTrack.duration : nil)

            if let cachedLocal = AudioCache.shared.localURL(for: nextTrack.id), !isCrossfading {
                loadStandbyItem(url: cachedLocal, mimeIndex: -1)
                if preloadedNextYTDuration == nil {
                    let videoId = nextTrack.msgID
                    preloadDownloadTask = Task { @MainActor [weak self] in
                        let realDur = await YouTubeMusicService.shared.resolveDuration(videoId: videoId)
                        guard let self, !Task.isCancelled, self.preloadedNextTrackID == nextTrack.id else { return }
                        if let realDur, realDur.isFinite, realDur > 0 {
                            self.preloadedNextYTDuration = realDur
                        }
                    }
                }
            } else {
                let videoId = nextTrack.msgID
                let trackID = nextTrack.id
                preloadDownloadTask = Task { @MainActor [weak self] in
                    guard let stream = try? await YouTubeMusicService.shared.resolveStream(videoId: videoId),
                          let self, !Task.isCancelled, self.preloadedNextTrackID == trackID else { return }
                    if let d = stream.duration, d.isFinite, d > 0 {
                        self.preloadedNextYTDuration = d
                    }
                    guard self.preloadedNextItem == nil, !self.isCrossfading else { return }
                    self.loadStandbyYouTubeItem(
                        trackID: trackID,
                        remoteURL: stream.url,
                        headers: ["User-Agent": stream.userAgent],
                        mimeHint: stream.mimeType
                    )
                }
            }

            preloadArtworkTask?.cancel()
            let animMode = userStore?.animatedArtworkMode ?? .off
            preloadArtworkTask = Task {
                if let coverURL = nextTrack.coverURL ?? nextTrack.thumbURL {
                    _ = await ImageCache.shared.load(url: coverURL)
                }
                if animMode != .off {
                    _ = await AnimatedArtworkService.shared.resolveTallURL(
                        artist: nextTrack.artist,
                        album: nextTrack.collectionTitle,
                        track: nextTrack.title,
                        coverHint: (nextTrack.coverURL ?? nextTrack.thumbURL)?.absoluteString,
                        trackID: nextTrack.id
                    )
                }
            }
            return
        }

        guard let nextURL = nextTrack.streamURL else {
            discardPreload()
            return
        }
        guard preloadedNextTrackID != nextTrack.id else { return }
        discardPreload()
        preloadedNextTrackID = nextTrack.id

        // Si ya está en caché local, se monta al instante en standby (0 ms)
        if let cachedLocal = AudioCache.shared.localURL(for: nextTrack.id),
           !isCrossfading {
            loadStandbyItem(url: cachedLocal, mimeIndex: -1)
        }

        // Prefetch en paralelo: actual (si falta), siguiente (+1) y la que sigue (+2)
        var lookahead: [PlayableTrack] = []
        if queue.indices.contains(nextIdx + 1) { lookahead.append(queue[nextIdx + 1]) }
        if queue.indices.contains(nextIdx + 2) { lookahead.append(queue[nextIdx + 2]) }
        let currentRef = currentTrack
        preloadDownloadTask = Task { @MainActor [weak self] in
            // Guardar la actual en segundo plano para replays instantáneos
            if let currentRef,
               currentRef.code != "yt",
               AudioCache.shared.localURL(for: currentRef.id) == nil,
               let curURL = currentRef.streamURL {
                Task { _ = await AudioCache.shared.fetch(id: currentRef.id, url: curURL, highPriority: true) }
            }
            // Descargar siguiente (prioridad alta)
            let local = await AudioCache.shared.fetch(id: nextTrack.id, url: nextURL, highPriority: true)
            guard let self, !Task.isCancelled, self.preloadedNextTrackID == nextTrack.id else { return }
            if self.preloadedNextItem == nil, !self.isCrossfading {
                self.loadStandbyItem(url: local ?? nextURL, mimeIndex: -1)
            }
            // Descargar +2 y +3 en paralelo para saltos instantáneos
            for track in lookahead {
                guard !Task.isCancelled, let url = track.streamURL else { return }
                Task { _ = await AudioCache.shared.fetch(id: track.id, url: url, highPriority: false) }
            }
        }

        preloadArtworkTask?.cancel()
        let animMode = userStore?.animatedArtworkMode ?? .off
        preloadArtworkTask = Task {
            if let coverURL = nextTrack.coverURL ?? nextTrack.thumbURL {
                _ = await ImageCache.shared.load(url: coverURL)
            }
            if animMode != .off {
                _ = await AnimatedArtworkService.shared.resolveTallURL(
                    artist: nextTrack.artist,
                    album: nextTrack.collectionTitle,
                    track: nextTrack.title,
                    coverHint: (nextTrack.coverURL ?? nextTrack.thumbURL)?.absoluteString,
                    trackID: nextTrack.id
                )
            }
        }
    }

    private var shouldFetchContinuousRecommendations: Bool {
        guard repeatMode == .off else { return false }
        if isArtistRadioQueue { return true }
        return userStore?.autoplayEnabled ?? true
    }

    private func nextAutoIndex() -> Int? {
        if currentIndex + 1 < queue.count {
            return currentIndex + 1
        }
        if repeatMode == .all && queue.count > 1 {
            return 0
        }
        // When repeat is off and continuous autoplay/radio is active on YT tracks,
        // wait for fetched recommendations rather than looping back to index 0.
        if shouldFetchContinuousRecommendations, currentTrack != nil {
            return nil
        }
        return nil
    }

    private func loadStandbyItem(url: URL, mimeIndex: Int) {
        // Local: timing exacto (0 ms). Remoto: false para empezar a reproducir al primer byte sin escaneos HTTP lentos.
        var options: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: url.isFileURL]
        let trackID = preloadedNextTrackID
        let mime: String? = url.isFileURL ? nil : (mimeIndex >= 0 ? mimeFallbacks[mimeIndex] : trackID.flatMap { workingMime[$0] })
        if let mime {
            options[AVURLAssetOverrideMIMETypeKey] = mime
        }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: options))
        item.preferredPeakBitRate = 0 // calidad original sin límite
        item.preferredForwardBufferDuration = url.isFileURL ? 0 : 20.0
        EqualizerManager.shared.attachTap(to: item)
        preloadedNextItem = item
        standbyPlayer.pause()
        standbyPlayer.volume = 0
        standbyPlayer.replaceCurrentItem(with: item)

        preloadStatusObserver?.invalidate()
        preloadStatusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.preloadedNextItem === item else { return }
                if item.status == .readyToPlay, let trackID, let mime {
                    self.workingMime[trackID] = mime
                }
                guard item.status == .failed else { return }
                if url.isFileURL {
                    // Archivo dañado: se borra y se vuelve a pedir por internet
                    if let trackID {
                        AudioCache.shared.remove(trackID)
                        if let remote = self.queue.first(where: { $0.id == trackID })?.streamURL {
                            self.loadStandbyItem(url: remote, mimeIndex: -1)
                        }
                    }
                } else if mimeIndex + 1 < self.mimeFallbacks.count {
                    // Mismos reintentos por tipo de archivo que la canción actual
                    self.loadStandbyItem(url: url, mimeIndex: mimeIndex + 1)
                }
            }
        }
    }

    private func loadStandbyYouTubeItem(
        trackID: String,
        remoteURL: URL,
        headers: [String: String],
        mimeHint: String?
    ) {
        let loader = ProgressiveAudioLoader(
            trackID: trackID,
            remoteURL: remoteURL,
            cacheDirectory: AudioCache.shared.directory,
            headers: headers,
            mimeHint: mimeHint ?? workingMime[trackID]
        )
        let item = AVPlayerItem(asset: loader.makeAsset(fileExtension: "m4a"))
        item.preferredPeakBitRate = 0
        item.preferredForwardBufferDuration = 20.0
        EqualizerManager.shared.attachTap(to: item)
        preloadedNextItem = item
        standbyPlayer.pause()
        standbyPlayer.volume = 0
        standbyPlayer.replaceCurrentItem(with: item)

        preloadStatusObserver?.invalidate()
        preloadStatusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.preloadedNextItem === item else { return }
                if item.status == .readyToPlay,
                   let authYT = self.preloadedNextYTDuration, authYT > 0 {
                    let d = CMTimeGetSeconds(item.duration)
                    if d.isFinite && d > authYT + 5.0 {
                        item.forwardPlaybackEndTime = CMTime(seconds: authYT + 0.5, preferredTimescale: 600)
                    }
                }
            }
        }
    }

    /// Entrega la canción precargada (sigue en el segundo reproductor).
    private func takePreload(for trackID: String) -> AVPlayerItem? {
        guard preloadedNextTrackID == trackID,
              let item = preloadedNextItem,
              item.status != .failed,
              standbyPlayer.currentItem === item else { return nil }
        preloadStatusObserver?.invalidate()
        preloadStatusObserver = nil
        preloadedNextTrackID = nil
        preloadedNextItem = nil
        return item
    }

    private func discardPreload() {
        preloadDownloadTask?.cancel()
        preloadDownloadTask = nil
        preloadStatusObserver?.invalidate()
        preloadStatusObserver = nil
        if let item = preloadedNextItem, standbyPlayer.currentItem === item {
            standbyPlayer.replaceCurrentItem(with: nil)
        }
        preloadedNextTrackID = nil
        preloadedNextItem = nil
        preloadedNextYTDuration = nil
    }

    private func refreshPreload() {
        guard !isCrossfading else { return }
        discardPreload()
        preloadNextTrack()
    }

    private func cancelCrossfade() {
        fadeTask?.cancel()
        fadeTask = nil
        // Sin mezcla en curso, el segundo reproductor conserva la siguiente precargada
        if isCrossfading {
            isCrossfading = false
            standbyPlayer.pause()
            standbyPlayer.replaceCurrentItem(with: nil)
            standbyPlayer.volume = 0
        }
        player.volume = 1.0
    }

    private func startCrossfade(toIndex nextIdx: Int, item nextItem: AVPlayerItem, fadeSeconds: Double) {
        let outgoing = player
        let incoming = standbyPlayer
        let nextTrack = queue[nextIdx]

        isCrossfading = true
        incoming.volume = 0.0
        incoming.playImmediately(atRate: 1.0) // ya está en búfer: sin hueco

        // Switch logical active deck immediately so UI shows the incoming song smoothly
        activeIsA.toggle()
        if nextTrack.code == "yt" {
            let ytDur = preloadedNextYTDuration
                ?? YouTubeMusicService.shared.cachedDuration(for: nextTrack.msgID)
                ?? (nextTrack.duration > 0 ? nextTrack.duration : nil)
            authoritativeYTDuration = ytDur
            preloadedNextYTDuration = nil
            needsReload = false
            seekGeneration += 1
            activeSeekTarget = nil
            crossfadeTriggeredForTrackID = nil
            mimeRetryIndex = 0
            ytPlaybackRetryCount = 0
            playbackError = nil
            currentIndex = nextIdx
            currentTrack = nextTrack
            saveLastPlaybackState()
            currentTime = 0
            duration = ytDur ?? 0
            if let ytDur, ytDur > 0 {
                let d = CMTimeGetSeconds(nextItem.duration)
                if d.isFinite && d > ytDur + 5.0 {
                    nextItem.forwardPlaybackEndTime = CMTime(seconds: ytDur + 0.5, preferredTimescale: 600)
                }
            }
        } else {
            authoritativeYTDuration = nil
            preloadedNextYTDuration = nil
            needsReload = false
            seekGeneration += 1
            activeSeekTarget = nil
            crossfadeTriggeredForTrackID = nil
            mimeRetryIndex = 0
            ytPlaybackRetryCount = 0
            playbackError = nil
            currentIndex = nextIdx
            currentTrack = nextTrack
            saveLastPlaybackState()
            currentTime = 0
            duration = nextTrack.duration
        }
        isBuffering = false
        artworkImage = nil
        artworkTrackID = nextTrack.id
        refreshAudioCache()

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        itemStatusObserver?.invalidate()
        attachItemObservers(for: nextItem)
        attachTimeObserver()
        resetPlayStatsTracker(for: nextTrack.id)
        loadArtwork(for: nextTrack)
        updateNowPlayingInfo()

        fadeTask?.cancel()
        fadeTask = Task { @MainActor [weak self] in
            // Se mide el tiempo real: contar pasos alargaba la mezcla y la canción saliente se cortaba
            var elapsed = 0.0
            var last = ProcessInfo.processInfo.systemUptime
            while elapsed < fadeSeconds {
                try? await Task.sleep(nanoseconds: 30_000_000)
                if Task.isCancelled { return }
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if self.isPlaying { elapsed += now - last }
                last = now
                let t = Float(min(1.0, elapsed / fadeSeconds))
                // Crossfade de potencia constante (X real): ambas se cruzan sin bajar el volumen en el centro
                let angle = Double(t) * (.pi / 2.0)
                incoming.volume = Float(sin(angle))
                outgoing.volume = Float(cos(angle))
            }
            guard let self, !Task.isCancelled else { return }
            outgoing.pause()
            outgoing.replaceCurrentItem(with: nil)
            outgoing.volume = 0.0
            incoming.volume = 1.0
            self.isCrossfading = false
            self.fadeTask = nil
        }
    }

    /// `source`: nombre que muestra la cola. `artistOnly`: el autoplay solo agrega canciones de ese artista.
    func play(track: PlayableTrack, in list: [PlayableTrack]? = nil, startShuffled: Bool = false,
              source: String? = nil, artistOnly: String? = nil) {
        artistRadioTask?.cancel()
        artistRadioTask = nil
        isArtistRadioQueue = artistOnly != nil
        artistRadioArtistName = artistOnly
        queueSourceName = artistOnly ?? source
        autoplayTrackIDs = []
        isFetchingRadioRecommendations = false

        let baseList = (list?.isEmpty == false ? list! : [track])
        originalQueue = baseList

        if startShuffled {
            isShuffleEnabled = true
            let filtered = userStore?.filterForShuffle(baseList) ?? baseList
            var shuffled = filtered.filter { $0.id != track.id }.shuffled()
            shuffled.insert(track, at: 0)
            queue = shuffled
            resetQueueItemIDs()
            currentIndex = 0
        } else {
            isShuffleEnabled = false
            if let found = baseList.firstIndex(where: { $0.id == track.id }) {
                queue = baseList
                resetQueueItemIDs()
                currentIndex = found
            } else {
                var next = baseList
                next.insert(track, at: 0)
                queue = next
                resetQueueItemIDs()
                currentIndex = 0
            }
        }

        loadAndPlayCurrent()
    }

    func playShuffled(list: [PlayableTrack], applyShuffleFilter: Bool = true,
                      source: String? = nil, artistOnly: String? = nil) {
        guard !list.isEmpty else { return }
        artistRadioTask?.cancel()
        artistRadioTask = nil
        isArtistRadioQueue = artistOnly != nil
        artistRadioArtistName = artistOnly
        queueSourceName = artistOnly ?? source
        autoplayTrackIDs = []
        isFetchingRadioRecommendations = false

        originalQueue = list
        isShuffleEnabled = true
        let filtered = applyShuffleFilter ? (userStore?.filterForShuffle(list) ?? list) : list
        queue = filtered.shuffled()
        resetQueueItemIDs()
        currentIndex = 0
        loadAndPlayCurrent()
    }

    private func syncCurrentIndex() {
        guard let curID = currentTrack?.id else { return }
        if queue.indices.contains(currentIndex), queue[currentIndex].id == curID {
            return
        }
        if let found = queue.firstIndex(where: { $0.id == curID }) {
            currentIndex = found
        } else if let cur = currentTrack {
            queueItemIDs.insert(UUID(), at: 0)
            queue.insert(cur, at: 0)
            currentIndex = 0
        }
    }


    /// Starts playing the displayed artist top songs first, then continuously queues
    /// more songs and recommendations from the artist instead of looping the same list.
    func playArtistRadio(tracks: [PlayableTrack], artistName: String) {
        let normalizedTarget = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let artistOnly = tracks.filter {
            let a = $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return normalizedTarget.isEmpty || a.contains(normalizedTarget) || normalizedTarget.contains(a)
        }
        let pool = artistOnly.isEmpty ? tracks : artistOnly
        let shuffled = pool.shuffled()
        guard let first = shuffled.first else { return }
        artistRadioTask?.cancel()
        artistRadioTask = nil
        isArtistRadioQueue = true
        artistRadioArtistName = artistName
        queueSourceName = artistName
        autoplayTrackIDs = []
        isFetchingRadioRecommendations = false

        originalQueue = shuffled
        isShuffleEnabled = false
        queue = shuffled
        resetQueueItemIDs()
        currentIndex = 0
        loadAndPlayCurrent()
        fetchAndAppendArtistRadioIfNeeded(seedTrack: first, playNextImmediately: false)
    }

    /// Mantiene canciones de reproducción automática listas al final de la cola, como Apple Music.
    func ensureAutoplayAhead() {
        guard !queue.isEmpty, shouldFetchContinuousRecommendations else { return }
        let upcoming = queue.dropFirst(currentIndex + 1)
        let ready = isArtistRadioQueue
            ? upcoming.count
            : upcoming.filter { autoplayTrackIDs.contains($0.id) }.count
        if ready < 5 {
            fetchAndAppendArtistRadioIfNeeded(seedTrack: queue.last)
        }
    }

    /// Al tocar ∞ o repetir: carga las canciones automáticas o quita las que estaban en espera.
    func autoplaySettingChanged() {
        if shouldFetchContinuousRecommendations {
            ensureAutoplayAhead()
            return
        }
        artistRadioTask?.cancel()
        isFetchingRadioRecommendations = false
        pendingAutoplayAdvance = false
        syncCurrentIndex()
        var removed = Set<String>()
        for index in queue.indices.reversed() where index > currentIndex && autoplayTrackIDs.contains(queue[index].id) {
            removed.insert(queue[index].id)
            queue.remove(at: index)
            if queueItemIDs.indices.contains(index) { queueItemIDs.remove(at: index) }
        }
        guard !removed.isEmpty else { return }
        originalQueue.removeAll { removed.contains($0.id) }
        autoplayTrackIDs.subtract(removed)
        saveLastPlaybackState()
        refreshPreload()
    }

    private func pickLocalAutoplayTracks(seed: PlayableTrack, excluding: Set<String>, count: Int = 10) -> [PlayableTrack] {
        guard let catalog = catalogService else { return [] }
        let pool = catalog.allTracks.filter { cand in
            cand.code != "yt" &&
            !excluding.contains(cand.id) &&
            !(userStore?.isTrackNotRecommended(cand) ?? false)
        }
        guard !pool.isEmpty else { return [] }
        return RecommendationEngine.shared.rankCandidates(
            pool,
            seed: seed,
            userStore: userStore,
            limit: count,
            enforceDiversity: true,
            maxPerArtistInWindow: 2,
            windowSize: 6
        )
    }

    private func fetchAndAppendArtistRadioIfNeeded(seedTrack: PlayableTrack? = nil, playNextImmediately: Bool = false) {
        guard shouldFetchContinuousRecommendations else { return }
        if isFetchingRadioRecommendations {
            if playNextImmediately { pendingAutoplayAdvance = true }
            return
        }
        let seed = seedTrack ?? currentTrack ?? queue.last
        guard let seed else { return }

        // Autoplay local para Babydoll
        if seed.code != "yt" {
            var excluded = Set(queue.map(\.id))
            excluded.formUnion(recentTrackIDs)
            var localNext = pickLocalAutoplayTracks(seed: seed, excluding: excluded, count: isArtistRadioQueue ? 200 : 10)
            if isArtistRadioQueue, let name = artistRadioArtistName?.lowercased() {
                localNext = Array(localNext.filter { $0.artist.lowercased().contains(name) }.prefix(10))
            }
            guard !localNext.isEmpty else { return }
            queueItemIDs.append(contentsOf: localNext.map { _ in UUID() })
            queue.append(contentsOf: localNext)
            if !isArtistRadioQueue { autoplayTrackIDs.formUnion(localNext.map(\.id)) }
            if !isShuffleEnabled {
                originalQueue.append(contentsOf: localNext)
            }
            saveLastPlaybackState()
            refreshPreload()
            if playNextImmediately && currentIndex + 1 < queue.count {
                currentIndex += 1
                loadAndPlayCurrent()
            }
            return
        }
        let artistName = isArtistRadioQueue ? artistRadioArtistName : seed.artist
        let excluded = Set(queue.map(\.id))
        let expectedArtistRadio = isArtistRadioQueue
        let allowVideos = seed.isMusicVideo || (currentTrack?.isMusicVideo == true)

        isFetchingRadioRecommendations = true
        artistRadioTask?.cancel()
        artistRadioTask = Task { @MainActor [weak self] in
            let fetched = await YouTubeMusicService.shared.fetchRadioTracks(
                seedTrack: seed,
                excludingIDs: excluded,
                artistName: artistName,
                allowVideos: allowVideos
            )
            guard let self else { return }
            self.isFetchingRadioRecommendations = false
            let playNextImmediately = playNextImmediately || self.pendingAutoplayAdvance
            self.pendingAutoplayAdvance = false
            guard !Task.isCancelled,
                  self.shouldFetchContinuousRecommendations,
                  self.isArtistRadioQueue == expectedArtistRadio else { return }

            let currentIDs = Set(self.queue.map(\.id))
            let normalizedTarget = (artistName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let filteredTracks = fetched.filter { candidate in
                guard !currentIDs.contains(candidate.id) else { return false }
                guard allowVideos || !candidate.isMusicVideo else { return false }
                guard !(self.userStore?.isTrackNotRecommended(candidate) ?? false) else { return false }
                if expectedArtistRadio && !normalizedTarget.isEmpty {
                    let candArtist = candidate.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return candArtist.contains(normalizedTarget) || normalizedTarget.contains(candArtist)
                }
                return true
            }
            let newTracks: [PlayableTrack] = expectedArtistRadio
                ? filteredTracks
                : RecommendationEngine.shared.rankCandidates(
                    filteredTracks,
                    seed: seed,
                    userStore: self.userStore,
                    enforceDiversity: true,
                    maxPerArtistInWindow: 2,
                    windowSize: 6
                )
            if !newTracks.isEmpty {
                self.queueItemIDs.append(contentsOf: newTracks.map { _ in UUID() })
                self.queue.append(contentsOf: newTracks)
                if !expectedArtistRadio { self.autoplayTrackIDs.formUnion(newTracks.map(\.id)) }
                if !self.isShuffleEnabled {
                    self.originalQueue.append(contentsOf: newTracks)
                }
                self.saveLastPlaybackState()
                self.refreshPreload()
                if playNextImmediately && self.currentIndex + 1 < self.queue.count {
                    self.currentIndex += 1
                    self.loadAndPlayCurrent()
                }
            } else if playNextImmediately {
                if self.repeatMode == .all && self.queue.count > 1 {
                    self.currentIndex = 0
                    self.loadAndPlayCurrent()
                } else {
                    self.isPlaying = false
                    self.seek(to: 0)
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    /// Inserta una canción del Historial justo después de la actual y salta a ella conservando el resto de la cola.
    func playFromHistory(_ track: PlayableTrack) {
        if queue.isEmpty {
            play(track: track, in: [track])
            return
        }
        syncCurrentIndex()
        let insertIndex = min(currentIndex + 1, queue.count)
        queueItemIDs.insert(UUID(), at: min(insertIndex, queueItemIDs.count))
        var updatedQueue = queue
        updatedQueue.insert(track, at: insertIndex)
        queue = updatedQueue

        if !isShuffleEnabled {
            originalQueue = queue
        } else if let curID = currentTrack?.id, let origIdx = originalQueue.firstIndex(where: { $0.id == curID }) {
            originalQueue.insert(track, at: min(origIdx + 1, originalQueue.count))
        } else {
            originalQueue.append(track)
        }
        currentIndex = insertIndex
        loadAndPlayCurrent()
    }

    func playNextInQueue(_ track: PlayableTrack) {
        autoplayTrackIDs.remove(track.id)
        if queue.isEmpty {
            play(track: track, in: [track])
            return
        }
        syncCurrentIndex()
        let insertIndex = min(currentIndex + 1, queue.count)
        queueItemIDs.insert(UUID(), at: min(insertIndex, queueItemIDs.count))
        queue.insert(track, at: insertIndex)
        if !isShuffleEnabled {
            originalQueue = queue
        } else if let curID = currentTrack?.id, let origIdx = originalQueue.firstIndex(where: { $0.id == curID }) {
            originalQueue.insert(track, at: min(origIdx + 1, originalQueue.count))
        } else {
            originalQueue.append(track)
        }
        saveLastPlaybackState()
        refreshPreload()
    }

    func appendToQueue(_ track: PlayableTrack) {
        autoplayTrackIDs.remove(track.id)
        if queue.isEmpty {
            play(track: track, in: [track])
            return
        }
        let insertIndex = queue.indices.first {
            $0 > currentIndex && autoplayTrackIDs.contains(queue[$0].id)
        } ?? queue.count
        queueItemIDs.insert(UUID(), at: min(insertIndex, queueItemIDs.count))
        queue.insert(track, at: insertIndex)
        if !isShuffleEnabled {
            originalQueue = queue
        } else {
            originalQueue.append(track)
        }
        saveLastPlaybackState()
        refreshPreload()
    }

    func removeFromQueue(at offsets: IndexSet) {
        syncCurrentIndex()
        for index in offsets.sorted(by: >) {
            guard queue.indices.contains(index) else { continue }
            if index == currentIndex { continue }
            if queueItemIDs.indices.contains(index) {
                queueItemIDs.remove(at: index)
            }
            let removed = queue.remove(at: index)
            if index < currentIndex { currentIndex -= 1 }
            if !isShuffleEnabled {
                originalQueue = queue
            } else if let origIdx = originalQueue.firstIndex(where: { $0.id == removed.id }) {
                originalQueue.remove(at: origIdx)
            }
        }
        syncCurrentIndex()
        saveLastPlaybackState()
    }

    func removeQueueItem(at index: Int) {
        syncCurrentIndex()
        guard queue.indices.contains(index), index != currentIndex else { return }
        if queueItemIDs.indices.contains(index) {
            queueItemIDs.remove(at: index)
        }
        let removed = queue.remove(at: index)
        if index < currentIndex {
            currentIndex -= 1
        }
        if !isShuffleEnabled {
            originalQueue = queue
        } else if let origIdx = originalQueue.firstIndex(where: { $0.id == removed.id }) {
            originalQueue.remove(at: origIdx)
        }
        syncCurrentIndex()
        saveLastPlaybackState()
        refreshPreload()
    }

    func moveQueueItem(from source: Int, to destination: Int) {
        syncCurrentIndex()
        guard queue.indices.contains(source),
              queue.indices.contains(destination),
              source != destination else { return }
        if queueItemIDs.indices.contains(source), destination <= queueItemIDs.count {
            let movedID = queueItemIDs.remove(at: source)
            queueItemIDs.insert(movedID, at: min(destination, queueItemIDs.count))
        }
        var updatedQueue = queue
        let item = updatedQueue.remove(at: source)
        updatedQueue.insert(item, at: destination)
        queue = updatedQueue
        if source == currentIndex {
            currentIndex = destination
        } else if source < currentIndex && destination >= currentIndex {
            currentIndex -= 1
        } else if source > currentIndex && destination <= currentIndex {
            currentIndex += 1
        }
        if !isShuffleEnabled {
            originalQueue = queue
        }
        syncCurrentIndex()
        saveLastPlaybackState()
        refreshPreload()
    }

    func clearUpcomingQueue() {
        syncCurrentIndex()
        guard currentIndex + 1 < queue.count else { return }
        let removeRange = (currentIndex + 1)..<queue.count
        if queueItemIDs.count >= queue.count {
            queueItemIDs.removeSubrange(removeRange)
        }
        queue.removeSubrange(removeRange)
        if !isShuffleEnabled {
            originalQueue = queue
        }
        saveLastPlaybackState()
        refreshPreload()
    }

    /// Elimina las canciones ya reproducidas de `queue` (0..<currentIndex) sin reiniciar la reproducción actual.
    func clearHistory() {
        syncCurrentIndex()
        guard currentIndex > 0, currentIndex < queue.count else { return }
        let dropCount = currentIndex
        if queueItemIDs.count >= dropCount {
            queueItemIDs.removeSubrange(0..<dropCount)
        }
        queue.removeSubrange(0..<dropCount)
        currentIndex = 0
        if !isShuffleEnabled {
            originalQueue = queue
        } else if let curID = currentTrack?.id,
                  let origIdx = originalQueue.firstIndex(where: { $0.id == curID }),
                  origIdx > 0 {
            originalQueue.removeSubrange(0..<origIdx)
        }
        saveLastPlaybackState()
    }

    func jumpToQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        loadAndPlayCurrent()
    }

    func togglePlayPause() {
        guard currentTrack != nil else { return }
        if isPlaying {
            player.pause()
            separateVideoPlayer?.pause()
            if isCrossfading { standbyPlayer.pause() }
            isPlaying = false
            updateNowPlayingInfo()
        } else {
            if player.currentItem == nil || needsReload || player.currentItem?.status == .failed {
                // Conserva la posición elegida antes de darle play
                let resumeAt = currentTime
                syncCurrentIndex()
                // Un reintento tras un error no cuenta como otra reproducción
                let isRetry = needsReload || player.currentItem?.status == .failed
                if resumeAt > 0.5, let id = currentTrack?.id {
                    pendingResume = (id, resumeAt)
                }
                loadAndPlayCurrent(recordPlay: !isRetry)
                // Si todavía está resolviendo el audio, la barra se mantiene en su sitio
                if pendingResume != nil { currentTime = resumeAt }
                return
            }
            configureAudioSession()
            if currentTime >= duration && duration > 0 {
                seek(to: 0)
            }
            player.play()
            player.rate = playbackRate
            if isVideoModeActive { separateVideoPlayer?.rate = playbackRate }
            if isCrossfading { standbyPlayer.play() }
            isPlaying = true
            updateNowPlayingInfo()
        }
    }

    func nextTrack(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }
        syncCurrentIndex()
        if let departing = currentTrack, !( !userInitiated && repeatMode == .one ) {
            let safeDur = max(duration, departing.duration)
            let realListened = max(0, playAccumulatedSeconds)
            RecommendationEngine.shared.recordTransition(
                track: departing,
                listenedSeconds: currentTime,
                duration: duration,
                userInitiated: userInitiated
            )
            ListeningHistoryStore.shared.recordPlayback(
                track: departing,
                msPlayed: Int(realListened * 1000.0),
                trackDurationMs: Int(max(0, safeDur) * 1000.0),
                userSkipped: userInitiated && realListened < requiredPlayThreshold(for: safeDur)
            )
        }
        if !userInitiated && repeatMode == .one {
            if let track = currentTrack {
                resetPlayStatsTracker(for: track.id)
            }
            seek(to: 0)
            player.play()
            player.rate = playbackRate
            if isVideoModeActive { separateVideoPlayer?.rate = playbackRate }
            isPlaying = true
            return
        }
        if currentIndex + 1 < queue.count {
            currentIndex += 1
            loadAndPlayCurrent()
        } else if repeatMode == .all {
            currentIndex = 0
            loadAndPlayCurrent()
        } else if shouldFetchContinuousRecommendations && currentTrack?.code == "yt" {
            fetchAndAppendArtistRadioIfNeeded(seedTrack: currentTrack, playNextImmediately: true)
        } else if userInitiated && queue.count > 1 {
            currentIndex = 0
            loadAndPlayCurrent()
        } else {
            player.pause()
            separateVideoPlayer?.pause()
            isPlaying = false
            seek(to: 0)
            updateNowPlayingInfo()
        }
    }

    func previousTrack() {
        guard !queue.isEmpty else { return }
        syncCurrentIndex()
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
            loadAndPlayCurrent()
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            loadAndPlayCurrent()
        } else {
            seek(to: 0)
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        pendingResume = nil
        defer { savePlaybackPosition() }
        cancelCrossfade()
        crossfadeTriggeredForTrackID = nil
        let itemDur = player.currentItem.map { CMTimeGetSeconds($0.duration) } ?? 0
        let effectiveDuration = duration > 0 ? duration : (itemDur.isFinite && itemDur > 0 ? itemDur : 0)
        let clamped = max(0, effectiveDuration > 0 ? min(seconds, effectiveDuration) : seconds)
        guard player.currentItem != nil else {
            activeSeekTarget = nil
            currentTime = clamped
            updateNowPlayingInfo()
            return
        }
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        seekGeneration += 1
        let gen = seekGeneration
        activeSeekTarget = clamped
        activeSeekStartedAt = Date().timeIntervalSinceReferenceDate
        currentTime = clamped
        updateNowPlayingInfo()
        let isReady = player.currentItem?.status == .readyToPlay
        let tol: CMTime = isReady ? .zero : CMTime(seconds: 0.25, preferredTimescale: 600)
        if let vp = separateVideoPlayer {
            vp.seek(to: target, toleranceBefore: CMTime(seconds: 0.25, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.25, preferredTimescale: 600))
        }
        player.seek(to: target, toleranceBefore: tol, toleranceAfter: tol) { [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.seekGeneration == gen else { return }
                if finished {
                    let actual = CMTimeGetSeconds(self.player.currentTime())
                    let settled = (actual.isFinite && actual >= 0 && abs(actual - clamped) < 1.0) ? actual : clamped
                    self.activeSeekTarget = nil
                    self.currentTime = settled
                    self.updateNowPlayingInfo()
                } else {
                    // No borrar activeSeekTarget si fue cancelado por otro seek más nuevo;
                    // seekGeneration ya protege contra callbacks viejos.
                    self.activeSeekTarget = nil
                }
            }
        }
    }

    func toggleShuffle() {
        guard !queue.isEmpty else {
            isShuffleEnabled.toggle()
            return
        }
        isShuffleEnabled.toggle()
        guard let current = currentTrack else { return }
        syncCurrentIndex()

        if isShuffleEnabled {
            // Conserva el historial y la canción actual (0...currentIndex) con sus mismos UUIDs
            let prefixEnd = min(currentIndex + 1, queue.count)
            let prefixTracks = Array(queue[0..<prefixEnd])
            let prefixIDs = (0..<prefixEnd).map { idx in
                queueItemIDs.indices.contains(idx) ? queueItemIDs[idx] : UUID()
            }

            // Mezcla únicamente lo que viene después, manteniendo el filtro y los UUIDs existentes
            let upcomingPairs: [(track: PlayableTrack, id: UUID)] = (prefixEnd..<queue.count).map { idx in
                let uid = queueItemIDs.indices.contains(idx) ? queueItemIDs[idx] : UUID()
                return (queue[idx], uid)
            }
            var idPool: [String: [UUID]] = [:]
            for pair in upcomingPairs {
                idPool[pair.track.id, default: []].append(pair.id)
            }
            let upcomingTracks = upcomingPairs.map(\.track)
            let filteredUpcoming = userStore?.filterForShuffle(upcomingTracks) ?? upcomingTracks
            let shuffledTracks = filteredUpcoming.filter { !autoplayTrackIDs.contains($0.id) }.shuffled()
                + filteredUpcoming.filter { autoplayTrackIDs.contains($0.id) }
            let shuffledIDs: [UUID] = shuffledTracks.map { t in
                if var bucket = idPool[t.id], !bucket.isEmpty {
                    let reused = bucket.removeFirst()
                    idPool[t.id] = bucket
                    return reused
                }
                return UUID()
            }

            queueItemIDs = prefixIDs + shuffledIDs
            queue = prefixTracks + shuffledTracks
            currentIndex = max(0, prefixEnd - 1)
        } else {
            // Reutiliza los UUIDs de las canciones que ya estaban en `queue`
            var existingIDPool: [String: [UUID]] = [:]
            for idx in queue.indices {
                let uid = queueItemIDs.indices.contains(idx) ? queueItemIDs[idx] : UUID()
                existingIDPool[queue[idx].id, default: []].append(uid)
            }
            let base = originalQueue.isEmpty ? queue : originalQueue
            let targetQueue: [PlayableTrack]
            let targetIndex: Int
            if let found = base.firstIndex(where: { $0.id == current.id }) {
                targetQueue = base
                targetIndex = found
            } else {
                var next = base
                next.insert(current, at: 0)
                targetQueue = next
                targetIndex = 0
            }
            queueItemIDs = targetQueue.map { t in
                if var bucket = existingIDPool[t.id], !bucket.isEmpty {
                    let reused = bucket.removeFirst()
                    existingIDPool[t.id] = bucket
                    return reused
                }
                return UUID()
            }
            queue = targetQueue
            currentIndex = targetIndex
        }
        saveLastPlaybackState()
        refreshPreload()
        ensureAutoplayAhead()
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        saveLastPlaybackState()
        refreshPreload()
        autoplaySettingChanged()
    }

    private func loadAndPlayCurrent(recordPlay: Bool = true) {
        guard queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]

        ytResolveTask?.cancel()
        ytResolveTask = nil
        authoritativeYTDuration = nil
        cancelCrossfade()
        seekGeneration += 1
        activeSeekTarget = nil
        crossfadeTriggeredForTrackID = nil
        mimeRetryIndex = 0
        ytPlaybackRetryCount = 0
        playbackError = nil
        lastVideoDiagnosticNote = nil
        currentTrack = track
        currentTime = 0
        if pendingResume?.trackID != track.id {
            pendingResume = nil
            savePlaybackPosition()
        }
        duration = track.duration
        isBuffering = true
        artworkImage = nil
        artworkTrackID = track.id
        saveLastPlaybackState()
        refreshAudioCache()

        pendingAutoplayAdvance = false
        ensureAutoplayAhead()

        if track.code == "yt" {
            // Check local Apple Music–style offline download first (supports both .m4a audio and .mp4 video)
            if let offlineURL = YouTubeDirectDownloader.shared.localFileURL(for: track.id) {
                let isVideoFile = offlineURL.pathExtension.lowercased() == "mp4"
                if let coverURL = YouTubeDirectDownloader.shared.localCoverURL(for: track.id),
                   let localImg = UIImage(contentsOfFile: coverURL.path) {
                    artworkImage = localImg
                    artworkTrackID = track.id
                }
                teardownSeparateVideoPlayer()
                updateNowPlayingInfo()
                startItem(
                    url: offlineURL,
                    mimeOverride: nil,
                    recordPlay: recordPlay,
                    track: track,
                    mimeHint: nil,
                    isMuxedVideo: isVideoFile
                )
                return
            }
            // Isolated YouTube Music path (InnerTube VISIONOS stream)
            let knownYTDuration = YouTubeMusicService.shared.cachedDuration(for: track.msgID)
                ?? (track.duration > 0 ? track.duration : nil)
            if let knownYTDuration {
                authoritativeYTDuration = knownYTDuration
                duration = knownYTDuration
            }
            if !track.isMusicVideo, let cached = AudioCache.shared.localURL(for: track.id) {
                startItem(url: cached, mimeOverride: nil, recordPlay: recordPlay, track: track)
                if knownYTDuration == nil {
                    let expectedID = track.id
                    let videoId = track.msgID
                    ytResolveTask = Task { @MainActor [weak self] in
                        let realDur = await YouTubeMusicService.shared.resolveDuration(videoId: videoId)
                        guard let self, !Task.isCancelled, self.currentTrack?.id == expectedID,
                              let realDur, realDur.isFinite, realDur > 0 else { return }
                        self.authoritativeYTDuration = realDur
                        self.duration = realDur
                        if let item = self.player.currentItem {
                            let d = CMTimeGetSeconds(item.duration)
                            if d.isFinite && d > realDur + 5.0 {
                                item.forwardPlaybackEndTime = CMTime(seconds: realDur + 0.5, preferredTimescale: 600)
                            }
                        }
                        self.updateNowPlayingInfo()
                    }
                }
                return
            }
            updateNowPlayingInfo()
            loadArtwork(for: track)
            let expectedID = track.id
            ytResolveTask = Task { @MainActor [weak self] in
                do {
                    let stream = try await YouTubeMusicService.shared.resolveStream(videoId: track.msgID)
                    guard let self, !Task.isCancelled, self.currentTrack?.id == expectedID else { return }
                    if let resolvedDur = stream.duration, resolvedDur.isFinite, resolvedDur > 0 {
                        self.authoritativeYTDuration = resolvedDur
                        self.duration = resolvedDur
                    }
                    self.lastVideoDiagnosticNote = stream.videoResolutionNote
                    if track.isMusicVideo, let videoURL = stream.muxedVideoURL {
                        self.teardownSeparateVideoPlayer()
                        self.startItem(
                            url: videoURL,
                            mimeOverride: nil,
                            recordPlay: recordPlay,
                            track: track,
                            httpHeaders: ["User-Agent": stream.muxedVideoUserAgent ?? stream.userAgent],
                            mimeHint: "video/mp4",
                            isMuxedVideo: true
                        )
                    } else if track.isMusicVideo, let videoOnlyURL = stream.videoOnlyURL {
                        self.startItem(
                            url: stream.url,
                            mimeOverride: nil,
                            recordPlay: recordPlay,
                            track: track,
                            httpHeaders: ["User-Agent": stream.userAgent],
                            mimeHint: stream.mimeType,
                            isMuxedVideo: false,
                            keepSeparateVideo: true
                        )
                        self.startSeparateVideoPlayer(
                            url: videoOnlyURL,
                            userAgent: stream.muxedVideoUserAgent ?? stream.userAgent
                        )
                    } else {
                        self.teardownSeparateVideoPlayer()
                        self.startItem(
                            url: stream.url,
                            mimeOverride: nil,
                            recordPlay: recordPlay,
                            track: track,
                            httpHeaders: ["User-Agent": stream.userAgent],
                            mimeHint: stream.mimeType,
                            isMuxedVideo: false
                        )
                    }
                } catch {
                    guard let self, !Task.isCancelled, self.currentTrack?.id == expectedID else { return }
                    self.isBuffering = false
                    self.isPlaying = false
                    self.needsReload = true
                    self.playbackError = error.localizedDescription
                    self.updateNowPlayingInfo()
                }
            }
            return
        }

        if let offlineURL = YouTubeDirectDownloader.shared.localFileURL(for: track.id) {
            let isVideoFile = offlineURL.pathExtension.lowercased() == "mp4"
            if let coverURL = YouTubeDirectDownloader.shared.localCoverURL(for: track.id),
               let localImg = UIImage(contentsOfFile: coverURL.path) {
                artworkImage = localImg
                artworkTrackID = track.id
            }
            teardownSeparateVideoPlayer()
            updateNowPlayingInfo()
            startItem(
                url: offlineURL,
                mimeOverride: nil,
                recordPlay: recordPlay,
                track: track,
                mimeHint: nil,
                isMuxedVideo: isVideoFile
            )
            return
        }
        guard let streamURL = track.streamURL else {
            playbackError = "URL de audio inválida."
            isPlaying = false
            isBuffering = false
            return
        }
        startItem(url: streamURL, mimeOverride: nil, recordPlay: recordPlay, track: track)
    }

    private func startItem(
        url: URL,
        mimeOverride: String?,
        recordPlay: Bool,
        track: PlayableTrack,
        httpHeaders: [String: String] = [:],
        mimeHint: String? = nil,
        isMuxedVideo: Bool = false,
        keepSeparateVideo: Bool = false
    ) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        itemStatusObserver?.invalidate()
        needsReload = false

        configureAudioSession()
        // Si ya está en caché o descargado en disco se abre del teléfono, al instante y 100% offline
        // Never let an audio-only .m4a cache file or audio/mp4 MIME override hijack a live music video stream.
        let cached = (!url.isFileURL && !isMuxedVideo && !keepSeparateVideo && !track.isMusicVideo && mimeOverride == nil) ? AudioCache.shared.localURL(for: track.id) : nil
        let isLocalFile = (cached != nil) || url.isFileURL
        var options: [String: Any] = [
            // Local: timing exacto. Remoto: arranca de inmediato sin esperar escaneos HTTP extra.
            AVURLAssetPreferPreciseDurationAndTimingKey: isLocalFile
        ]
        let isHLSStream = !isLocalFile && (url.pathExtension.lowercased() == "m3u8" || url.absoluteString.lowercased().contains(".m3u8"))
        if !isLocalFile, !isMuxedVideo, !isHLSStream, let mime = mimeOverride ?? workingMime[track.id] {
            options[AVURLAssetOverrideMIMETypeKey] = mime
        }
        if !isLocalFile, !httpHeaders.isEmpty {
            options["AVURLAssetHTTPHeaderFieldsKey"] = httpHeaders
        }
        let item: AVPlayerItem
        if !isLocalFile, !isMuxedVideo, !keepSeparateVideo, !track.isMusicVideo, mimeOverride == nil, let readyItem = takePreload(for: track.id) {
            // Ya está descargada/precargada: cambio instantáneo de reproductor
            let old = player
            activeIsA.toggle()
            old.pause()
            old.replaceCurrentItem(with: nil)
            old.volume = 0
            if !keepSeparateVideo {
                teardownSeparateVideoPlayer()
            }
            activeVideoPlayer = keepSeparateVideo ? separateVideoPlayer : nil
            item = readyItem
        } else {
            discardPreload()
            let asset: AVURLAsset
            if let cached {
                asset = AVURLAsset(url: cached, options: options)
            } else if isMuxedVideo {
                asset = AVURLAsset(url: url, options: options)
            } else if track.code == "yt", mimeOverride == nil && !url.isFileURL {
                // Isolated progressive loader for YouTube Music only; Babydoll streams directly like v283
                let loader = ProgressiveAudioLoader(
                    trackID: track.id,
                    remoteURL: url,
                    cacheDirectory: AudioCache.shared.directory,
                    headers: httpHeaders,
                    mimeHint: mimeHint ?? workingMime[track.id]
                )
                asset = loader.makeAsset(fileExtension: "m4a")
            } else {
                asset = AVURLAsset(url: url, options: options)
            }
            item = AVPlayerItem(asset: asset)
            if isMuxedVideo {
                item.preferredMaximumResolution = videoQuality.preferredMaximumResolution
                item.preferredPeakBitRate = videoQuality.preferredPeakBitRate
            } else {
                item.preferredPeakBitRate = 0 // máxima calidad original
            }
            item.preferredForwardBufferDuration = isLocalFile ? 0 : 18.0
            if !isMuxedVideo {
                EqualizerManager.shared.attachTap(to: item)
            }
            player.replaceCurrentItem(with: item)
            if isMuxedVideo {
                teardownSeparateVideoPlayer()
                activeVideoPlayer = player
                isVideoModeActive = true
            } else if !keepSeparateVideo {
                teardownSeparateVideoPlayer()
                activeVideoPlayer = nil
            }
        }
        // En archivo local, reproducir sin esperar buffer artificial ni red
        player.automaticallyWaitsToMinimizeStalling = !isLocalFile
        if isLocalFile {
            isBuffering = false
        }
        player.volume = 1.0
        attachItemObservers(for: item)
        attachTimeObserver()

        player.play()
        isPlaying = true
        if recordPlay {
            resetPlayStatsTracker(for: track.id)
        }
        updateNowPlayingInfo()
        loadArtwork(for: track)

        if let resume = pendingResume {
            pendingResume = nil
            if resume.trackID == track.id { seek(to: resume.seconds) }
        }
    }


    private func teardownSeparateVideoPlayer() {
        if let vp = separateVideoPlayer {
            vp.pause()
            vp.replaceCurrentItem(with: nil)
            if activeVideoPlayer === vp {
                activeVideoPlayer = nil
            }
            separateVideoPlayer = nil
        }
    }

    private func startSeparateVideoPlayer(url: URL, userAgent: String) {
        teardownSeparateVideoPlayer()
        let options: [String: Any] = [
            AVURLAssetPreferPreciseDurationAndTimingKey: false,
            "AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": userAgent]
        ]
        let asset = AVURLAsset(url: url, options: options)
        let item = AVPlayerItem(asset: asset)
        item.preferredMaximumResolution = videoQuality.preferredMaximumResolution
        item.preferredPeakBitRate = videoQuality.preferredPeakBitRate
        item.preferredForwardBufferDuration = 12.0
        let vp = AVPlayer(playerItem: item)
        vp.isMuted = true
        vp.allowsExternalPlayback = false
        vp.automaticallyWaitsToMinimizeStalling = true
        separateVideoPlayer = vp
        activeVideoPlayer = vp
        isVideoModeActive = true
        let audioSecs = exactPlaybackTime()
        if audioSecs > 0.2 {
            let t = CMTime(seconds: audioSecs, preferredTimescale: 600)
            vp.seek(to: t, toleranceBefore: CMTime(seconds: 0.25, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.25, preferredTimescale: 600))
        }
        if isPlaying {
            vp.play()
        }
    }

    private func syncSeparateVideoPlayer(audioSeconds: Double) {
        guard let vp = separateVideoPlayer,
              let item = vp.currentItem,
              item.status == .readyToPlay else { return }
        let shouldPlay = isPlaying && isVideoModeActive && player.timeControlStatus == .playing
        if shouldPlay {
            if vp.timeControlStatus == .paused {
                vp.play()
            }
        } else if vp.timeControlStatus != .paused {
            vp.pause()
        }
        if shouldPlay {
            let videoSecs = CMTimeGetSeconds(vp.currentTime())
            if videoSecs.isFinite && abs(videoSecs - audioSeconds) > 0.4 {
                let target = CMTime(seconds: audioSeconds, preferredTimescale: 600)
                vp.seek(to: target, toleranceBefore: CMTime(seconds: 0.2, preferredTimescale: 600), toleranceAfter: CMTime(seconds: 0.2, preferredTimescale: 600))
            }
        }
    }

    private func attachItemObservers(for item: AVPlayerItem) {
        itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                switch item.status {
                case .readyToPlay:
                    self.isBuffering = false
                    self.playbackError = nil
                    if self.mimeRetryIndex > 0, let id = self.currentTrack?.id {
                        self.workingMime[id] = self.mimeFallbacks[self.mimeRetryIndex - 1]
                    }
                    let d = CMTimeGetSeconds(item.duration)
                    if self.currentTrack?.code == "yt",
                       let authYT = self.authoritativeYTDuration, authYT > 0 {
                        self.duration = authYT
                        if d.isFinite && d > authYT + 5.0 {
                            item.forwardPlaybackEndTime = CMTime(seconds: authYT + 0.5, preferredTimescale: 600)
                        }
                    } else if self.currentTrack?.code != "yt",
                              d.isFinite && d > 0 && (self.currentTrack?.duration ?? 0) <= 0 {
                        self.duration = d
                    }
                    // For YouTube Music tracks without an authoritative duration yet, never flash the
                    // broken/doubled AVPlayerItem.duration; wait for YouTube's videoDetails.lengthSeconds.
                    self.updateNowPlayingInfo()
                case .failed:
                    self.cancelCrossfade()
                    // Si falló una copia en caché, se borra para que el reintento vaya por internet
                    if (item.asset as? AVURLAsset)?.url.isFileURL == true, let id = self.currentTrack?.id {
                        AudioCache.shared.remove(id)
                    }
                    // Automatically retry extension-less Cloudflare R2 files with explicit audio MIME types
                    if let track = self.currentTrack,
                       track.code != "yt",
                       let url = track.streamURL,
                       self.mimeRetryIndex < self.mimeFallbacks.count {
                        let nextMime = self.mimeFallbacks[self.mimeRetryIndex]
                        self.mimeRetryIndex += 1
                        self.isBuffering = true
                        let resumeAt = self.currentTime
                        let wasPlaying = self.isPlaying
                        self.startItem(url: url, mimeOverride: nextMime, recordPlay: false, track: track)
                        if !wasPlaying {
                            self.player.pause()
                            self.isPlaying = false
                            self.isBuffering = false
                            self.updateNowPlayingInfo()
                        }
                        if resumeAt > 0.5 { self.seek(to: resumeAt) }
                        return
                    }
                    if let track = self.currentTrack,
                       track.code == "yt",
                       !track.isMusicVideo,
                       self.ytPlaybackRetryCount < self.maxYTPlaybackRetries {
                        let attempt = self.ytPlaybackRetryCount + 1
                        self.ytPlaybackRetryCount = attempt
                        let expectedID = track.id
                        let videoId = track.msgID
                        let resumeAt = self.currentTime
                        let wasPlaying = self.isPlaying
                        self.isBuffering = true
                        self.playbackError = nil
                        self.updateNowPlayingInfo()
                        self.ytResolveTask?.cancel()
                        self.ytResolveTask = Task { @MainActor [weak self] in
                            guard let self else { return }
                            YouTubeMusicService.shared.markStreamFailure(for: videoId)
                            let delayNs: UInt64 = attempt == 1 ? 300_000_000 : 700_000_000
                            try? await Task.sleep(nanoseconds: delayNs)
                            guard !Task.isCancelled, self.currentTrack?.id == expectedID else { return }
                            do {
                                let stream = try await YouTubeMusicService.shared.resolveStream(videoId: videoId)
                                guard !Task.isCancelled, self.currentTrack?.id == expectedID else { return }
                                if let resolvedDur = stream.duration, resolvedDur.isFinite, resolvedDur > 0 {
                                    self.authoritativeYTDuration = resolvedDur
                                    self.duration = resolvedDur
                                }
                                self.lastVideoDiagnosticNote = stream.videoResolutionNote
                                self.teardownSeparateVideoPlayer()
                                self.startItem(
                                    url: stream.url,
                                    mimeOverride: nil,
                                    recordPlay: false,
                                    track: track,
                                    httpHeaders: ["User-Agent": stream.userAgent],
                                    mimeHint: stream.mimeType,
                                    isMuxedVideo: false
                                )
                                if !wasPlaying {
                                    self.player.pause()
                                    self.isPlaying = false
                                    self.isBuffering = false
                                    self.updateNowPlayingInfo()
                                }
                                if resumeAt > 0.5 { self.seek(to: resumeAt) }
                            } catch {
                                guard !Task.isCancelled, self.currentTrack?.id == expectedID else { return }
                                self.isBuffering = false
                                self.isPlaying = false
                                self.needsReload = true
                                self.playbackError = error.localizedDescription
                                self.updateNowPlayingInfo()
                            }
                        }
                        return
                    }
                    self.isBuffering = false
                    self.isPlaying = false
                    self.needsReload = true
                    self.playbackError = item.error?.localizedDescription ?? "No se pudo reproducir esta canción."
                    self.updateNowPlayingInfo()
                default:
                    break
                }
            }
        }

        if let failObserver {
            NotificationCenter.default.removeObserver(failObserver)
        }
        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                self.cancelCrossfade()
                self.player.pause()
                self.isPlaying = false
                self.isBuffering = false
                self.needsReload = true
                self.playbackError = "Se perdió la conexión. Toca play para reintentar."
                self.updateNowPlayingInfo()
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                if self.sleepTimerMinutes == -1 {
                    self.sleepTimerMinutes = 0
                    self.sleepTimerEndDate = nil
                    self.isPlaying = false
                    self.seek(to: 0)
                    self.updateNowPlayingInfo()
                    return
                }
                if self.repeatMode == .one {
                    self.nextTrack(userInitiated: false)
                } else {
                    self.advanceAfterTrackEnd()
                }
            }
        }
    }

    /// Al terminar una canción sigue la cola; al final solo vuelve a empezar con repetir o ∞.
    private func advanceAfterTrackEnd() {
        syncCurrentIndex()
        if currentIndex + 1 < queue.count {
            currentIndex += 1
            loadAndPlayCurrent()
        } else if repeatMode == .all && !queue.isEmpty {
            // También repite cuando la cola tiene una sola canción
            currentIndex = 0
            loadAndPlayCurrent()
        } else if shouldFetchContinuousRecommendations && currentTrack?.code == "yt" {
            fetchAndAppendArtistRadioIfNeeded(seedTrack: currentTrack, playNextImmediately: true)
        } else {
            isPlaying = false
            seek(to: 0)
            updateNowPlayingInfo()
        }
    }

    private func loadArtwork(for track: PlayableTrack) {
        if let artURL = track.coverURL ?? track.thumbURL {
            let expectedID = track.id
            Task {
                if let img = await ImageCache.shared.load(url: artURL, maxPixelSize: nil) {
                    await MainActor.run {
                        guard self.artworkTrackID == expectedID else { return }
                        self.artworkImage = img
                        self.updateNowPlayingInfo()
                    }
                }
            }
        }
    }

    private func configureAudioNotifications() {
        let nc = NotificationCenter.default

        interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optVal)
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch type {
                case .began:
                    self.resumeAfterInterruption = self.isPlaying
                    if self.isPlaying {
                        self.player.pause()
                        self.separateVideoPlayer?.pause()
                        if self.isCrossfading { self.standbyPlayer.pause() }
                        self.isPlaying = false
                        self.updateNowPlayingInfo()
                    }
                case .ended:
                    if options.contains(.shouldResume) && self.resumeAfterInterruption {
                        self.resumeAfterInterruption = false
                        self.configureAudioSession()
                        self.player.play()
                        self.player.rate = self.playbackRate
                        if self.isVideoModeActive { self.separateVideoPlayer?.rate = self.playbackRate }
                        if self.isCrossfading { self.standbyPlayer.play() }
                        self.isPlaying = true
                        self.updateNowPlayingInfo()
                    }
                @unknown default:
                    break
                }
            }
        }

        // Pause immediately when headphones / Bluetooth output disconnects (native iOS behavior)
        routeChangeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            let reasonVal = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = reasonVal.flatMap { AVAudioSession.RouteChangeReason(rawValue: $0) }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateAudioOutputRoute()
                if reason == .oldDeviceUnavailable && self.isPlaying {
                    self.player.pause()
                    self.separateVideoPlayer?.pause()
                    if self.isCrossfading { self.standbyPlayer.pause() }
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                }
            }
        }
    }

    private func observeSystemVolume() {
        let session = AVAudioSession.sharedInstance()
        systemVolume = session.outputVolume
        volumeObserver = session.observe(\.outputVolume, options: [.new]) { [weak self] sess, _ in
            let vol = sess.outputVolume
            Task { @MainActor [weak self] in
                guard let self, !self.isUserDraggingVolume else { return }
                self.systemVolume = vol
            }
        }
    }

    func updateAudioOutputRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let first = outputs.first else {
            audioOutputIcon = "airplayaudio"
            audioOutputName = ""
            return
        }
        let lower = first.portName.lowercased()
        switch first.portType {
        case .builtInSpeaker, .builtInReceiver:
            audioOutputIcon = "airplayaudio"
            audioOutputName = ""
        case .airPlay:
            audioOutputIcon = "airplayaudio"
            audioOutputName = first.portName
        case .headphones:
            audioOutputIcon = "headphones"
            audioOutputName = first.portName
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            if lower.contains("airpods pro") {
                audioOutputIcon = "airpodspro"
            } else if lower.contains("airpods max") {
                audioOutputIcon = "airpodsmax"
            } else if lower.contains("airpods") {
                audioOutputIcon = "airpods"
            } else if lower.contains("headphone") || lower.contains("headset") || lower.contains("auricular") || lower.contains("audifono") || lower.contains("audífono") || lower.contains("earbud") || lower.contains("buds") || lower.contains("beats") || lower.contains("wh-") || lower.contains("wf-") {
                audioOutputIcon = "headphones"
            } else {
                // Speakers and generic unknown Bluetooth devices use native SF Symbol hifispeaker.fill
                audioOutputIcon = "hifispeaker.fill"
            }
            audioOutputName = first.portName
        default:
            audioOutputIcon = "airplayaudio"
            audioOutputName = first.portName
        }
    }

    private func configureRemoteCommands() {
        guard !remoteConfigured else { return }
        remoteConfigured = true
        let center = MPRemoteCommandCenter.shared()

        // Explicit Apple Music controls on Lock Screen & Control Center
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.nextTrack(userInitiated: true) }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previousTrack() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: posEvent.positionTime) }
            return .success
        }
    }

    func publishWidgetNow() {
        publishWidget()
    }

    private func publishWidget() {
        guard !isReorderingQueue, let track = currentTrack else { return }
        WidgetPublisher.publish(track: track, playing: isPlaying, art: artworkImage,
                                queue: queue, index: currentIndex)
    }

    private var cachedAnimatedArtworkTrackID: String?
    private var cachedAnimatedArtwork1x1Box: Any?
    private var cachedAnimatedArtwork3x4Box: Any?
    private var cachedAnimatedArtwork1x1URL: String?
    private var cachedAnimatedArtwork3x4URL: String?
    private var lastAnimatedPreloadTrackID: String?
    private var artworkModeObserver: AnyCancellable?
    /// Canciones cuyo video ya está descargado y validado para la pantalla de bloqueo.
    private var lockScreenSquareReady: Set<String> = []
    private var lockScreenTallReady: Set<String> = []

    private func markLockScreenVideoReady(trackID: String, tall: Bool) {
        let inserted = tall
            ? lockScreenTallReady.insert(trackID).inserted
            : lockScreenSquareReady.insert(trackID).inserted
        if inserted && currentTrack?.id == trackID {
            updateNowPlayingInfo()
        }
    }

    private func preloadLockScreenAnimatedArtworksIfNeeded(for track: PlayableTrack) {
        guard #available(iOS 26.0, *),
              (userStore?.animatedArtworkMode ?? .availableOnly) != .off else { return }
        guard lastAnimatedPreloadTrackID != track.id else { return }
        lastAnimatedPreloadTrackID = track.id

        let artistName = track.artist
        let albumName = track.collectionTitle
        let trackTitle = track.title
        let coverHint = (track.coverURL ?? track.thumbURL)?.absoluteString
        let trackID = track.id
        let availableKeys = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
        LockScreenArtworkDiagnostics.shared.recordSupportedKeys(availableKeys.map { String(describing: $0) }, track: "\(trackTitle) — \(artistName)")

        Task.detached(priority: .utility) { [weak self] in
            if availableKeys.contains(MPNowPlayingInfoProperty1x1AnimatedArtwork) {
                if let sqURL = await AnimatedArtworkService.shared.resolveSquareURL(
                    artist: artistName, album: albumName, track: trackTitle, coverHint: coverHint, trackID: trackID
                ) {
                    LockScreenArtworkDiagnostics.shared.recordResolvedURL(key: "1x1", url: sqURL.absoluteString)
                    if await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: sqURL, expectedAspect: .square, keyLabel: "1x1") != nil {
                        await self?.markLockScreenVideoReady(trackID: trackID, tall: false)
                    }
                } else {
                    LockScreenArtworkDiagnostics.shared.recordError(key: "1x1", message: "resolveSquareURL devolvió nil")
                }
            }
            if availableKeys.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork) {
                if let tallURL = await AnimatedArtworkService.shared.resolveTallURL(
                    artist: artistName, album: albumName, track: trackTitle, coverHint: coverHint, trackID: trackID
                ) {
                    LockScreenArtworkDiagnostics.shared.recordResolvedURL(key: "3x4", url: tallURL.absoluteString)
                    if await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: tallURL, expectedAspect: .tall3x4, keyLabel: "3x4") != nil {
                        await self?.markLockScreenVideoReady(trackID: trackID, tall: true)
                    }
                } else {
                    LockScreenArtworkDiagnostics.shared.recordError(key: "3x4", message: "resolveTallURL devolvió nil")
                }
            }
        }
    }

    private func cropImage(_ image: UIImage, toAspect targetAspect: CGFloat) -> UIImage {
        guard let cg = image.cgImage, targetAspect > 0 else { return image }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard w > 1, h > 1 else { return image }
        let currentAspect = w / h
        if abs(currentAspect - targetAspect) < 0.02 { return image }
        let cropRect: CGRect
        if currentAspect > targetAspect {
            let newW = h * targetAspect
            cropRect = CGRect(x: (w - newW) * 0.5, y: 0, width: newW, height: h)
        } else {
            let newH = w / targetAspect
            cropRect = CGRect(x: 0, y: (h - newH) * 0.5, width: w, height: newH)
        }
        guard let cropped = cg.cropping(to: cropRect.integral) else { return image }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
            return
        }
        publishWidget()
        let effectiveDuration = max(duration > 0 ? duration : track.duration, 0)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.collectionTitle,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPMediaItemPropertyPlaybackDuration: effectiveDuration,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        if let artworkImage {
            let artwork = MPMediaItemArtwork(boundsSize: artworkImage.size) { _ in artworkImage }
            info[MPMediaItemPropertyArtwork] = artwork
        }
        if #available(iOS 26.0, *),
           let previewSnapshot = artworkImage,
           (userStore?.animatedArtworkMode ?? .availableOnly) != .off {
            preloadLockScreenAnimatedArtworksIfNeeded(for: track)

            let availableKeys = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
            LockScreenArtworkDiagnostics.shared.recordSupportedKeys(availableKeys.map { String(describing: $0) }, track: "\(track.title) — \(track.artist)")

            let artistName = track.artist
            let albumName = track.collectionTitle
            let trackTitle = track.title
            let coverHint = (track.coverURL ?? track.thumbURL)?.absoluteString
            let trackID = track.id
            let albumKey = albumName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? trackID : albumName.lowercased()

            // Reutiliza los MPMediaItemAnimatedArtwork una vez por canción (evita rehacerlos en play/pausa/seek)
            if cachedAnimatedArtworkTrackID != trackID {
                cachedAnimatedArtworkTrackID = trackID
                cachedAnimatedArtwork1x1Box = nil
                cachedAnimatedArtwork3x4Box = nil
                cachedAnimatedArtwork1x1URL = nil
                cachedAnimatedArtwork3x4URL = nil
            }

            // iOS expande cualquier carátula "animada", aunque solo tenga imagen fija.
            // En "Solo disponibles" se entrega únicamente cuando el video existe.
            let forceExpanded = userStore?.animatedArtworkMode == .forceExpanded

            let squareFallback = cropImage(previewSnapshot, toAspect: 1.0)
            let tallFallback = cropImage(previewSnapshot, toAspect: 3.0 / 4.0)

            if availableKeys.contains(MPNowPlayingInfoProperty1x1AnimatedArtwork),
               forceExpanded || lockScreenSquareReady.contains(trackID) {
                if cachedAnimatedArtwork1x1Box == nil {
                    let artID = "sq|\(artistName.lowercased())|\(albumKey)"
                    cachedAnimatedArtwork1x1Box = MPMediaItemAnimatedArtwork(
                        artworkID: artID,
                        previewImageRequestHandler: { requestedSize in
                            LockScreenArtworkDiagnostics.shared.recordHandlerCalled(key: "1x1 preview", size: requestedSize)
                            if let sqURL = await AnimatedArtworkService.shared.resolveSquareURL(
                                artist: artistName, album: albumName, track: trackTitle, coverHint: coverHint, trackID: trackID
                            ), let mp4 = await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: sqURL, expectedAspect: .square, keyLabel: "1x1"),
                               let frame = await LockScreenAnimatedArtworkCache.shared.extractFirstFrame(from: mp4, targetAspect: 1.0) {
                                return frame
                            }
                            return squareFallback
                        },
                        videoAssetFileURLRequestHandler: { requestedSize in
                            LockScreenArtworkDiagnostics.shared.recordHandlerCalled(key: "1x1 video", size: requestedSize)
                            guard let m3u8URL = await AnimatedArtworkService.shared.resolveSquareURL(
                                artist: artistName, album: albumName, track: trackTitle, coverHint: coverHint, trackID: trackID
                            ) else {
                                LockScreenArtworkDiagnostics.shared.recordError(key: "1x1", message: "resolveSquareURL nil en handler")
                                return nil
                            }
                            LockScreenArtworkDiagnostics.shared.recordResolvedURL(key: "1x1", url: m3u8URL.absoluteString)
                            return await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: m3u8URL, expectedAspect: .square, keyLabel: "1x1")
                        }
                    )
                }
                if let art = cachedAnimatedArtwork1x1Box as? MPMediaItemAnimatedArtwork {
                    info[MPNowPlayingInfoProperty1x1AnimatedArtwork] = art
                }
            }

            if availableKeys.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork),
               forceExpanded || lockScreenTallReady.contains(trackID) {
                if cachedAnimatedArtwork3x4Box == nil {
                    let artID = "tall|\(artistName.lowercased())|\(albumKey)"
                    cachedAnimatedArtwork3x4Box = MPMediaItemAnimatedArtwork(
                        artworkID: artID,
                        previewImageRequestHandler: { requestedSize in
                            LockScreenArtworkDiagnostics.shared.recordHandlerCalled(key: "3x4 preview", size: requestedSize)
                            if let tallURL = await AnimatedArtworkService.shared.resolveTallURL(
                                artist: artistName, album: albumName, track: trackTitle, coverHint: coverHint, trackID: trackID
                            ), let mp4 = await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: tallURL, expectedAspect: .tall3x4, keyLabel: "3x4"),
                               let frame = await LockScreenAnimatedArtworkCache.shared.extractFirstFrame(from: mp4, targetAspect: 3.0 / 4.0) {
                                return frame
                            }
                            return tallFallback
                        },
                        videoAssetFileURLRequestHandler: { requestedSize in
                            LockScreenArtworkDiagnostics.shared.recordHandlerCalled(key: "3x4 video", size: requestedSize)
                            guard let m3u8URL = await AnimatedArtworkService.shared.resolveTallURL(
                                artist: artistName, album: albumName, track: trackTitle, coverHint: coverHint, trackID: trackID
                            ) else {
                                LockScreenArtworkDiagnostics.shared.recordError(key: "3x4", message: "resolveTallURL nil en handler")
                                return nil
                            }
                            LockScreenArtworkDiagnostics.shared.recordResolvedURL(key: "3x4", url: m3u8URL.absoluteString)
                            return await LockScreenAnimatedArtworkCache.shared.localMP4URL(for: m3u8URL, expectedAspect: .tall3x4, keyLabel: "3x4")
                        }
                    )
                }
                if let art = cachedAnimatedArtwork3x4Box as? MPMediaItemAnimatedArtwork {
                    info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = art
                }
            }
        }
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        lastNowPlayingSync = Date().timeIntervalSinceReferenceDate
    }

    private func updateNowPlayingElapsedOnly() {
        let center = MPNowPlayingInfoCenter.default()
        guard var info = center.nowPlayingInfo else {
            updateNowPlayingInfo()
            return
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        info[MPNowPlayingInfoPropertyIsLiveStream] = false
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
        lastNowPlayingSync = Date().timeIntervalSinceReferenceDate
    }
}


// MARK: - iOS 26+ Lock Screen Animated Artwork Local MP4 Cache

/// Exports and caches Apple Music HLS (`.m3u8`) animated covers as local `.mp4` files
/// under `Caches/BMLockScreenVideos` so `MPMediaItemAnimatedArtwork` can display them
/// natively on the iOS Lock Screen. Uses an `actor` for full Swift 6 / Xcode 27 safety.
final class LockScreenArtworkDiagnostics: @unchecked Sendable {
    static let shared = LockScreenArtworkDiagnostics()
    private let lock = NSLock()
    private var trackLabel = "Ninguna"
    private var supportedKeys: [String] = []
    private var handlersCalled: [String: String] = [:]
    private var resolvedURLs: [String: String] = [:]
    private var videoInfos: [String: String] = [:]
    private var errors: [String: String] = [:]

    func recordSupportedKeys(_ keys: [String], track: String) {
        lock.lock(); defer { lock.unlock() }
        if trackLabel != track {
            trackLabel = track
            handlersCalled.removeAll()
            resolvedURLs.removeAll()
            videoInfos.removeAll()
            errors.removeAll()
        }
        supportedKeys = keys
    }

    func recordHandlerCalled(key: String, size: CGSize) {
        lock.lock(); defer { lock.unlock() }
        handlersCalled[key] = "Sí (\(Int(size.width))×\(Int(size.height)))"
    }

    func recordResolvedURL(key: String, url: String) {
        lock.lock(); defer { lock.unlock() }
        resolvedURLs[key] = url
    }

    func recordVideoInfo(key: String, ratio: String, bytes: Int64, playable: Bool) {
        lock.lock(); defer { lock.unlock() }
        let mb = String(format: "%.2f MB", Double(bytes) / (1024 * 1024))
        videoInfos[key] = "ratio=\(ratio), peso=\(mb), playable=\(playable)"
    }

    func recordError(key: String, message: String) {
        lock.lock(); defer { lock.unlock() }
        errors[key] = message
    }

    func report() -> String {
        lock.lock(); defer { lock.unlock() }
        var lines: [String] = [
            "Babydoll · Diagnóstico de carátula animada",
            "Canción: \(trackLabel)",
            "Claves soportadas: \(supportedKeys.isEmpty ? "(ninguna)" : supportedKeys.joined(separator: ", "))",
            "Handlers llamados:"
        ]
        if handlersCalled.isEmpty {
            lines.append("  (ninguno)")
        } else {
            for k in handlersCalled.keys.sorted() {
                lines.append("  - \(k): \(handlersCalled[k] ?? "")")
            }
        }
        lines.append("URLs resueltas:")
        if resolvedURLs.isEmpty {
            lines.append("  (ninguna)")
        } else {
            for k in resolvedURLs.keys.sorted() {
                lines.append("  - \(k): \(resolvedURLs[k] ?? "")")
            }
        }
        lines.append("MP4 validados:")
        if videoInfos.isEmpty {
            lines.append("  (ninguno)")
        } else {
            for k in videoInfos.keys.sorted() {
                lines.append("  - \(k): \(videoInfos[k] ?? "")")
            }
        }
        if !errors.isEmpty {
            lines.append("Errores:")
            for k in errors.keys.sorted() {
                lines.append("  - \(k): \(errors[k] ?? "")")
            }
        }
        return lines.joined(separator: "\n")
    }
}

enum LockScreenArtworkAspect {
    case square
    case tall3x4

    var targetRatio: CGFloat {
        switch self {
        case .square: return 1.0
        case .tall3x4: return 3.0 / 4.0
        }
    }

    func matches(_ naturalRatio: CGFloat) -> Bool {
        switch self {
        case .square: return naturalRatio >= 0.85 && naturalRatio <= 1.20
        case .tall3x4: return naturalRatio >= 0.60 && naturalRatio <= 0.88
        }
    }
}

actor LockScreenAnimatedArtworkCache {
    static let shared = LockScreenAnimatedArtworkCache()

    private let diskURL: URL
    private let maxDiskBytes: Int64 = 150 * 1024 * 1024 // ~150 MB
    private var inFlight: [String: Task<URL?, Never>] = [:]
    private var activeProtectedKeys: Set<String> = []

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        diskURL = caches.appendingPathComponent("BMLockScreenVideos", isDirectory: true)
        try? FileManager.default.createDirectory(at: diskURL, withIntermediateDirectories: true)
    }

    nonisolated static func diskCacheBytesSync() -> Int64 {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = caches.appendingPathComponent("BMLockScreenVideos", isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        return items.reduce(0) { sum, url in
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return sum + Int64(size)
        }
    }

    func clearCache() {
        inFlight.values.forEach { $0.cancel() }
        inFlight.removeAll()
        activeProtectedKeys.removeAll()
        try? FileManager.default.removeItem(at: diskURL)
        try? FileManager.default.createDirectory(at: diskURL, withIntermediateDirectories: true)
    }

    private func pruneDiskIfNeeded() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: diskURL,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        var entries: [(url: URL, key: String, size: Int64, modified: Date)] = []
        var total: Int64 = 0
        for url in items {
            let vals = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let modified = vals?.contentModificationDate ?? .distantPast
            let key = url.deletingPathExtension().lastPathComponent
            entries.append((url, key, size, modified))
            total += size
        }
        guard total > maxDiskBytes else { return }
        entries.sort { $0.modified < $1.modified }
        for entry in entries where total > maxDiskBytes {
            if activeProtectedKeys.contains(entry.key) { continue }
            if (try? fm.removeItem(at: entry.url)) != nil {
                total -= entry.size
            }
        }
    }

    func extractFirstFrame(from mp4URL: URL, targetAspect: CGFloat) async -> UIImage? {
        let asset = AVURLAsset(url: mp4URL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 1280)
        do {
            let (cg, _) = try await generator.image(at: .zero)
            let w = CGFloat(cg.width)
            let h = CGFloat(cg.height)
            guard w > 1, h > 1 else { return UIImage(cgImage: cg) }
            let current = w / h
            if abs(current - targetAspect) < 0.02 {
                return UIImage(cgImage: cg)
            }
            let rect: CGRect
            if current > targetAspect {
                let newW = h * targetAspect
                rect = CGRect(x: (w - newW) * 0.5, y: 0, width: newW, height: h)
            } else {
                let newH = w / targetAspect
                rect = CGRect(x: 0, y: (h - newH) * 0.5, width: w, height: newH)
            }
            return (cg.cropping(to: rect.integral)).map { UIImage(cgImage: $0) } ?? UIImage(cgImage: cg)
        } catch {
            return nil
        }
    }

    private func validateMP4(at url: URL, expectedAspect: LockScreenArtworkAspect?, keyLabel: String) async -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64, size > 10_000 else {
            LockScreenArtworkDiagnostics.shared.recordError(key: keyLabel, message: "MP4 vacío o inexistente")
            return false
        }
        let asset = AVURLAsset(url: url)
        let isPlayable = (try? await asset.load(.isPlayable)) ?? false
        let videoTracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        guard isPlayable, let track = videoTracks.first else {
            LockScreenArtworkDiagnostics.shared.recordVideoInfo(key: keyLabel, ratio: "?", bytes: size, playable: isPlayable)
            LockScreenArtworkDiagnostics.shared.recordError(key: keyLabel, message: "MP4 no reproducible o sin pista de video")
            return false
        }
        let natural = (try? await track.load(.naturalSize)) ?? .zero
        let transform = (try? await track.load(.preferredTransform)) ?? .identity
        let transformed = natural.applying(transform)
        let w = abs(transformed.width)
        let h = abs(transformed.height)
        let ratio = h > 0 ? (w / h) : 0
        LockScreenArtworkDiagnostics.shared.recordVideoInfo(
            key: keyLabel,
            ratio: String(format: "%.2f (%dx%d)", ratio, Int(w), Int(h)),
            bytes: size,
            playable: isPlayable
        )
        if let expectedAspect, ratio > 0, !expectedAspect.matches(ratio) {
            LockScreenArtworkDiagnostics.shared.recordError(
                key: keyLabel,
                message: String(format: "Proporción incompatible: %.2f para %@", ratio, keyLabel)
            )
            return false
        }
        return true
    }

    private func cacheKey(for url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func fileURL(for key: String) -> URL {
        diskURL.appendingPathComponent(key).appendingPathExtension("mp4")
    }

    /// Synchronous disk lookup for an already-cached local MP4 (0 ms latency on revisit).
    nonisolated static func cachedMP4URLSync(for remoteURL: URL) -> URL? {
        if remoteURL.isFileURL && FileManager.default.fileExists(atPath: remoteURL.path) {
            return remoteURL
        }
        let digest = SHA256.hash(data: Data(remoteURL.absoluteString.utf8))
        let key = digest.map { String(format: "%02x", $0) }.joined()
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dest = caches
            .appendingPathComponent("BMLockScreenVideos", isDirectory: true)
            .appendingPathComponent(key)
            .appendingPathExtension("mp4")
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path),
              let size = attrs[.size] as? Int64,
              size > 10_000 else {
            return nil
        }
        return dest
    }

    private func finishInFlight(key: String) {
        inFlight.removeValue(forKey: key)
    }

    func localMP4URL(for remoteURL: URL, expectedAspect: LockScreenArtworkAspect? = nil, keyLabel: String = "mp4") async -> URL? {
        if remoteURL.isFileURL && FileManager.default.fileExists(atPath: remoteURL.path) {
            return await validateMP4(at: remoteURL, expectedAspect: expectedAspect, keyLabel: keyLabel) ? remoteURL : nil
        }
        let key = cacheKey(for: remoteURL)
        activeProtectedKeys.insert(key)
        let dest = fileURL(for: key)
        if FileManager.default.fileExists(atPath: dest.path) {
            if await validateMP4(at: dest, expectedAspect: expectedAspect, keyLabel: keyLabel) {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
                return dest
            } else {
                // Borra archivo corrupto o con proporción inválida y vuelve a intentar descargar
                try? FileManager.default.removeItem(at: dest)
            }
        }

        if let existing = inFlight[key] {
            let url = await existing.value
            if let url, !(await validateMP4(at: url, expectedAspect: expectedAspect, keyLabel: keyLabel)) {
                return nil
            }
            return url
        }

        let task = Task<URL?, Never>(priority: .utility) {
            if remoteURL.pathExtension.lowercased() == "m3u8" || remoteURL.absoluteString.lowercased().contains(".m3u8") {
                return await Self.downloadHLSAsMP4(from: remoteURL, key: key, destination: dest)
            }
            return await Self.downloadDirectMP4(from: remoteURL, destination: dest)
        }
        inFlight[key] = task
        let result = await task.value
        finishInFlight(key: key)
        pruneDiskIfNeeded()
        if let result {
            let valid = await validateMP4(at: result, expectedAspect: expectedAspect, keyLabel: keyLabel)
            if !valid {
                try? FileManager.default.removeItem(at: result)
                return nil
            }
        }
        return result
    }

    private static func downloadDirectMP4(from remoteURL: URL, destination dest: URL) async -> URL? {
        do {
            let (tmpURL, response) = try await URLSession.shared.download(from: remoteURL)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmpURL, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    /// Downloads an Apple Music HLS (.m3u8) fMP4 stream directly via URLSession and remuxes
    /// it locally into a standard .mp4 file. Unlike AVAssetExportSession on remote .m3u8 URLs
    /// (which iOS rejects), reading the segments directly works reliably within the 30s Lock Screen timeout.
    private static func downloadHLSAsMP4(from masterURL: URL, key: String, destination dest: URL) async -> URL? {
        do {
            let (masterData, masterResp) = try await URLSession.shared.data(from: masterURL)
            guard let http = masterResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let masterText = String(data: masterData, encoding: .utf8) else {
                return nil
            }

            // 1. If master playlist, pick best variant playlist under ~4 Mbps (or highest available).
            let variantURL: URL
            let variantText: String
            if masterText.contains("#EXT-X-STREAM-INF") {
                guard let picked = pickVariantPlaylistURL(from: masterText, baseURL: masterURL) else {
                    return nil
                }
                let (vData, vResp) = try await URLSession.shared.data(from: picked)
                guard let vHTTP = vResp as? HTTPURLResponse, (200...299).contains(vHTTP.statusCode),
                      let vText = String(data: vData, encoding: .utf8) else {
                    return nil
                }
                variantURL = picked
                variantText = vText
            } else {
                variantURL = masterURL
                variantText = masterText
            }

            // 2. Parse optional #EXT-X-MAP init segment and media segment URLs.
            var initURL: URL?
            var segmentURLs: [URL] = []
            for rawLine in variantText.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty { continue }
                if line.hasPrefix("#EXT-X-MAP:") {
                    if let uri = extractQuotedAttribute("URI", from: line) {
                        initURL = URL(string: uri, relativeTo: variantURL)?.absoluteURL
                    }
                    continue
                }
                if line.hasPrefix("#") { continue }
                if let segURL = URL(string: line, relativeTo: variantURL)?.absoluteURL {
                    segmentURLs.append(segURL)
                }
            }

            guard !segmentURLs.isEmpty else { return nil }
            // Skip raw MPEG-TS playlists if we have no fMP4 init segment.
            let firstExt = segmentURLs[0].pathExtension.lowercased()
            if initURL == nil && firstExt == "ts" {
                return nil
            }

            // 3. Concatenate init + segments into a local fragmented MP4 file.
            let rawTempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("bm_ls_raw_\(key)_\(UUID().uuidString)")
                .appendingPathExtension("mp4")
            defer { try? FileManager.default.removeItem(at: rawTempURL) }

            FileManager.default.createFile(atPath: rawTempURL.path, contents: nil)
            let handle = try FileHandle(forWritingTo: rawTempURL)
            defer { try? handle.close() }

            if let initURL {
                let (initData, initResp) = try await URLSession.shared.data(from: initURL)
                guard let iHTTP = initResp as? HTTPURLResponse, (200...299).contains(iHTTP.statusCode) else {
                    return nil
                }
                try handle.write(contentsOf: initData)
            }
            let maxConcurrent = 4
            var nextToLaunch = 0
            var nextToWrite = 0
            var pendingBuffers: [Int: Data] = [:]
            var downloadFailed = false

            await withTaskGroup(of: (Int, Data?).self) { group in
                while nextToLaunch < min(maxConcurrent, segmentURLs.count) {
                    let idx = nextToLaunch
                    let segURL = segmentURLs[idx]
                    nextToLaunch += 1
                    group.addTask {
                        guard let (segData, segResp) = try? await URLSession.shared.data(from: segURL),
                              let sHTTP = segResp as? HTTPURLResponse, (200...299).contains(sHTTP.statusCode) else {
                            return (idx, nil)
                        }
                        return (idx, segData)
                    }
                }

                for await (idx, data) in group {
                    guard let data else {
                        downloadFailed = true
                        group.cancelAll()
                        break
                    }
                    pendingBuffers[idx] = data
                    while let ready = pendingBuffers.removeValue(forKey: nextToWrite) {
                        if (try? handle.write(contentsOf: ready)) == nil {
                            downloadFailed = true
                            group.cancelAll()
                            break
                        }
                        nextToWrite += 1
                    }
                    if downloadFailed { break }
                    if nextToLaunch < segmentURLs.count {
                        let nextIdx = nextToLaunch
                        let segURL = segmentURLs[nextIdx]
                        nextToLaunch += 1
                        group.addTask {
                            guard let (segData, segResp) = try? await URLSession.shared.data(from: segURL),
                                  let sHTTP = segResp as? HTTPURLResponse, (200...299).contains(sHTTP.statusCode) else {
                                return (nextIdx, nil)
                            }
                            return (nextIdx, segData)
                        }
                    }
                }
            }
            guard !downloadFailed, nextToWrite == segmentURLs.count else { return nil }
            try handle.close()

            // 4. Remux locally to a clean progressive .mp4 if possible; otherwise keep the valid local fMP4.
            let remuxTempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("bm_ls_\(key)_\(UUID().uuidString)")
                .appendingPathExtension("mp4")
            defer { try? FileManager.default.removeItem(at: remuxTempURL) }

            let remuxed = await remuxLocalMP4(source: rawTempURL, destination: remuxTempURL)
            let finalTemp = remuxed ? remuxTempURL : rawTempURL

            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: finalTemp, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    private static func remuxLocalMP4(source: URL, destination: URL) async -> Bool {
        let asset = AVURLAsset(url: source)
        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPreset1280x720]
        for preset in presets {
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else { continue }
            session.shouldOptimizeForNetworkUse = true
            try? FileManager.default.removeItem(at: destination)
            if #available(iOS 18.0, *) {
                do {
                    try await session.export(to: destination, as: .mp4)
                    if let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path),
                       let size = attrs[.size] as? Int64, size > 10_000 {
                        return true
                    }
                } catch {
                    continue
                }
            } else {
                session.outputURL = destination
                session.outputFileType = .mp4
                await withCheckedContinuation { continuation in
                    session.exportAsynchronously {
                        continuation.resume()
                    }
                }
                if session.status == .completed,
                   let attrs = try? FileManager.default.attributesOfItem(atPath: destination.path),
                   let size = attrs[.size] as? Int64, size > 10_000 {
                    return true
                }
            }
        }
        return false
    }

    private static func pickVariantPlaylistURL(from masterText: String, baseURL: URL) -> URL? {
        var variants: [(bandwidth: Int, isH264: Bool, url: URL)] = []
        var pendingBandwidth: Int?
        var pendingIsH264 = false
        for rawLine in masterText.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pendingBandwidth = extractIntAttribute("BANDWIDTH", from: line) ?? 0
                let codecs = (extractQuotedAttribute("CODECS", from: line) ?? "").lowercased()
                pendingIsH264 = codecs.contains("avc1")
                continue
            }
            if line.hasPrefix("#") { continue }
            if let bw = pendingBandwidth, let url = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                variants.append((bandwidth: bw, isH264: pendingIsH264, url: url))
            }
            pendingBandwidth = nil
            pendingIsH264 = false
        }
        guard !variants.isEmpty else { return nil }
        // Prefer H.264 (avc1) variants <= 2.5 Mbps for fast Lock Screen loading (< 30s timeout) and reliable hardware decode.
        let h264UnderCap = variants.filter { $0.isH264 && $0.bandwidth <= 2_500_000 }
        if let best = h264UnderCap.max(by: { $0.bandwidth < $1.bandwidth }) {
            return best.url
        }
        let h264Any = variants.filter { $0.isH264 }
        if let best = h264Any.min(by: { $0.bandwidth < $1.bandwidth }) {
            return best.url
        }
        let underCap = variants.filter { $0.bandwidth <= 2_500_000 }
        if let best = underCap.max(by: { $0.bandwidth < $1.bandwidth }) {
            return best.url
        }
        return variants.min(by: { $0.bandwidth < $1.bandwidth })?.url
    }

    private static func extractQuotedAttribute(_ name: String, from line: String) -> String? {
        let key = "\(name)=\""
        guard let range = line.range(of: key) else { return nil }
        let rest = line[range.upperBound...]
        guard let endQuote = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<endQuote])
    }

    private static func extractIntAttribute(_ name: String, from line: String) -> Int? {
        let key = "\(name)="
        guard let range = line.range(of: key) else { return nil }
        let rest = line[range.upperBound...]
        let digits = rest.prefix(while: { $0.isNumber })
        return Int(digits)
    }
}
