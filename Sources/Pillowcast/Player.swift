import AVFoundation
import AVKit
import AppKit
import MediaPlayer
import Observation

/// What a player window is asked to play. It is the window's identity, so it must be Codable.
struct PlayRequest: Codable, Hashable {
    var ratingKey: String
    var resume: Bool = true
    /// Plays a URL directly instead of a Plex item (used by `--play-url` for testing the player).
    var testURL: URL? = nil
    /// The server the item is on (its machine identifier); nil means the first server.
    var serverID: String? = nil
    /// When playing from a playlist, "next" follows the playlist instead of the show.
    var playlistKey: String? = nil
    /// Private viewing: doesn't update watch history or Continue Watching.
    var isPrivate = false
    /// Random episodes from the Sleep Mix shows instead of `ratingKey`.
    var sleepMix = false
    /// Random episodes of this one show, on and on (a one-show Sleep Mix).
    var shuffleShow: MixShow? = nil
    /// A sleep timer to start with: minutes, or "stop after this many more episodes".
    var sleepMinutes: Int? = nil
    var sleepAfterEpisodes: Int? = nil
    /// Start here (seconds) instead of the saved position.
    var startAt: Double? = nil
    /// Start with the screen dimmed and the sound playing (Go to Sleep).
    var startDimmed = false
}

/// Timeline preview thumbnails from the server's BIF file: a small JPEG every few seconds.
@MainActor
final class PreviewThumbnails {
    private let data: Data
    private let times: [Double]
    private let ranges: [Range<Int>]
    private var decoded: [Int: NSImage] = [:]

    /// Reads Roku's BIF format: a 64-byte header, then (timestamp, offset) pairs, then the JPEGs.
    init?(bif data: Data) {
        let magic: [UInt8] = [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count > 72, Array(data.prefix(8)) == magic else { return nil }
        let base = data.startIndex
        func word(_ offset: Int) -> Int {
            guard offset + 4 <= data.count else { return 0 }
            let b = data[(base + offset)..<(base + offset + 4)].map(Int.init)
            return b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24
        }
        let count = word(12)
        let interval = word(16) == 0 ? 1000 : word(16)
        var times: [Double] = []
        var ranges: [Range<Int>] = []
        for i in 0..<count {
            let entry = 64 + i * 8
            let start = word(entry + 4), end = word(entry + 12)
            guard entry + 16 <= data.count, start < end, end <= data.count else { break }
            times.append(Double(word(entry)) * Double(interval) / 1000)
            ranges.append((base + start)..<(base + end))
        }
        guard !ranges.isEmpty else { return nil }
        self.data = data
        self.times = times
        self.ranges = ranges
    }

    /// The frame shown at `seconds` into the video.
    func image(at seconds: Double) -> NSImage? {
        var low = 0, high = times.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if times[mid] <= seconds { low = mid } else { high = mid - 1 }
        }
        if let hit = decoded[low] { return hit }
        guard let image = NSImage(data: data.subdata(in: ranges[low])) else { return nil }
        if decoded.count > 300 { decoded.removeAll() }
        decoded[low] = image
        return image
    }
}

/// Runs a main-actor closure from callbacks AppKit and AVFoundation make without isolation.
func onMain(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(body)
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }
}

// MARK: - Sleep timer

@MainActor @Observable
final class SleepTimer {
    enum Mode: Equatable { case off, countdown, endOfItem }

    enum EndAction: String, CaseIterable, Identifiable {
        case pause, displayOff, sleepMac
        var id: String { rawValue }
        var title: String {
            switch self {
            case .pause: "Just Pause"
            case .displayOff: "Pause and Turn Off Display"
            case .sleepMac: "Pause and Sleep Mac"
            }
        }
    }

    static let presets = [15, 30, 45, 60, 90, 120]
    /// What "snooze" adds: the +15 button, the menu bar and the paused card.
    static let snoozeMinutes = 15
    static let fadeChoices = [1, 3, 5, 10]
    /// How long before the end the volume fades and the picture dims (Settings: 1 to 10 minutes).
    static var fadeDuration: TimeInterval {
        TimeInterval(max(1, UserDefaults.standard.integer(forKey: Prefs.sleepFadeMinutes)) * 60)
    }

    nonisolated static func presetTitle(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) Minutes" : minutes % 60 == 0
            ? "\(minutes / 60) Hour\(minutes == 60 ? "" : "s")"
            : "\(minutes / 60)½ Hours"
    }

    private(set) var mode: Mode = .off
    private(set) var remaining: TimeInterval = 0 {
        didSet {
            let seconds = Int(remaining.rounded(.up))
            if seconds != secondsLeft { secondsLeft = seconds }
        }
    }
    /// `remaining` in whole seconds. Views show this one: it changes once a second, not on every tick.
    private(set) var secondsLeft = 0
    private(set) var chosenMinutes: Int?
    /// "After N more episodes": how many still play after the current video.
    private(set) var itemsLeft = 0

    var fadeOut: Bool = UserDefaults.standard.bool(forKey: Prefs.sleepFade) {
        didSet { UserDefaults.standard.set(fadeOut, forKey: Prefs.sleepFade) }
    }

    var endAction: EndAction = EndAction(rawValue: UserDefaults.standard.string(forKey: Prefs.sleepAction) ?? "") ?? .pause {
        didSet { UserDefaults.standard.set(endAction.rawValue, forKey: Prefs.sleepAction) }
    }

    /// The countdown only runs while this returns true (while video is actually playing).
    @ObservationIgnored var isCounting: @MainActor () -> Bool = { true }
    @ObservationIgnored var onTick: @MainActor (TimeInterval) -> Void = { _ in }
    @ObservationIgnored var onFire: @MainActor () -> Void = {}
    /// A countdown or "stop after" was just set.
    @ObservationIgnored var onStart: @MainActor () -> Void = {}
    @ObservationIgnored private var ticker: Task<Void, Never>?

    var isActive: Bool { mode != .off }

    var shortLabel: String {
        switch mode {
        case .off: ""
        case .endOfItem: itemsLeft == 0 ? "End" : "+\(itemsLeft)"
        case .countdown: formatTime(TimeInterval(secondsLeft))
        }
    }

    var endOfItemLabel: String {
        itemsLeft == 0 ? "Sleeping after this video" : "Stopping after \(itemsLeft) more episode\(itemsLeft == 1 ? "" : "s")"
    }

    func start(minutes: Int) {
        mode = .countdown
        chosenMinutes = minutes
        itemsLeft = 0
        remaining = TimeInterval(minutes * 60)
        onTick(remaining)
        startTicker()
        onStart()
    }

    func startEndOfItem(more: Int = 0) {
        stopTicker()
        mode = .endOfItem
        chosenMinutes = nil
        itemsLeft = max(0, more)
        remaining = 0
        onTick(.infinity)
        onStart()
    }

    func extend(minutes: Int) {
        guard mode == .countdown else { return start(minutes: minutes) }
        remaining += TimeInterval(minutes * 60)
        onTick(remaining)
    }

    func cancel() {
        stopTicker()
        mode = .off
        chosenMinutes = nil
        itemsLeft = 0
        remaining = 0
        onTick(.infinity)
    }

    /// A video ended in end-of-item mode. True when playback should stop now.
    func videoEnded() -> Bool {
        guard mode == .endOfItem else { return false }
        guard itemsLeft > 0 else { return true }
        itemsLeft -= 1
        return false
    }

    func fire() {
        stopTicker()
        mode = .off
        chosenMinutes = nil
        itemsLeft = 0
        remaining = 0
        onFire()
    }

    private func stopTicker() {
        ticker?.cancel()
        ticker = nil
    }

    private func startTicker() {
        stopTicker()
        ticker = Task { [weak self] in
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled, self.mode == .countdown else { return }
                let now = Date()
                let elapsed = now.timeIntervalSince(last)
                last = now
                if self.isCounting() { self.remaining = max(0, self.remaining - elapsed) }
                self.onTick(self.remaining)
                if self.remaining <= 0 {
                    self.fire()
                    return
                }
            }
        }
    }
}

