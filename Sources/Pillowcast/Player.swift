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
    /// How long before the end the volume starts fading.
    static let fadeDuration: TimeInterval = 60

    static func presetTitle(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) Minutes" : minutes % 60 == 0
            ? "\(minutes / 60) Hour\(minutes == 60 ? "" : "s")"
            : "\(minutes / 60)½ Hours"
    }

    private(set) var mode: Mode = .off
    private(set) var remaining: TimeInterval = 0
    private(set) var chosenMinutes: Int?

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
    @ObservationIgnored private var ticker: Task<Void, Never>?

    var isActive: Bool { mode != .off }

    var shortLabel: String {
        switch mode {
        case .off: ""
        case .endOfItem: "End"
        case .countdown: formatTime(remaining.rounded(.up))
        }
    }

    func start(minutes: Int) {
        mode = .countdown
        chosenMinutes = minutes
        remaining = TimeInterval(minutes * 60)
        onTick(remaining)
        startTicker()
    }

    func startEndOfItem() {
        stopTicker()
        mode = .endOfItem
        chosenMinutes = nil
        remaining = 0
        onTick(.infinity)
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
        remaining = 0
        onTick(.infinity)
    }

    func fire() {
        stopTicker()
        mode = .off
        chosenMinutes = nil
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

    /// 1 normally; ramps down to 0 during the sleep timer's last minute.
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

        sleepTimer.isCounting = { [weak self] in self?.player.timeControlStatus == .playing }
        sleepTimer.onTick = { [weak self] remaining in self?.sleepTick(remaining) }
        sleepTimer.onFire = { [weak self] in self?.sleepTimerFired() }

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
        setUpIfNeeded()
        if let url = request.testURL {
            title = url.lastPathComponent.isEmpty ? "Test Stream" : url.lastPathComponent
            subtitle = "Test stream"
            startPlayback(url: url, headers: [:], resumeAt: 0)
            updateNowPlaying()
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
            begin(item, resumeAt: request.resume ? Double(item.viewOffset ?? 0) / 1000 : 0)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private func begin(_ newItem: PlexItem, resumeAt: Double) {
        finishSession()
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

        let part = newItem.media.first?.parts.first
        audioStreams = part?.streams.filter { $0.streamType == 2 } ?? []
        subtitleStreams = part?.streams.filter { $0.streamType == 3 } ?? []
        selectedAudioID = audioStreams.first(where: \.selected)?.id
            ?? audioStreams.first(where: \.isDefault)?.id ?? audioStreams.first?.id
        selectedSubtitleID = subtitleStreams.first(where: \.selected)?.id

        duration = Double(newItem.duration ?? newItem.media.first?.duration ?? 0) / 1000
        currentTime = resumeAt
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
        guard let server, let item else { return }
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
        pendingSeek = resumeAt > 3 ? resumeAt : nil
        player.replaceCurrentItem(with: playerItem)
        // When resuming, wait for the seek so the start of the video doesn't flash by first.
        if pendingSeek == nil { player.play() }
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
            onMain { self?.itemEnded() }
        }
    }

    private func itemStatusChanged(_ status: AVPlayerItem.Status, error: Error?) {
        switch status {
        case .readyToPlay:
            if duration <= 0, let seconds = player.currentItem?.duration.seconds, seconds.isFinite {
                duration = seconds
            }
            if let target = pendingSeek {
                player.seek(
                    to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero
                ) { [weak self] _ in
                    onMain {
                        self?.pendingSeek = nil
                        self?.player.play()
                    }
                }
            }
            updateNowPlaying()
        case .failed:
            // A file that looked playable directly may still trip AVPlayer up: retry once through Plex's transcoder.
            if !isTranscoding, item != nil, !forceTranscode {
                forceTranscode = true
                startStream(at: currentTime)
                return
            }
            fail(error?.localizedDescription ?? "This video couldn't be played.")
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

    private func fail(_ message: String) {
        isBuffering = false
        errorMessage = message
    }

    // MARK: Time & state

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus) {
        isBuffering = status == .waitingToPlayAtSpecifiedRate
        let playing = status != .paused
        guard playing != isPlaying else { return }
        isPlaying = playing
        if playing {
            pausedBySleepTimer = false
            fadeLevel = sleepTimer.mode == .countdown && sleepTimer.fadeOut
                ? min(1, sleepTimer.remaining / SleepTimer.fadeDuration) : 1
        }
        report(state: playing ? "playing" : "paused")
        updateNowPlaying()
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite, pendingSeek == nil, !isScrubbing else { return }
        currentTime = seconds
        updateMarker(at: seconds)
        if isPlaying, Date().timeIntervalSince(lastReport) > 10 { report(state: "playing") }
    }

    // MARK: Skip intro & credits

    private func updateMarker(at seconds: Double) {
        let marker = item?.markers.first { seconds >= $0.start && seconds < $0.end - 0.5 }
        if marker != activeMarker { activeMarker = marker }
        if let marker, marker.isIntro, isPlaying,
           UserDefaults.standard.bool(forKey: Prefs.autoSkipIntro),
           !autoSkippedMarkers.contains(marker.id)
        {
            autoSkippedMarkers.insert(marker.id)
            skipMarker()
        }
    }

    /// True when skipping the credits should go straight to the next episode.
    var markerSkipsToNextEpisode: Bool {
        guard let marker = activeMarker, marker.isCredits, nextItem != nil,
              sleepTimer.mode != .endOfItem else { return false }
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

    private func report(state: String) {
        guard let server, let item else { return }
        lastReport = Date()
        let time = Int(currentTime * 1000), total = Int(duration * 1000)
        let session = sessionID, key = item.ratingKey
        Task.detached {
            await server.reportTimeline(ratingKey: key, state: state, timeMs: time, durationMs: total, session: session)
        }
    }

    private func itemEnded(playNextNow: Bool = false) {
        if let item, let server {
            currentTime = duration
            report(state: "stopped")
            let key = item.ratingKey
            Task.detached { try? await server.setWatched(key, true) }
        }
        if sleepTimer.mode == .endOfItem {
            sleepTimer.fire()
            return
        }
        if playNextNow {
            playNext()
        } else if autoplayNext, let next = nextItem {
            startUpNext(next)
        }
    }

    // MARK: Transport

    func play() {
        if duration > 0, currentTime >= duration - 1 { seek(to: 0) }
        pausedBySleepTimer = false
        player.play()
    }

    func pause() {
        player.pause()
    }

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func seek(to seconds: Double) {
        let upper = duration > 1 ? duration - 1 : max(seconds, 0)
        let target = max(0, min(seconds, upper))
        currentTime = target
        player.seek(
            to: CMTime(seconds: target, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero
        ) { [weak self] _ in
            onMain { self?.updateNowPlaying() }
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
        window.collectionBehavior.remove(.fullScreenPrimary)
        window.collectionBehavior.insert([.canJoinAllSpaces, .fullScreenAuxiliary])

        let aspect = window.contentAspectRatio
        let ratio = aspect.width > 0 && aspect.height > 0 ? aspect.height / aspect.width : 9.0 / 16.0
        let width: CGFloat = 400
        let content = NSRect(x: 0, y: 0, width: width, height: (width * ratio).rounded())
        let size = window.frameRect(forContentRect: content).size
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let origin = NSPoint(x: visible.maxX - size.width - 20, y: visible.minY + 20)
        window.setFrame(NSRect(origin: origin, size: size), display: true, animate: true)
    }

    func exitMiniPlayer() {
        guard let window, isMiniPlayer else { return }
        window.level = .normal
        window.collectionBehavior.remove([.canJoinAllSpaces, .fullScreenAuxiliary])
        window.collectionBehavior.insert(.fullScreenPrimary)
        // Grow the window first: the normal player's larger minimum size only applies once it's out of mini mode.
        if let frame = frameBeforeMini {
            window.setFrame(frame, display: true, animate: true)
        }
        frameBeforeMini = nil
        isMiniPlayer = false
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
        let position = currentTime
        Task {
            try? await server.selectStreams(partID: part.id, audioID: id, subtitleID: nil)
            restartStream(at: position)
        }
    }

    func selectSubtitle(_ id: Int?) {
        guard id != selectedSubtitleID, let server, let part = item?.media.first?.parts.first else { return }
        selectedSubtitleID = id
        let position = currentTime
        Task {
            try? await server.selectStreams(partID: part.id, audioID: nil, subtitleID: id ?? 0)
            restartStream(at: position)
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
        guard let next = nextItem, let server else { return }
        isBuffering = true
        Task {
            do {
                let full = try await server.metadata(next.ratingKey)
                begin(full, resumeAt: Double(full.viewOffset ?? 0) / 1000)
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    // MARK: Sleep timer

    private func sleepTick(_ remaining: TimeInterval) {
        guard sleepTimer.mode == .countdown, sleepTimer.fadeOut, remaining < SleepTimer.fadeDuration else {
            if fadeLevel != 1 { fadeLevel = 1 }
            return
        }
        fadeLevel = max(0, remaining / SleepTimer.fadeDuration)
    }

    private func sleepTimerFired() {
        player.pause()
        cancelUpNext()
        pausedBySleepTimer = true
        fadeLevel = 1
        report(state: "paused")
        let action = sleepTimer.endAction
        if action != .pause {
            // Give the server a moment to record the position before the Mac sleeps.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { SystemPower.perform(action) }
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
            let target = command.addTarget { event in
                onMain { action(event) }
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
        report(state: "stopped")
        if isTranscoding {
            let session = sessionID
            Task.detached { await server.stopTranscode(session: session) }
        }
    }

    func shutdown() {
        guard !isShutDown else { return }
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