enum SystemPower {
    /// pmset's "now" commands don't need administrator rights.
    static func perform(_ action: SleepTimer.EndAction) {
        let argument: String
        switch action {
        case .pause: return
        case .displayOff: argument = "displaysleepnow"
        case .sleepMac: argument = "sleepnow"
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = [argument]
        try? process.run()
    }
}

// MARK: - Player

@MainActor @Observable
final class PlayerController {
    let player = AVPlayer()
    let sleepTimer = SleepTimer()

    private(set) var item: PlexItem?
    private(set) var title = ""
    private(set) var subtitle = ""
    private(set) var isPlaying = false
    private(set) var isBuffering = true
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var errorMessage: String?
    private(set) var isTranscoding = false
    private(set) var isFullScreen = false

    var volume: Double = UserDefaults.standard.double(forKey: Prefs.volume) {
        didSet {
            UserDefaults.standard.set(volume, forKey: Prefs.volume)
            applyVolume()
        }
    }

    var isMuted = false {
        didSet { player.isMuted = isMuted }
    }

    /// 1 normally; ramps down to 0 during the sleep timer's last minute, or while asking "Still watching?".
    private var fadeLevel: Double = 1 {
        didSet { applyVolume() }
    }

    private(set) var isPiPActive = false
    private(set) var isPiPPossible = false

    private(set) var audioStreams: [PlexStream] = []
    private(set) var subtitleStreams: [PlexStream] = []
    private(set) var selectedAudioID: Int?
    private(set) var selectedSubtitleID: Int?

    private(set) var nextItem: PlexItem?
    private(set) var upNextSecondsLeft: Int?
    private(set) var pausedBySleepTimer = false

    /// The intro or credits the playhead is inside, if Plex detected any.
    private(set) var activeMarker: PlexMarker?
    /// Playback speed (1 = normal). Carries over to the next episode in this window.
    private(set) var speed: Float = 1
    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    /// The small always-on-top window mode.
    private(set) var isMiniPlayer = false
    /// Timeline preview thumbnails, when the server has made them for this video.
    private(set) var previews: PreviewThumbnails?

    /// Private viewing: nothing is reported to the server, so watch history and Continue Watching stay as they were.
    var isPrivate = false {
        didSet { if oldValue, !isPrivate { report(state: isPlaying ? "playing" : "paused") } }
    }
    /// Playing random episodes from the Sleep Mix.
    private(set) var isSleepMix = false
    /// The shows a mix picks from: one show when shuffling it, else nil for the Sleep Mix list.
    @ObservationIgnored private var mixShows: [MixShow]?
    /// Seconds left before the "Still watching?" question pauses playback; nil when not asking.
    private(set) var stillWatchingLeft: Int?
    /// Where you were last awake, when the sleep timer stopped playback with nobody at the Mac.
    private(set) var lastDoze: DozeRecord?
    /// The normal player window floats above other windows.
    var keepOnTop: Bool = UserDefaults.standard.bool(forKey: Prefs.keepOnTop) {
        didSet {
            UserDefaults.standard.set(keepOnTop, forKey: Prefs.keepOnTop)
            applyWindowLevel()
        }
    }
    /// How solid the mini player is (1: not see-through).
    var miniOpacity: Double = UserDefaults.standard.double(forKey: Prefs.miniOpacity) {
        didSet {
            UserDefaults.standard.set(miniOpacity, forKey: Prefs.miniOpacity)
            if isMiniPlayer { window?.animator().alphaValue = miniOpacity }
        }
    }
    static let miniOpacities: [Double] = [1, 0.85, 0.7, 0.55, 0.4]
    /// The mini player lets clicks through to the windows below it.
    private(set) var isClickThrough = false
    /// A short message over the video, such as "Keep on Top is on".
    private(set) var toast: String?

    var autoplayNext: Bool = UserDefaults.standard.bool(forKey: Prefs.autoplay) {
        didSet { UserDefaults.standard.set(autoplayNext, forKey: Prefs.autoplay) }
    }

    /// While the scrubber is dragged, the periodic time updates must not fight it.
    @ObservationIgnored var isScrubbing = false
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var onClose: (() -> Void)?

    @ObservationIgnored private var server: PlexServer?
    @ObservationIgnored private var sessionID = UUID().uuidString
    @ObservationIgnored private var forceTranscode = false
    @ObservationIgnored private var pipController: AVPictureInPictureController?
    @ObservationIgnored private let pipDelegate = PiPDelegate()
    @ObservationIgnored private var pipObservation: NSKeyValueObservation?
    @ObservationIgnored private var playerObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var itemObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var windowObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var pendingSeek: Double?
    /// The new video waits for the server while AVPlayer still has the previous one, whose position and
    /// end mustn't be taken for the new one's. A seek made meanwhile is where the new one starts.
    @ObservationIgnored private var isAwaitingServer = false
    @ObservationIgnored private var seekWhileAwaiting: Double?
    /// Plex drops a stream nobody has read for a few minutes, and AVPlayer then waits on it forever.
    private static let reconnectAfterPause: TimeInterval = 120
    private static let reconnectAfterStall: Duration = .seconds(20)
    /// When this stream was paused; nil while it plays, and until it first has.
    @ObservationIgnored private var pausedAt: Date?
    @ObservationIgnored private var streamHasPlayed = false
    @ObservationIgnored private var streamLost = false
    @ObservationIgnored private var stallTask: Task<Void, Never>?
    /// You (or the sleep timer) paused it, rather than the stream stopping.
    @ObservationIgnored private var pauseRequested = false
    /// Until when to keep trying to get a lost stream back; nil when nothing is lost. After waking from
    /// sleep the network can take a while to return, so one try isn't enough.
    @ObservationIgnored private var recoveryEnds: Date?
    @ObservationIgnored private var recoveryAttempts = 0
    @ObservationIgnored private var openedInVain = 0
    @ObservationIgnored private var recoveredAt = Date.distantPast
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    /// Where the stream last stopped before the end of the video.
    @ObservationIgnored private var earlyEnd: Double?
    @ObservationIgnored private var failObserver: NSObjectProtocol?
    @ObservationIgnored private var sleepObservers: [NSObjectProtocol] = []
    /// Checks a server is there, looking for it again if its address has changed.
    @ObservationIgnored var freshServer: ((String) async -> PlexServer?)?
    /// The seek under way: until it lands, AVPlayer still reports the old position.
    @ObservationIgnored private var activeSeek: UUID?
    @ObservationIgnored private var lastReport = Date.distantPast
    @ObservationIgnored private var upNextTask: Task<Void, Never>?
    @ObservationIgnored private var remoteTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var didSetUp = false
    @ObservationIgnored private var isShutDown = false
    @ObservationIgnored private var didSizeWindow = false
    @ObservationIgnored private var autoSkippedMarkers: Set<Int> = []
    @ObservationIgnored private var playlistKey: String?
    @ObservationIgnored private var frameBeforeMini: NSRect?
    @ObservationIgnored private var miniAfterFullScreen = false
    /// Finds a server by machine identifier: the Sleep Mix and "next" can cross servers.
    @ObservationIgnored var serverLookup: ((String?) -> PlexServer?)?
    @ObservationIgnored weak var bedtimeLayer: CALayer?
    @ObservationIgnored private var bedtimeLevel: Double = 0
    @ObservationIgnored private var timerFade: Double = 1 {
        didSet { updateFade() }
    }
    @ObservationIgnored private var idleFade: Double = 1 {
        didSet { updateFade() }
    }
    @ObservationIgnored private var stillWatchingDeadline: Date?
    @ObservationIgnored private var lastActivity = Date()
    /// The last moment you were known to be awake: what was playing, and where.
    @ObservationIgnored private var awakeItem: PlexItem?
    @ObservationIgnored private var awakePosition: Double = 0
    /// Videos that started after that moment, with nobody touching the Mac.
    @ObservationIgnored private var startedWhileIdle: [PlexItem] = []
    /// No position reports for this item until you press play: it played on while you slept.
    @ObservationIgnored private var quietKey: String?
    @ObservationIgnored private var mixEpisodes: [String: [PlexItem]] = [:]
    @ObservationIgnored private var mixRecent: [String] = []
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    // MARK: Setup

    private func setUpIfNeeded() {
        guard !didSetUp else { return }
        didSetUp = true
        applyVolume()

        playerObservations.append(player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            onMain { self?.timeControlChanged(status) }
        })
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            onMain { self?.tick(seconds) }
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification] {
            sleepObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                onMain { self?.macSleptOrWoke() }
            })
        }

        sleepTimer.isCounting = { [weak self] in self?.player.timeControlStatus == .playing }
        sleepTimer.onTick = { [weak self] remaining in self?.sleepTick(remaining) }
        sleepTimer.onFire = { [weak self] in self?.sleepTimerFired() }
        sleepTimer.onStart = { [weak self] in self?.sleepTimerStarted() }

        pipDelegate.owner = self
        setUpRemoteCommands()
    }

    func bind(window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        window.backgroundColor = .black
        window.titlebarAppearsTransparent = true
        window.collectionBehavior.insert(.fullScreenPrimary)
        isFullScreen = window.styleMask.contains(.fullScreen)
        applyWindowLevel()

        let center = NotificationCenter.default
        windowObservers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            onMain { self?.shutdown() }
        })
        windowObservers.append(center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            onMain { self?.isFullScreen = true }
        })
        windowObservers.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            onMain {
                guard let self else { return }
                self.isFullScreen = false
                if self.miniAfterFullScreen {
                    self.miniAfterFullScreen = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.enterMiniPlayer() }
                }
            }
        })
    }

    /// Fades the traffic-light buttons together with the on-screen controls.
    func setWindowChromeVisible(_ visible: Bool) {
        guard let titlebar = window?.standardWindowButton(.closeButton)?.superview else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            titlebar.animator().alphaValue = visible ? 1 : 0
        }
    }

    // MARK: Loading

    func load(_ request: PlayRequest, server: PlexServer?) async {
        guard !isShutDown else { return }
        setUpIfNeeded()
        PlayerRegistry.shared.add(self)
        isPrivate = request.isPrivate
        bedtimeStart = Date()
        startRequestedSleepTimer(request)
        if request.startDimmed {
            isScreenDimmed = true
            flash("Screen dimmed. Press D to bring the picture back.")
        }
        if let url = request.testURL {
            title = url.lastPathComponent.isEmpty ? "Test Stream" : url.lastPathComponent
            subtitle = "Test stream"
            startPlayback(url: url, headers: [:], resumeAt: 0)
            updateNowPlaying()
            return
        }
        if request.sleepMix || request.shuffleShow != nil {
            mixShows = request.shuffleShow.map { [$0] }
            await startSleepMix(fallback: server)
            return
        }
        guard let server else {
            fail("Pillowcast isn't connected to a Plex server.")
            return
        }
        self.server = server
        playlistKey = request.playlistKey
        do {
            let item = try await server.metadata(request.ratingKey)
            let saved = request.resume ? Double(item.viewOffset ?? 0) / 1000 : 0
            begin(item, resumeAt: request.startAt ?? saved)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func begin(_ newItem: PlexItem, resumeAt: Double, on newServer: PlexServer? = nil) {
        // The window was closed while the server was answering: nothing may start playing without one.
        guard !isShutDown else { return }
        finishSession()
        stopRecovery()
        earlyEnd = nil
        quietKey = nil
        if let newServer { server = newServer }
        item = newItem
        errorMessage = nil
        forceTranscode = false
        didSizeWindow = false
        activeMarker = nil
        autoSkippedMarkers = []
        previews = nil
        cancelUpNext()

        if newItem.type == "episode" {
            title = newItem.title
            subtitle = [newItem.grandparentTitle, newItem.episodeCode].compactMap { $0 }.joined(separator: " · ")
        } else {
            title = newItem.title
            subtitle = newItem.year.map(String.init) ?? ""
        }
        if isSleepMix {
            let label = mixShows == nil ? "Sleep Mix" : "Shuffle"
            subtitle = subtitle.isEmpty ? label : label + " · " + subtitle
        }

        let part = newItem.media.first?.parts.first
        audioStreams = part?.streams.filter { $0.streamType == 2 } ?? []
        subtitleStreams = part?.streams.filter { $0.streamType == 3 } ?? []
        selectedAudioID = audioStreams.first(where: \.selected)?.id
            ?? audioStreams.first(where: \.isDefault)?.id ?? audioStreams.first?.id
        selectedSubtitleID = subtitleStreams.first(where: \.selected)?.id

        duration = Double(newItem.duration ?? newItem.media.first?.duration ?? 0) / 1000
        currentTime = resumeAt
        // Started by hand, you're awake; started by autoplay with nobody at the Mac, maybe not.
        if idleSeconds < 10 { noteAwake() } else { startedWhileIdle.append(newItem) }
        startStream(at: resumeAt)
        loadNextItem(after: newItem)
        loadPreviews(for: newItem)
        updateNowPlaying()
    }

    private func loadPreviews(for item: PlexItem) {
        guard let server, let part = item.media.first?.parts.first, part.hasPreviewThumbnails else { return }
        let key = item.ratingKey
        Task { [weak self] in
            guard let data = try? await server.previewThumbnails(partID: part.id),
                  let thumbnails = PreviewThumbnails(bif: data),
                  self?.item?.ratingKey == key
            else { return }
            self?.previews = thumbnails
        }
    }

    private func startStream(at position: Double) {
        guard let server, let item, !isShutDown else { return }
        stallTask?.cancel()
        pausedAt = nil
        streamHasPlayed = false
        streamLost = false
        pauseRequested = false
        activeSeek = nil
        sessionID = UUID().uuidString
        let quality = StreamQuality.current
        let url: URL
        if let media = item.media.first, let part = media.parts.first,
           canDirectPlay(media, part, quality), let direct = server.directPlayURL(part: part)
        {
            url = direct
            isTranscoding = false
        } else {
            url = server.transcodeURL(ratingKey: item.ratingKey, session: sessionID, quality: quality)
            isTranscoding = true
            // Ask the server first, so a refusal shows Plex's reason rather than AVPlayer's vague error.
            let session = sessionID
            let ratingKey = item.ratingKey
            isBuffering = true
            isAwaitingServer = true
            seekWhileAwaiting = nil
            Task { [weak self] in
                let refusal = await server.transcodeRefusal(ratingKey: ratingKey, session: session, quality: quality)
                guard let self, !self.isShutDown, self.sessionID == session else { return }
                if let refusal {
                    if self.recoveryEnds != nil { self.reconnect() } else { self.fail(refusal) }
                } else {
                    let start = self.seekWhileAwaiting ?? position
                    self.startPlayback(url: url, headers: server.streamHeaders(session: session), resumeAt: start)
                }
            }
            return
        }
        startPlayback(url: url, headers: server.streamHeaders(session: sessionID), resumeAt: position)
    }

    /// AVPlayer plays MP4/MOV files with common codecs directly; anything else goes through Plex's transcoder.
    private func canDirectPlay(_ media: PlexMedia, _ part: PlexPart, _ quality: StreamQuality) -> Bool {
        guard !forceTranscode, quality == .original,
              UserDefaults.standard.bool(forKey: Prefs.directPlay) else { return false }
        // Subtitles are burned in by the server, and a non-default audio track needs remuxing.
        guard selectedSubtitleID == nil else { return false }
        if let chosen = selectedAudioID,
           let defaultTrack = audioStreams.first(where: \.isDefault) ?? audioStreams.first,
           chosen != defaultTrack.id { return false }

        let container = (part.container ?? media.container ?? "").lowercased()
        let video = (media.videoCodec ?? "").lowercased()
        let audio = (media.audioCodec ?? "").lowercased()
        return ["mp4", "m4v", "mov"].contains(container)
            && ["h264", "hevc", "h265"].contains(video)
            && ["aac", "ac3", "eac3", "mp3", "alac", "flac", "opus", ""].contains(audio)
    }

    private func startPlayback(url: URL, headers: [String: String], resumeAt: Double) {
        let options: [String: Any]? = headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
        let asset = AVURLAsset(url: url, options: options)
        let playerItem = AVPlayerItem(asset: asset)
        // Keeps voices at their normal pitch when the speed isn't 1×.
        playerItem.audioTimePitchAlgorithm = .timeDomain
        observe(playerItem)
        isBuffering = true
        isAwaitingServer = false
        seekWhileAwaiting = nil
        pendingSeek = resumeAt > 3 ? resumeAt : nil
        player.replaceCurrentItem(with: playerItem)
        // When resuming, wait for the seek so the start of the video doesn't flash by first.
        if pendingSeek == nil, !pauseRequested { player.play() }
    }

    private func observe(_ playerItem: AVPlayerItem) {
        itemObservations.forEach { $0.invalidate() }
        itemObservations = []
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }

        itemObservations.append(playerItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            let error = observed.error
            onMain { self?.itemStatusChanged(status, error: error) }
        })
        itemObservations.append(playerItem.observe(\.presentationSize, options: [.new]) { [weak self] observed, _ in
            let size = observed.presentationSize
            onMain { self?.videoSizeChanged(size) }
        })
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main
        ) { [weak self] _ in
            onMain {
                guard let self, !self.isAwaitingServer else { return }
                self.streamEnded()
            }
        }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        failObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: playerItem, queue: .main
        ) { [weak self] _ in
            onMain {
                guard let self, !self.isAwaitingServer else { return }
                self.itemStatusChanged(.failed, error: nil)
            }
        }
    }

    private func itemStatusChanged(_ status: AVPlayerItem.Status, error: Error?) {
        switch status {
        case .readyToPlay:
            if duration <= 0, let seconds = player.currentItem?.duration.seconds, seconds.isFinite {
                duration = seconds
            }
            // Opened while paused, it just waits.
            if pauseRequested { isBuffering = false }
            if let target = pendingSeek {
                player.seek(
                    to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero
                ) { [weak self] _ in
                    onMain {
                        guard let self else { return }
                        self.pendingSeek = nil
                        if !self.pauseRequested { self.player.play() }
                    }
                }
            }
            updateNowPlaying()
        case .failed:
            // Lost while paused: play() opens it again, rather than it starting up by itself.
            if pauseRequested || (pausedAt.map { -$0.timeIntervalSinceNow > 2 } ?? false) {
                streamLost = true
                return
            }
            // It was playing, or was being opened again: it's the connection, not the file.
            if streamHasPlayed || recoveryEnds != nil {
                reconnect()
                return
            }
            // A file that looked playable directly may still trip AVPlayer up: retry once through Plex's transcoder.
            if !isTranscoding, item != nil, !forceTranscode {
                forceTranscode = true
                startStream(at: currentTime)
                return
            }
            fail(playbackFailureMessage(error))
        default:
            break
        }
    }

    private func videoSizeChanged(_ size: CGSize) {
        guard !didSizeWindow, size.width > 0, size.height > 0,
              let window, !window.styleMask.contains(.fullScreen) else { return }
        didSizeWindow = true
        window.contentAspectRatio = size
        let width = window.frame.width
        window.setContentSize(NSSize(width: width, height: (width * size.height / size.width).rounded()))
    }

    /// AVPlayer's own message ("resource unavailable") hides why a stream failed: add what the server answered.
    private func playbackFailureMessage(_ error: Error?) -> String {
        let base = error?.localizedDescription ?? "This video couldn't be played."
        guard let event = player.currentItem?.errorLog()?.events.last(where: { $0.errorStatusCode >= 400 }),
              event.errorStatusCode < 600
        else { return base }
        return "\(base) (your Plex server answered HTTP \(event.errorStatusCode))"
    }

    private func fail(_ message: String) {
        isBuffering = false
        errorMessage = message
    }

    // MARK: Time & state

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        isBuffering = status == .waitingToPlayAtSpecifiedRate || (isAwaitingServer && errorMessage == nil)
        let playing = status != .paused
        watchForStall(status)
        guard playing != isPlaying else { return }
        isPlaying = playing
        if playing {
            pausedBySleepTimer = false
            timerFade = sleepTimer.mode == .countdown && sleepTimer.fadeOut
                ? min(1, sleepTimer.remaining / SleepTimer.fadeDuration) : 1
        } else {
            endStillWatching()
        }
        updateBedtimeLook()
        report(state: playing ? "playing" : "paused")
        updateNowPlaying()
    }

    /// Reconnects when a stream that has been playing stops arriving. A new stream has to play before it
    /// counts, so a server that is down or slow to start isn't asked over and over.
    private func watchForStall(_ status: AVPlayer.TimeControlStatus) {
        stallTask?.cancel()
        guard !isAwaitingServer else { return }
        switch status {
        case .playing:
            streamHasPlayed = true
            pausedAt = nil
            if recoveryEnds != nil {
                recoveryEnds = nil
                recoveredAt = Date()
                recoveryTask?.cancel()
            }
        case .paused:
            if streamHasPlayed, pausedAt == nil { pausedAt = Date() }
        case .waitingToPlayAtSpecifiedRate:
            pausedAt = nil
            guard streamHasPlayed, recoveryEnds == nil else { return }
            let session = sessionID
            stallTask = Task { [weak self] in
                try? await Task.sleep(for: Self.reconnectAfterStall)
                guard !Task.isCancelled, let self, !self.isShutDown, self.sessionID == session,
                      !self.isAwaitingServer, self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                else { return }
                self.reconnect()
            }
        @unknown default:
            break
        }
    }

    /// A fresh stream from the server, from the same place. Keeps trying for a few minutes, waiting longer each time.
    private func reconnect() {
        guard item != nil, let id = server?.machineID else { return }
        if let recoveryEnds {
            guard recoveryEnds > Date() else {
                stopRecovery()
                fail("The connection to your Plex server was lost, and it isn't answering.")
                return
            }
        } else {
            // Lost again right after coming back: carry on counting, so it isn't opened over and over.
            if -recoveredAt.timeIntervalSinceNow > 30 { (recoveryAttempts, openedInVain) = (0, 0) }
            recoveryEnds = Date().addingTimeInterval(180)
        }
        let delays: [Double] = [0, 2, 4, 8, 15]
        let delay = delays[min(recoveryAttempts, delays.count - 1)]
        recoveryAttempts += 1
        errorMessage = nil
        isBuffering = true
        pausedAt = nil
        streamLost = false
        stallTask?.cancel()
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            if let freshServer = self.freshServer {
                let found = await freshServer(id)
                guard !Task.isCancelled else { return }
                guard let found else {
                    self.reconnect()
                    return
                }
                self.server = found
            }
            // The server answers but the file doesn't play: let Plex convert it. Tries while the server was
            // away say nothing about the file.
            self.openedInVain += 1
            if self.openedInVain > 3 { self.forceTranscode = true }
            self.restartStream(at: self.currentTime)
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, self.recoveryEnds != nil else { return }
            self.reconnect()
        }
    }

    private func stopRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryEnds = nil
        recoveryAttempts = 0
        openedInVain = 0
    }

    /// The error card's button; nil when there's nothing to try again.
    var retry: (() -> Void)? {
        guard item != nil, server != nil else { return nil }
        return { [weak self] in
            self?.stopRecovery()
            self?.reconnect()
        }
    }

    /// A dropped connection can look like the end of the video. A stream that stops twice in the same
    /// place really is that short.
    private func streamEnded() {
        guard recoveryEnds == nil else { return }
        let missing = duration - currentTime
        if item != nil, duration > 0, missing > max(15, duration * 0.02),
           earlyEnd.map({ abs($0 - currentTime) >= 5 }) ?? true
        {
            earlyEnd = currentTime
            reconnect()
            return
        }
        itemEnded()
    }

    /// The stream won't survive the Mac sleeping, but your place does. It waits for you to press play,
    /// rather than starting to talk when the lid opens.
    private func macSleptOrWoke() {
        guard !isShutDown, item != nil, errorMessage == nil else { return }
        if isPlaying || recoveryEnds != nil || isAwaitingServer { pause() }
        streamLost = true
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite, pendingSeek == nil, activeSeek == nil, !isAwaitingServer, !isScrubbing else { return }
        currentTime = seconds
        updateMarker(at: seconds)
        if isPlaying, Date().timeIntervalSince(lastReport) > 10 { report(state: "playing") }
        watchForSleep()
    }

    // MARK: Skip intro & credits

    private func updateMarker(at seconds: Double) {
        let marker = item?.markers.first { seconds >= $0.start && seconds < $0.end - 0.5 }
        if marker != activeMarker { activeMarker = marker }
        guard let marker, isPlaying, !autoSkippedMarkers.contains(marker.id) else { return }
        let key = marker.isIntro ? Prefs.autoSkipIntro : (marker.isCredits ? Prefs.autoSkipCredits : nil)
        guard let key, UserDefaults.standard.bool(forKey: key) else { return }
        autoSkippedMarkers.insert(marker.id)
        // Skipping credits can start the next episode, but only when it would have started anyway.
        if marker.isCredits, markerSkipsToNextEpisode, !(autoplayNext || isSleepMix || sleepTimer.mode == .endOfItem) {
            activeMarker = nil
            seek(to: marker.end)
        } else {
            skipMarker()
        }
    }

    /// True when skipping the credits should go straight to the next episode.
    var markerSkipsToNextEpisode: Bool {
        guard let marker = activeMarker, marker.isCredits, nextItem != nil,
              !(sleepTimer.mode == .endOfItem && sleepTimer.itemsLeft == 0) else { return false }
        return marker.isFinal || marker.end >= duration - 3
    }

    var skipMarkerLabel: String? {
        guard let marker = activeMarker else { return nil }
        if markerSkipsToNextEpisode { return "Next Episode" }
        return marker.isIntro ? "Skip Intro" : "Skip Credits"
    }

    /// Jumps past the intro or credits the playhead is in.
    func skipMarker() {
        guard let marker = activeMarker else { return }
        let toNext = markerSkipsToNextEpisode
        activeMarker = nil
        if toNext {
            itemEnded(playNextNow: true)
        } else {
            seek(to: marker.end)
        }
    }

    /// What was last sent to servers about videos that stopped. Quitting waits a moment for it.
    private(set) static var farewells: [Task<Void, Never>] = []

    @discardableResult
    private func report(state: String) -> Task<Void, Never>? {
        guard !isPrivate, let server, let item, item.ratingKey != quietKey else { return nil }
        lastReport = Date()
        let time = Int(currentTime * 1000), total = Int(duration * 1000)
        let session = sessionID, key = item.ratingKey
        return Task.detached {
            await server.reportTimeline(ratingKey: key, state: state, timeMs: time, durationMs: total, session: session)
        }
    }

    private func itemEnded(playNextNow: Bool = false) {
        if let item, let server {
            currentTime = duration
            report(state: "stopped")
            if !isPrivate {
                let key = item.ratingKey
                Task.detached { try? await server.setWatched(key, true) }
            }
        }
        if sleepTimer.mode == .endOfItem {
            // "After N more episodes" keeps going even with autoplay off.
            guard !sleepTimer.videoEnded(), let next = nextItem else {
                sleepTimer.fire()
                return
            }
            if playNextNow { playNext() } else { startUpNext(next) }
            return
        }
        if playNextNow {
            playNext()
        } else if autoplayNext || isSleepMix, let next = nextItem {
            startUpNext(next)
        }
    }

    // MARK: Transport

    func play() {
        if duration > 0, currentTime >= duration - 1 { seek(to: 0) }
        if pausedBySleepTimer, let doze = lastDoze, -doze.date.timeIntervalSinceNow < 300,
           SleepJournal.shared.records.first(where: { $0.id == doze.id })?.answered == false
        {
            // Back within five minutes: you weren't asleep after all.
            SleepJournal.shared.remove(doze.id)
            lastDoze = nil
        }
        pausedBySleepTimer = false
        quietKey = nil
        if recoveryEnds != nil { return }
        pauseRequested = false
        if errorMessage != nil, let retry {
            retry()
            return
        }
        if streamLost || (pausedAt.map { -$0.timeIntervalSinceNow > Self.reconnectAfterPause } ?? false) {
            reconnect()
            return
        }
        // Already being opened: it plays as soon as it's ready.
        if isAwaitingServer, errorMessage == nil { return }
        player.play()
    }

    func pause() {
        pauseRequested = true
        if recoveryEnds != nil {
            // Stop trying; pressing play tries again.
            stopRecovery()
            streamLost = true
            // Whatever was being opened no longer counts.
            sessionID = UUID().uuidString
            isAwaitingServer = false
            isBuffering = false
        }
        player.pause()
    }

    func togglePlayPause() {
        isPlaying || recoveryEnds != nil ? pause() : play()
    }

    /// One more stretch: adds to a running timer, or after the timer paused playback, plays on with a fresh one.
    func snooze() {
        let minutes = SleepTimer.snoozeMinutes
        if sleepTimer.mode == .countdown {
            sleepTimer.extend(minutes: minutes)
        } else {
            sleepTimer.start(minutes: minutes)
            if !isPlaying { play() }
        }
        flash("Sleep timer: \(minutes) more minutes")
    }

    /// The screen goes dark while the sound plays on. Moving the mouse shows the controls over it as usual.
    private(set) var isScreenDimmed = false
    /// The keyboard shortcuts sheet (?).
    var showsShortcuts = false

    func toggleScreenDimmed() {
        isScreenDimmed.toggle()
        flash(isScreenDimmed ? "Screen dimmed. Press D to bring the picture back." : "Picture back on")
    }

    /// When this night's watching began, or the sleep timer was last set: for `SleepStats`.
    @ObservationIgnored private var bedtimeStart = Date()

    private func sleepTimerStarted() {
        bedtimeStart = Date()
        guard UserDefaults.standard.bool(forKey: Prefs.hideSubtitlesWhenSleeping), selectedSubtitleID != nil else { return }
        selectSubtitle(nil)
        flash("Subtitles off while you fall asleep")
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds, exactly: false)
    }

    /// Finding the exact frame can take a second or more; a skip or a drag lands within two seconds instead.
    func seek(to seconds: Double, exactly: Bool = true) {
        // Back to the ending, or to the start again: you're not done with this one.
        cancelUpNext()
        let upper = duration > 1 ? duration - 1 : max(seconds, 0)
        let target = max(0, min(seconds, upper))
        currentTime = target
        if isAwaitingServer {
            seekWhileAwaiting = target
            return
        }
        let tolerance = exactly ? CMTime.zero : CMTime(seconds: 2, preferredTimescale: 600)
        let id = UUID()
        activeSeek = id
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: tolerance, toleranceAfter: tolerance
        ) { [weak self] _ in
            onMain {
                if self?.activeSeek == id { self?.activeSeek = nil }
                self?.updateNowPlaying()
            }
        }
        report(state: isPlaying ? "playing" : "paused")
    }

    // MARK: Speed

    func setSpeed(_ value: Float) {
        speed = value
        player.defaultRate = value
        if player.rate != 0 { player.rate = value }
        updateNowPlaying()
    }

    /// Steps through `speeds`: +1 is faster, -1 slower.
    func changeSpeed(by step: Int) {
        let list = Self.speeds
        let index = list.firstIndex(of: speed) ?? list.firstIndex(of: 1) ?? 0
        setSpeed(list[max(0, min(list.count - 1, index + step))])
    }

    func changeVolume(by delta: Double) {
        volume = max(0, min(1, volume + delta))
        isMuted = false
    }

    private func applyVolume() {
        player.volume = Float(max(0, min(1, volume * fadeLevel)))
    }

    func toggleFullScreen() {
        // From the mini player, a double-click or F brings back the normal window first.
        if isMiniPlayer {
            exitMiniPlayer()
            return
        }
        window?.toggleFullScreen(nil)
    }

    // MARK: Mini player

    func toggleMiniPlayer() {
        isMiniPlayer ? exitMiniPlayer() : enterMiniPlayer()
    }

    /// Shrinks the window into a small player that floats above other windows, in the screen's corner.
    func enterMiniPlayer() {
        guard let window, !isMiniPlayer else { return }
        if window.styleMask.contains(.fullScreen) {
            miniAfterFullScreen = true
            window.toggleFullScreen(nil)
            return
        }
        if isPiPActive { togglePictureInPicture() }
        frameBeforeMini = window.frame
        isMiniPlayer = true
        window.level = .floating
        window.animator().alphaValue = miniOpacity
        window.collectionBehavior.remove(.fullScreenPrimary)
        window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])

        let aspect = window.contentAspectRatio
        let ratio = aspect.width > 0 && aspect.height > 0 ? aspect.height / aspect.width : 9.0 / 16.0
        let width: CGFloat = 400
        let content = NSRect(x: 0, y: 0, width: width, height: (width * ratio).rounded())
        let size = window.frameRect(forContentRect: content).size
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let target = NSRect(origin: NSPoint(x: visible.maxX - size.width - 20, y: visible.minY + 20), size: size)
        // Shrink on the next pass, once SwiftUI has lowered the window's minimum size for mini mode;
        // otherwise the old 560-point minimum can fight the resize.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.isMiniPlayer else { return }
            self.animateFrame(of: window, to: target)
        }
    }

    /// Animates a window to a frame, then sets it again in case SwiftUI's layout moved it during the animation.
    private func animateFrame(of window: NSWindow, to frame: NSRect, then done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            window.animator().setFrame(frame, display: true)
        } completionHandler: {
            onMain {
                if window.frame != frame { window.setFrame(frame, display: true) }
                done?()
            }
        }
    }

    func exitMiniPlayer() {
        guard let window, isMiniPlayer else { return }
        setClickThrough(false)
        window.level = keepOnTop ? .floating : .normal
        window.animator().alphaValue = 1
        window.collectionBehavior.remove([.canJoinAllSpaces, .fullScreenAuxiliary])
        window.collectionBehavior.insert(.fullScreenPrimary)
        // Grow the window first, and leave mini mode only once it's at full size: the normal player's larger
        // minimum size and layout must not apply to the small window mid-animation.
        guard let frame = frameBeforeMini else {
            isMiniPlayer = false
            return
        }
        frameBeforeMini = nil
        animateFrame(of: window, to: frame) { [weak self] in
            self?.isMiniPlayer = false
            if window.frame != frame { window.setFrame(frame, display: true) }
        }
    }

    /// Escape: leaves full screen, or the mini player.
    func exitFullScreen() {
        if isMiniPlayer {
            exitMiniPlayer()
        } else if isFullScreen {
            window?.toggleFullScreen(nil)
        }
    }

    // MARK: Audio & subtitles

    func selectAudio(_ id: Int) {
        guard id != selectedAudioID, let server, let part = item?.media.first?.parts.first else { return }
        selectedAudioID = id
        changeTracks { try? await server.selectStreams(partID: part.id, audioID: id, subtitleID: nil) }
    }

    func selectSubtitle(_ id: Int?) {
        guard id != selectedSubtitleID, let server, let part = item?.media.first?.parts.first else { return }
        selectedSubtitleID = id
        changeTracks { try? await server.selectStreams(partID: part.id, audioID: nil, subtitleID: id ?? 0) }
    }

    /// Opens the stream again with the new choice, unless another video has started meanwhile. A paused video stays paused.
    private func changeTracks(_ save: @escaping () async -> Void) {
        let key = item?.id
        Task {
            await save()
            guard !isShutDown, item?.id == key else { return }
            let wasPaused = pauseRequested || pausedAt != nil
            restartStream(at: currentTime)
            if wasPaused {
                pause()
                // The new stream is dropped after a while too.
                pausedAt = Date()
            }
        }
    }

    private func restartStream(at position: Double) {
        if isTranscoding, let server {
            let old = sessionID
            Task.detached { await server.stopTranscode(session: old) }
        }
        startStream(at: position)
    }

    // MARK: Up next

    private func loadNextItem(after current: PlexItem) {
        nextItem = nil
        if isSleepMix {
            let currentID = current.id
            Task { [weak self] in
                guard let self else { return }
                let next = await self.nextMixEpisode(excluding: currentID)
                if self.item?.id == currentID { self.nextItem = next }
            }
            return
        }
        guard let server else { return }
        let currentKey = current.ratingKey
        if let playlistKey {
            Task { [weak self] in
                guard let items = try? await server.playlistItems(playlistKey),
                      let index = items.firstIndex(where: { $0.ratingKey == currentKey }),
                      self?.item?.ratingKey == currentKey
                else { return }
                self?.nextItem = items[(index + 1)...].first(where: \.isPlayable)
            }
            return
        }
        guard current.type == "episode", let showKey = current.grandparentRatingKey else { return }
        Task { [weak self] in
            guard let episodes = try? await server.allLeaves(showKey),
                  let index = episodes.firstIndex(where: { $0.ratingKey == currentKey }),
                  index + 1 < episodes.count,
                  self?.item?.ratingKey == currentKey
            else { return }
            self?.nextItem = episodes[index + 1]
        }
    }

    private func startUpNext(_ next: PlexItem) {
        upNextTask?.cancel()
        upNextSecondsLeft = 10
        upNextTask = Task { [weak self] in
            for second in stride(from: 10, through: 1, by: -1) {
                self?.upNextSecondsLeft = second
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self?.playNext()
        }
    }

    func cancelUpNext() {
        upNextTask?.cancel()
        upNextTask = nil
        upNextSecondsLeft = nil
    }

    func playNext() {
        cancelUpNext()
        guard let next = nextItem, let current = server else { return }
        let target = mixServer(for: next) ?? current
        let fromStart = isSleepMix
        let leaving = item?.id
        isBuffering = true
        Task {
            do {
                let full = try await target.metadata(next.ratingKey)
                // Pressed twice: one step forward, not two.
                guard item?.id == leaving else { return }
                begin(full, resumeAt: fromStart ? 0 : Double(full.viewOffset ?? 0) / 1000, on: target)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    // MARK: Sleep timer

    private func sleepTick(_ remaining: TimeInterval) {
        defer { updateBedtimeLook() }
        guard sleepTimer.mode == .countdown, sleepTimer.fadeOut, remaining < SleepTimer.fadeDuration else {
            if timerFade != 1 { timerFade = 1 }
            return
        }
        timerFade = max(0, remaining / SleepTimer.fadeDuration)
    }

    private func updateFade() {
        let level = min(timerFade, idleFade)
        if level != fadeLevel { fadeLevel = level }
    }

    private func sleepTimerFired() {
        pause()
        cancelUpNext()
        endStillWatching()
        pausedBySleepTimer = true
        timerFade = 1
        report(state: "paused")
        if idleSeconds >= 120 {
            SleepStats.shared.note(start: bedtimeStart, lastActive: Date().addingTimeInterval(-idleSeconds))
        }
        noteDozedOff()
        if UserDefaults.standard.bool(forKey: Prefs.bedtimeLook) { setBedtimeLevel(1) }
        let action = sleepTimer.endAction
        if action != .pause {
            // Give the server a moment to record the position before the Mac sleeps.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { SystemPower.perform(action) }
        }
    }

    // MARK: Bedtime: "Still watching?", dozing off, the bedtime look

    /// Seconds since anyone touched the Mac, a media key or a remote.
    var idleSeconds: TimeInterval {
        min(IdleMonitor.systemIdleSeconds, -lastActivity.timeIntervalSinceNow)
    }

    /// Input the system's idle time can't see (headphone buttons, remotes), or "I'm Still Here".
    func noteActivity() {
        lastActivity = Date()
        noteAwake()
        if stillWatchingDeadline != nil {
            endStillWatching()
            updateBedtimeLook()
        }
    }

    private func noteAwake() {
        guard let item else { return }
        awakeItem = item
        awakePosition = currentTime
        if !startedWhileIdle.isEmpty { startedWhileIdle = [] }
    }

    /// Runs with every time update while playing.
    private func watchForSleep() {
        let idle = idleSeconds
        if idle < 3 { noteAwake() }
        if let deadline = stillWatchingDeadline {
            if idle < 1.5 {
                endStillWatching()
            } else {
                let left = deadline.timeIntervalSinceNow
                let seconds = max(0, Int(left.rounded(.up)))
                if seconds != stillWatchingLeft { stillWatchingLeft = seconds }
                idleFade = sleepTimer.fadeOut ? max(0, min(1, left / StillWatching.grace)) : 1
                if left <= 0 {
                    sleepTimerFired()
                    return
                }
            }
        } else {
            let minutes = StillWatching.minutes
            if minutes > 0, isPlaying, idle >= Double(minutes * 60) {
                stillWatchingDeadline = Date().addingTimeInterval(StillWatching.grace)
                stillWatchingLeft = Int(StillWatching.grace)
            }
        }
        updateBedtimeLook()
    }

    private func endStillWatching() {
        guard stillWatchingDeadline != nil || stillWatchingLeft != nil else { return }
        stillWatchingDeadline = nil
        stillWatchingLeft = nil
        idleFade = 1
    }

    /// After the sleep timer or "Still watching?" stopped playback with nobody at the Mac: remembers where you
    /// were last awake, and what played on after that.
    private func noteDozedOff() {
        guard !isPrivate, let awake = awakeItem, idleSeconds >= 120 else { return }
        let current = item
        let slept = startedWhileIdle.filter { $0.id != awake.id }
        let record = DozeRecord(
            date: Date(),
            item: JournalItem(awake),
            position: awakePosition,
            itemFinished: awake.id != current?.id,
            sleptThrough: slept.map(JournalItem.init)
        )
        SleepJournal.shared.add(record)
        lastDoze = record
        if let current, slept.contains(where: { $0.id == current.id }) { quietKey = current.ratingKey }

        guard SleptThroughMode.current == .keepUnwatched, let lookup = serverLookup else { return }
        if awake.id == current?.id { seek(to: awakePosition) }
        Task {
            // Once the last position report has reached the server.
            try? await Task.sleep(for: .seconds(3))
            await SleepJournal.shared.keepUnwatched(record) { lookup($0) }
        }
    }

    /// "Back to Where You Dozed Off", on the sleep timer's card.
    func returnToDoze() {
        guard let doze = lastDoze else { return }
        lastDoze = nil
        if doze.item.id == item?.id {
            SleepJournal.shared.remove(doze.id)
            seek(to: doze.position)
            play()
            return
        }
        let lookup = serverLookup
        guard let target = lookup?(doze.item.serverID) ?? server else { return }
        isBuffering = true
        Task {
            let unanswered = SleepJournal.shared.records.first(where: { $0.id == doze.id })?.needsAnswer ?? false
            if unanswered, let lookup {
                await SleepJournal.shared.keepUnwatched(doze) { lookup($0) }
            }
            SleepJournal.shared.remove(doze.id)
            do {
                let full = try await target.metadata(doze.item.ratingKey)
                begin(full, resumeAt: doze.position, on: target)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    /// Dims the picture and warms it up as the sleep timer runs out.
    private func updateBedtimeLook() {
        guard !pausedBySleepTimer else { return }
        var level = 0.0
        if UserDefaults.standard.bool(forKey: Prefs.bedtimeLook) {
            switch sleepTimer.mode {
            case .countdown:
                let ramp = min(600, Double(sleepTimer.chosenMinutes ?? 10) * 60)
                level = 1 - sleepTimer.remaining / max(ramp, 1)
            case .endOfItem where sleepTimer.itemsLeft == 0 && duration > 0:
                level = 1 - (duration - currentTime) / min(600, duration)
            default:
                break
            }
            if let left = stillWatchingLeft { level = max(level, 1 - Double(left) / StillWatching.grace) }
        }
        setBedtimeLevel(level)
    }

    private func setBedtimeLevel(_ value: Double) {
        let level = max(0, min(1, value))
        guard abs(level - bedtimeLevel) > 0.003 || (level == 0 && bedtimeLevel != 0) else { return }
        bedtimeLevel = level
        guard let layer = bedtimeLayer else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.8)
        layer.isHidden = level == 0
        // Multiplying by a warm grey dims the picture and takes the blue out of it.
        layer.backgroundColor = CGColor(
            srgbRed: 1 - 0.40 * level, green: 1 - 0.62 * level, blue: 1 - 0.80 * level, alpha: 1
        )
        CATransaction.commit()
    }

    private func startRequestedSleepTimer(_ request: PlayRequest) {
        if let minutes = request.sleepMinutes, minutes > 0 {
            sleepTimer.start(minutes: minutes)
        } else if let more = request.sleepAfterEpisodes {
            sleepTimer.startEndOfItem(more: more)
        } else if let pending = PlayerRegistry.shared.takePendingSleep() {
            pending.apply(to: sleepTimer)
        }
    }

    // MARK: Sleep Mix

    private func startSleepMix(fallback: PlexServer?) async {
        isSleepMix = true
        isPrivate = true
        guard !(mixShows ?? SleepMix.shared.shows).isEmpty else {
            fail("Your Sleep Mix is empty. Pick a few comfort shows under Sleep Mix first.")
            return
        }
        guard let pick = await nextMixEpisode(excluding: nil), let target = mixServer(for: pick) ?? fallback else {
            fail("Couldn't reach the servers your Sleep Mix shows are on.")
            return
        }
        do {
            let full = try await target.metadata(pick.ratingKey)
            begin(full, resumeAt: 0, on: target)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func mixServer(for item: PlexItem) -> PlexServer? {
        item.serverID.isEmpty ? nil : serverLookup?(item.serverID)
    }

    /// A random episode of a random Sleep Mix show, avoiding ones played recently.
    private func nextMixEpisode(excluding current: String?) async -> PlexItem? {
        for show in (mixShows ?? SleepMix.shared.shows).shuffled() {
            guard let target = serverLookup?(show.serverID) else { continue }
            if mixEpisodes[show.id] == nil,
               let episodes = try? await target.allLeaves(show.ratingKey).filter(\.isPlayable), !episodes.isEmpty
            {
                mixEpisodes[show.id] = episodes
            }
            let mix = SleepMix.shared
            let pool = SleepMix.pool(mixEpisodes[show.id] ?? [], current: current, recent: mixRecent,
                                     blocked: mix.blocked, watchedOnly: mix.watchedOnly)
            guard let pick = pool.randomElement() else { continue }
            mixRecent.append(pick.id)
            if mixRecent.count > 40 { mixRecent.removeFirst(mixRecent.count - 40) }
            return pick
        }
        return nil
    }

    /// Keeps this episode out of the Sleep Mix for good, and moves on to another.
    func neverPlayInMix() {
        guard isSleepMix, let current = item else { return }
        SleepMix.shared.block(current)
        flash("The Sleep Mix won't play this episode again.")
        Task {
            if nextItem == nil { nextItem = await nextMixEpisode(excluding: current.id) }
            playNext()
        }
    }

    // MARK: Window: keep on top, see-through mini player, private viewing

    private func applyWindowLevel() {
        guard let window, !isMiniPlayer else { return }
        window.level = keepOnTop ? .floating : .normal
    }

    func toggleKeepOnTop() {
        keepOnTop.toggle()
        flash(keepOnTop ? "Keep on Top is on" : "Keep on Top is off")
    }

    func setClickThrough(_ on: Bool) {
        guard on != isClickThrough, !on || isMiniPlayer else { return }
        isClickThrough = on
        window?.ignoresMouseEvents = on
        guard on else { return }
        if miniOpacity > 0.85 { miniOpacity = 0.7 }
        flash("Clicks go through to the windows below. Press ⌃⌘L or click Pillowcast in the Dock to undo.")
    }

    func togglePrivate() {
        isPrivate.toggle()
        flash(isPrivate ? "Private: this won't change your watch history" : "Private viewing is off")
    }

    func flash(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(message.count > 50 ? 6 : 3))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: Picture in Picture

    func attach(_ layer: AVPlayerLayer) {
        layer.player = player
        guard pipController == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let controller = AVPictureInPictureController(contentSource: .init(playerLayer: layer))
        controller.delegate = pipDelegate
        pipObservation = controller.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] observed, _ in
            let possible = observed.isPictureInPicturePossible
            onMain { self?.isPiPPossible = possible }
        }
        pipController = controller
    }

    func togglePictureInPicture() {
        guard let pip = pipController else { return }
        if pip.isPictureInPictureActive {
            pip.stopPictureInPicture()
        } else if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
        }
    }

    fileprivate func pipWillStart() {
        isPiPActive = true
    }

    fileprivate func pipDidStart() {
        guard UserDefaults.standard.bool(forKey: Prefs.hideDuringPiP), let window,
              !window.styleMask.contains(.fullScreen) else { return }
        window.orderOut(nil)
    }

    fileprivate func pipDidStop() {
        isPiPActive = false
        if let window, !window.isVisible { window.makeKeyAndOrderFront(nil) }
    }

    fileprivate func pipRestore(_ completion: @escaping (Bool) -> Void) {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        completion(true)
    }

    fileprivate func pipFailed() {
        isPiPActive = false
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Now Playing & media keys

    private func setUpRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ action: @escaping @MainActor (MPRemoteCommandEvent) -> Void) {
            let target = command.addTarget { [weak self] event in
                onMain {
                    // Headphone buttons and remotes don't count as input to the system's idle time.
                    self?.noteActivity()
                    action(event)
                }
                return .success
            }
            remoteTargets.append((command, target))
        }
        add(center.playCommand) { [weak self] _ in self?.play() }
        add(center.pauseCommand) { [weak self] _ in self?.pause() }
        add(center.togglePlayPauseCommand) { [weak self] _ in self?.togglePlayPause() }
        center.skipForwardCommand.preferredIntervals = [30]
        add(center.skipForwardCommand) { [weak self] _ in self?.skip(by: 30) }
        center.skipBackwardCommand.preferredIntervals = [10]
        add(center.skipBackwardCommand) { [weak self] _ in self?.skip(by: -10) }
        add(center.changePlaybackPositionCommand) { [weak self] event in
            if let event = event as? MPChangePlaybackPositionCommandEvent { self?.seek(to: event.positionTime) }
        }
        add(center.nextTrackCommand) { [weak self] _ in self?.playNext() }
    }

    private func updateNowPlaying() {
        guard !isShutDown else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(speed) : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
        if !subtitle.isEmpty { info[MPMediaItemPropertyArtist] = subtitle }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    // MARK: Teardown

    /// Reports the final position and stops the server's transcode for the current item.
    private func finishSession() {
        guard item != nil, let server else { return }
        Self.farewells = [report(state: "stopped")].compactMap { $0 } + Self.farewells.prefix(4)
        if isTranscoding {
            let session = sessionID
            Self.farewells.insert(Task.detached { await server.stopTranscode(session: session) }, at: 0)
        }
    }

    func shutdown() {
        guard !isShutDown else { return }
        PlayerRegistry.shared.remove(self)
        toastTask?.cancel()
        stallTask?.cancel()
        stopRecovery()
        cancelUpNext()
        sleepTimer.cancel()
        finishSession()
        isShutDown = true

        if pipController?.isPictureInPictureActive == true { pipController?.stopPictureInPicture() }
        player.pause()
        player.replaceCurrentItem(with: nil)

        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        playerObservations.forEach { $0.invalidate() }
        itemObservations.forEach { $0.invalidate() }
        pipObservation?.invalidate()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failObserver { NotificationCenter.default.removeObserver(failObserver) }
        sleepObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
        for (command, target) in remoteTargets { command.removeTarget(target) }
        remoteTargets = []

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        onClose?()
    }
}

/// AVKit wants an NSObject delegate; this forwards its callbacks to the controller.
private final class PiPDelegate: NSObject, AVPictureInPictureControllerDelegate {
    weak var owner: PlayerController?

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { [weak self] in self?.owner?.pipWillStart() }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { [weak self] in self?.owner?.pipDidStart() }
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        onMain { [weak self] in self?.owner?.pipDidStop() }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        onMain { [weak self] in self?.owner?.pipFailed() }
    }

    func pictureInPictureController(
        _ controller: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        onMain { [weak self] in
            guard let owner = self?.owner else { return completionHandler(true) }
            owner.pipRestore(completionHandler)
        }
    }
}
