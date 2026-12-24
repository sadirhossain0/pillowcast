import AppKit
import CoreGraphics
import SwiftUI

// MARK: - Input idle time

enum IdleMonitor {
    /// Seconds since the last keyboard, mouse or trackpad input anywhere on the Mac. Reading it needs no permission.
    static var systemIdleSeconds: TimeInterval {
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

// MARK: - Bedtime settings

/// The "Still watching?" check: after this long with no input, ask quietly, then fade out and pause.
enum StillWatching {
    static let choices = [0, 30, 45, 60, 90, 120]
    /// How long the question waits for an answer before pausing.
    static let grace: TimeInterval = 60

    static var minutes: Int { UserDefaults.standard.integer(forKey: Prefs.stillWatching) }

    static func title(_ minutes: Int) -> String {
        minutes == 0 ? "Never" : "After \(SleepTimer.presetTitle(minutes))"
    }
}

/// What happens to episodes that played on while you were probably asleep.
enum SleptThroughMode: String, CaseIterable, Identifiable {
    case ask, keepUnwatched, countAsWatched

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ask: "Ask Me Afterwards"
        case .keepUnwatched: "Keep Them Unwatched"
        case .countAsWatched: "Count Them as Watched"
        }
    }

    static var current: SleptThroughMode {
        SleptThroughMode(rawValue: UserDefaults.standard.string(forKey: Prefs.sleptThrough) ?? "") ?? .ask
    }
}

/// "45 min", "1 hr 15 min".
func minutesText(_ minutes: Int) -> String {
    if minutes < 60 { return "\(minutes) min" }
    let rest = minutes % 60
    return rest == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(rest) min"
}

// MARK: - Where you fell asleep

/// A video as the sleep journal remembers it.
struct JournalItem: Codable, Hashable, Identifiable {
    var serverID: String
    var ratingKey: String
    var showKey: String?
    /// The show's title for an episode, otherwise the video's own.
    var title: String
    var season: Int?
    var episode: Int?
    /// It had been watched before tonight: a rewatch stays watched.
    var wasWatched: Bool

    var id: String { serverID + "/" + ratingKey }

    init(_ item: PlexItem) {
        let isEpisode = item.type == "episode"
        serverID = item.serverID
        ratingKey = item.ratingKey
        showKey = item.grandparentRatingKey
        title = isEpisode ? (item.grandparentTitle ?? item.title) : item.title
        season = isEpisode ? item.parentIndex : nil
        episode = isEpisode ? item.index : nil
        wasWatched = item.isWatched
    }

    /// "S2 E3" for an episode.
    var code: String? {
        guard let episode else { return nil }
        return season.map { "S\($0) E\(episode)" } ?? "E\(episode)"
    }
}

/// One night: where you were last awake, and what played after that.
struct DozeRecord: Codable, Hashable, Identifiable {
    var id = UUID()
    var date: Date
    /// What was playing the last time you touched the Mac…
    var item: JournalItem
    /// …and how many seconds into it.
    var position: Double
    /// `item` played on to its end after you dozed off, so Plex counted it as watched.
    var itemFinished: Bool
    /// Videos that started after you dozed off.
    var sleptThrough: [JournalItem]
    /// You chose what to do about `sleptThrough`.
    var answered = false
    var bannerDismissed = false

    /// There's still a question to ask about the videos you slept through.
    var needsAnswer: Bool {
        !sleptThrough.isEmpty && !answered && SleptThroughMode.current != .countAsWatched
    }

    /// "episodes 4–6", "episode 4", or "the next 2 videos".
    var sleptSummary: String {
        let numbers = sleptThrough.compactMap(\.episode)
        let oneSeason = Set(sleptThrough.map { "\($0.title)|\($0.season ?? -1)" }).count == 1
        if oneSeason, numbers.count == sleptThrough.count, let first = numbers.first, let last = numbers.last {
            if numbers.count == 1 { return "episode \(first)" }
            if first < last, numbers == Array(first...last) { return "episodes \(first)–\(last)" }
            return "episodes " + numbers.map(String.init).joined(separator: ", ")
        }
        return sleptThrough.count == 1 ? "the next video" : "the next \(sleptThrough.count) videos"
    }

    /// "last night", "earlier tonight", "yesterday", "on Tuesday".
    var whenText: String {
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: date)
        if calendar.isDateInToday(date) {
            if hour < 6 { return "last night" }
            return hour >= 18 ? "earlier tonight" : "earlier today"
        }
        if calendar.isDateInYesterday(date) { return hour >= 18 ? "last night" : "yesterday" }
        return "on " + date.formatted(.dateTime.weekday(.wide))
    }
}

/// How long it takes you to fall asleep: from starting to watch (or setting a sleep timer) to the last
/// time you touched the Mac, on nights the sleep timer ended with nobody around. Kept on this Mac only.
@MainActor @Observable
final class SleepStats {
    static let shared = SleepStats()

    struct Night: Codable, Equatable {
        var date: Date
        var minutes: Double
    }

    static let keep = 60
    /// Nights needed before saying anything.
    static let enough = 5
    private static let key = "sleepStats"

    /// Newest first.
    private(set) var nights: [Night] = []

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([Night].self, from: data) { nights = saved }
    }

    /// One a night: falling asleep again within 10 hours replaces the earlier one.
    func note(start: Date, lastActive: Date) {
        let minutes = lastActive.timeIntervalSince(start) / 60
        guard minutes >= 1, minutes <= 6 * 60 else { return }
        if let latest = nights.first, lastActive.timeIntervalSince(latest.date) < 10 * 3600 { nights.removeFirst() }
        nights.insert(Night(date: lastActive, minutes: minutes), at: 0)
        if nights.count > Self.keep { nights.removeLast(nights.count - Self.keep) }
        save()
    }

    func clear() {
        nights = []
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(nights) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    private var recent: [Double] { nights.prefix(30).map(\.minutes) }
    /// The middle of your last 30 nights, in whole minutes; nil until there are `enough`.
    var typicalMinutes: Int? { Self.typical(recent) }
    var suggestedTimer: Int? { Self.suggest(recent) }

    nonisolated static func typical(_ minutes: [Double]) -> Int? {
        guard minutes.count >= enough else { return nil }
        let sorted = minutes.sorted(), mid = sorted.count / 2
        let median = sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
        return Int(median.rounded())
    }

    /// The shortest timer choice that runs at least 10 minutes past when you'd fallen asleep on four nights in five.
    nonisolated static func suggest(_ minutes: [Double], choices: [Int] = [15, 30, 45, 60, 90, 120]) -> Int? {
        guard minutes.count >= enough, let last = choices.last else { return nil }
        let sorted = minutes.sorted()
        let p80 = sorted[Int((Double(sorted.count - 1) * 0.8).rounded())]
        return choices.first { Double($0) >= p80 + 10 } ?? last
    }

    /// "You usually drift off about 24 minutes in."
    var sentence: String? {
        guard let m = typicalMinutes, m >= 1 else { return nil }
        let time = m < 60 ? "\(m) minutes" : m % 60 == 0 ? "\(m / 60) hr" : "\(m / 60) hr \(m % 60) min"
        return "You usually drift off about \(time) in."
    }
}

/// Remembers the nights you dozed off, so Pillowcast can offer to pick up from there.
@MainActor @Observable
final class SleepJournal {
    static let shared = SleepJournal()

    private(set) var records: [DozeRecord] = []
    private static let key = "sleepJournal"
    private static let keepFor: TimeInterval = 14 * 86_400

    private init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([DozeRecord].self, from: data) else { return }
        records = saved.filter { -$0.date.timeIntervalSinceNow < Self.keepFor }
    }

    /// The latest night, for the home screen, until it's dismissed or three days old.
    var bannerRecord: DozeRecord? {
        guard let latest = records.first, !latest.bannerDismissed,
              -latest.date.timeIntervalSinceNow < 3 * 86_400 else { return nil }
        return latest
    }

    /// A doze in this video or, on a show's page, in one of its episodes.
    func record(for item: PlexItem) -> DozeRecord? {
        records.first {
            $0.item.serverID == item.serverID
                && ($0.item.ratingKey == item.ratingKey || (item.type == "show" && $0.item.showKey == item.ratingKey))
        }
    }

    func add(_ record: DozeRecord) {
        records.removeAll { $0.item.id == record.item.id }
        records.insert(record, at: 0)
        if records.count > 12 { records.removeLast(records.count - 12) }
        save()
    }

    func update(_ id: UUID, _ change: (inout DozeRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
        save()
    }

    func remove(_ id: UUID) {
        records.removeAll { $0.id == id }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }

    /// Undoes what playing on while you slept did to your watch history: videos you hadn't seen before go back
    /// to unwatched, and the one you dozed off in resumes where you were last awake.
    func keepUnwatched(_ record: DozeRecord, servers: (String) -> PlexServer?) async {
        for slept in record.sleptThrough where !slept.wasWatched {
            try? await servers(slept.serverID)?.setWatched(slept.ratingKey, false)
        }
        if let server = servers(record.item.serverID) {
            if record.itemFinished, !record.item.wasWatched {
                try? await server.setWatched(record.item.ratingKey, false)
            }
            try? await server.setProgress(record.item.ratingKey, seconds: record.position)
        }
        update(record.id) { $0.answered = true }
    }
}

// MARK: - Sleep Mix

struct MixShow: Codable, Hashable, Identifiable {
    var serverID: String
    var ratingKey: String
    var title: String
    var thumb: String?

    var id: String { serverID + "/" + ratingKey }
}

/// Comfort shows to fall asleep to: random episodes, played privately.
@MainActor @Observable
final class SleepMix {
    static let shared = SleepMix()

    private(set) var shows: [MixShow] = []
    /// The sleep timer a mix starts with (0: none).
    var minutes: Int = UserDefaults.standard.object(forKey: "sleepMixMinutes") as? Int ?? 60 {
        didSet { UserDefaults.standard.set(minutes, forKey: "sleepMixMinutes") }
    }

    private static let key = "sleepMixShows"

    private init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let saved = try? JSONDecoder().decode([MixShow].self, from: data) else { return }
        shows = saved
    }

    func contains(_ item: PlexItem) -> Bool {
        shows.contains { $0.serverID == item.serverID && $0.ratingKey == item.ratingKey }
    }

    func toggle(_ item: PlexItem) {
        guard item.type == "show" else { return }
        if contains(item) {
            shows.removeAll { $0.serverID == item.serverID && $0.ratingKey == item.ratingKey }
        } else {
            shows.append(MixShow(serverID: item.serverID, ratingKey: item.ratingKey, title: item.title, thumb: item.thumb))
        }
        save()
    }

    func remove(_ show: MixShow) {
        shows.removeAll { $0.id == show.id }
        save()
    }

    /// Only episodes already seen: no spoilers, nothing new to stay awake for.
    var watchedOnly: Bool = UserDefaults.standard.object(forKey: "sleepMixWatchedOnly") as? Bool ?? true {
        didSet { UserDefaults.standard.set(watchedOnly, forKey: "sleepMixWatchedOnly") }
    }

    /// Episodes (by id) the mix never plays.
    private(set) var blocked: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "sleepMixBlocked") ?? [])

    func block(_ episode: PlexItem) {
        blocked.insert(episode.id)
        UserDefaults.standard.set(Array(blocked), forKey: "sleepMixBlocked")
    }

    func clearBlocked() {
        blocked = []
        UserDefaults.standard.removeObject(forKey: "sleepMixBlocked")
    }

    /// The episodes of one show the mix may pick from: never a blocked one or the one playing, only watched
    /// ones when `watchedOnly` (unless none are), and not a recent pick while others remain.
    nonisolated static func pool(_ episodes: [PlexItem], current: String?, recent: [String],
                                 blocked: Set<String>, watchedOnly: Bool) -> [PlexItem] {
        var candidates = episodes.filter { $0.id != current && !blocked.contains($0.id) }
        if watchedOnly {
            let watched = candidates.filter(\.isWatched)
            if !watched.isEmpty { candidates = watched }
        }
        let fresh = candidates.filter { !recent.contains($0.id) }
        return fresh.isEmpty ? candidates : fresh
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(shows) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

extension PlayRequest {
    /// Random episodes of one show, one after another.
    static func shuffle(_ show: PlexItem) -> PlayRequest {
        var request = PlayRequest(ratingKey: show.ratingKey, serverID: show.serverID)
        request.shuffleShow = MixShow(serverID: show.serverID, ratingKey: show.ratingKey, title: show.title, thumb: show.thumb)
        // Like the Sleep Mix: random episodes don't touch watch history or Continue Watching.
        request.isPrivate = true
        return request
    }

    static func sleepMix(minutes: Int) -> PlayRequest {
        var request = PlayRequest(ratingKey: "sleep-mix", resume: false)
        request.sleepMix = true
        request.isPrivate = true
        request.sleepMinutes = minutes > 0 ? minutes : nil
        return request
    }
}

// MARK: - Open players

/// A sleep timer setting, from the menus or from a Shortcuts link.
enum SleepCommand: Equatable {
    case minutes(Int)
    /// Stop when this video ends, after this many more episodes.
    case afterEpisodes(Int)
    case off

    @MainActor func apply(to timer: SleepTimer) {
        switch self {
        case .minutes(let minutes): timer.start(minutes: minutes)
        case .afterEpisodes(let more): timer.startEndOfItem(more: more)
        case .off: timer.cancel()
        }
    }

    var confirmation: String {
        switch self {
        case .minutes(let minutes): "Sleep timer set for \(minutesText(minutes))"
        case .afterEpisodes(0): "Stopping when this video ends"
        case .afterEpisodes(let more): "Stopping after \(more) more episode\(more == 1 ? "" : "s")"
        case .off: "Sleep timer off"
        }
    }
}

/// The player windows that are open, for Shortcuts links and the menu bar.
@MainActor @Observable
final class PlayerRegistry {
    static let shared = PlayerRegistry()

    private(set) var players: [PlayerController] = []
    /// A sleep timer from a link that arrived before anything was playing; the next player takes it.
    @ObservationIgnored private var pendingSleep: (command: SleepCommand, date: Date)?

    func add(_ player: PlayerController) {
        if !players.contains(where: { $0 === player }) { players.append(player) }
    }

    func remove(_ player: PlayerController) {
        players.removeAll { $0 === player }
    }

    /// The frontmost player window's controller, else the newest.
    var current: PlayerController? {
        players.first { $0.window?.isKeyWindow == true } ?? players.last
    }

    func setPendingSleep(_ command: SleepCommand) {
        pendingSleep = (command, Date())
    }

    func takePendingSleep() -> SleepCommand? {
        defer { pendingSleep = nil }
        guard let pending = pendingSleep, -pending.date.timeIntervalSinceNow < 120 else { return nil }
        return pending.command
    }

    /// ⌃⌘L: a click-through mini player becomes clickable again; otherwise the mini player turns click-through on.
    /// Works even when the click-through window can't be focused.
    func toggleClickThrough(preferring player: PlayerController?) {
        let stuck = players.filter(\.isClickThrough)
        if !stuck.isEmpty {
            stuck.forEach { $0.setClickThrough(false) }
        } else if let player = player ?? players.last(where: \.isMiniPlayer), player.isMiniPlayer {
            player.setClickThrough(true)
        }
    }

    func endClickThrough() {
        players.filter(\.isClickThrough).forEach { $0.setClickThrough(false) }
    }
}

/// Clicking Pillowcast in the Dock makes a click-through mini player clickable again.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.shared.start()
    }

    /// Quitting while a video plays: Plex hears that it stopped, and where, before Pillowcast goes away.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        PlayerRegistry.shared.players.forEach { $0.shutdown() }
        let farewells = PlayerController.farewells
        guard !farewells.isEmpty else { return .terminateNow }
        var answered = false
        func quit() {
            guard !answered else { return }
            answered = true
            sender.reply(toApplicationShouldTerminate: true)
        }
        Task {
            for farewell in farewells { await farewell.value }
            quit()
        }
        Task {
            // A server that doesn't answer isn't waited for.
            try? await Task.sleep(for: .seconds(2))
            quit()
        }
        return .terminateLater
    }

    /// A downloaded update replaces the app once it has quit.
    func applicationWillTerminate(_ notification: Notification) {
        Updater.shared.installOnQuit()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        PlayerRegistry.shared.endClickThrough()
        return true
    }

    /// pillowcast:// links. Taking them here, rather than with SwiftUI's onOpenURL, stops SwiftUI from
    /// opening a new browsing window for each link.
    func application(_ application: NSApplication, open urls: [URL]) {
        urls.forEach { LinkRouter.shared.open($0) }
    }
}

/// Hands pillowcast:// links to the browsing window, keeping any that arrive before it's ready
/// (a link that launched the app).
@MainActor
final class LinkRouter {
    static let shared = LinkRouter()

    private var pending: [URL] = []
    private var handler: ((URL) -> Void)?

    func open(_ url: URL) {
        if let handler { handler(url) } else { pending.append(url) }
    }

    func setHandler(_ handler: @escaping (URL) -> Void) {
        self.handler = handler
        let waiting = pending
        pending = []
        waiting.forEach(handler)
    }
}

// MARK: - Shortcuts links

/// pillowcast:// links, for Shortcuts ("Open URLs"), Raycast, a browser, or `open` in Terminal.
///
///     pillowcast://play?show=The%20Office          the next episode of a show
///     pillowcast://play?title=Arrival&private=1    a movie, without touching watch history
///     pillowcast://play?show=Friends&sleep=45      …with a 45-minute sleep timer
///     pillowcast://sleep?minutes=45                sleep timer on what's playing
///     pillowcast://sleep?episodes=2                finish this episode, play 2 more, then stop
///     pillowcast://sleep?off                       cancel the sleep timer
///     pillowcast://pause  ·  resume  ·  toggle
///     pillowcast://mix?sleep=60                    start the Sleep Mix
enum ShortcutLink: Equatable {
    case play(query: String, showsOnly: Bool, isPrivate: Bool, sleep: SleepCommand?)
    case sleep(SleepCommand)
    case pause, resume, toggle
    case sleepMix(minutes: Int?)

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "pillowcast",
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var query: [String: String] = [:]
        for item in parts.queryItems ?? [] { query[item.name.lowercased()] = item.value ?? "" }
        let verb = (parts.host ?? parts.path).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let sleep = Self.sleepCommand(query)

        switch verb {
        case "play", "watch":
            let isPrivate = ["", "1", "true", "yes"].contains(query["private"]?.lowercased() ?? "no")
            if let show = query["show"], !show.isEmpty {
                self = .play(query: show, showsOnly: true, isPrivate: isPrivate, sleep: sleep)
            } else if let title = query["title"] ?? query["q"], !title.isEmpty {
                self = .play(query: title, showsOnly: false, isPrivate: isPrivate, sleep: sleep)
            } else {
                return nil
            }
        case "sleep", "timer":
            guard let sleep else { return nil }
            self = .sleep(sleep)
        case "pause": self = .pause
        case "resume": self = .resume
        case "toggle", "playpause", "play-pause": self = .toggle
        case "mix", "sleepmix", "sleep-mix":
            self = .sleepMix(minutes: Int(query["sleep"] ?? query["minutes"] ?? ""))
        default:
            return nil
        }
    }

    private static func sleepCommand(_ query: [String: String]) -> SleepCommand? {
        if query["off"] != nil || query["cancel"] != nil { return .off }
        if let text = query["minutes"] ?? query["sleep"], let minutes = Int(text) {
            return minutes > 0 ? .minutes(min(minutes, 24 * 60)) : .off
        }
        if let text = query["episodes"], let more = Int(text) { return .afterEpisodes(max(0, min(more, 20))) }
        if query["end"] != nil { return .afterEpisodes(0) }
        return nil
    }
}

/// Carries out a pillowcast:// link.
@MainActor
struct ShortcutRunner {
    let app: AppModel
    let openWindow: OpenWindowAction

    func run(_ url: URL) async {
        guard let link = ShortcutLink(url) else {
            app.notice = "Pillowcast doesn't understand the link “\(url.absoluteString)”."
            return
        }
        let players = PlayerRegistry.shared
        switch link {
        case .sleep(let command):
            if let player = players.current {
                command.apply(to: player.sleepTimer)
                player.flash(command.confirmation)
            } else {
                players.setPendingSleep(command)
            }
        case .pause:
            players.current?.pause()
        case .resume:
            players.current?.play()
        case .toggle:
            players.current?.togglePlayPause()
        case .sleepMix(let minutes):
            guard !SleepMix.shared.shows.isEmpty else {
                app.notice = "Your Sleep Mix is empty. Pick a few comfort shows under Sleep Mix first."
                return
            }
            guard await app.waitUntilReady() else { return notReady() }
            openWindow(value: PlayRequest.sleepMix(minutes: minutes ?? SleepMix.shared.minutes))
        case .play(let query, let showsOnly, let isPrivate, let sleep):
            guard await app.waitUntilReady() else { return notReady() }
            guard let item = await app.findForShortcut(query, showsOnly: showsOnly) else {
                app.notice = "Couldn't find “\(query)” on your Plex servers."
                return
            }
            var request = PlayRequest(ratingKey: item.ratingKey, serverID: item.serverID)
            request.isPrivate = isPrivate
            switch sleep {
            case .minutes(let minutes): request.sleepMinutes = minutes
            case .afterEpisodes(let more): request.sleepAfterEpisodes = more
            case .off, nil: break
            }
            openWindow(value: request)
        }
    }

    private func notReady() {
        app.notice = "Pillowcast isn't connected to Plex yet. Sign in, then run the shortcut again."
    }
}

extension AppModel {
    /// Waits, while Pillowcast starts up, until a server is connected. False when that won't happen.
    func waitUntilReady(timeout: TimeInterval = 30) async -> Bool {
        let start = Date()
        while -start.timeIntervalSinceNow < timeout {
            switch phase {
            case .ready where !connectedServers.isEmpty:
                return true
            case .signedOut, .awaitingApproval, .failed:
                return false
            default:
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        return false
    }

    /// What a Shortcuts link means: a show's next episode, or the best-matching title.
    func findForShortcut(_ text: String, showsOnly: Bool) async -> PlexItem? {
        var results: [PlexItem] = []
        for server in connectedServers {
            results += (try? await server.search(text)) ?? []
        }
        if showsOnly { results = results.filter { $0.type == "show" } }
        let wanted = text.lowercased()
        guard let pick = results.first(where: { $0.title.lowercased() == wanted }) ?? results.first else { return nil }
        if pick.isContainer { return await episodeToPlay(in: pick) }
        return pick.isPlayable ? pick : nil
    }
}

// MARK: - "Where you dozed off" actions

@MainActor
enum DozeActions {
    /// Plays from the last moment you were awake. Unless you said they count, the videos you slept through
    /// go back to unwatched first.
    static func resume(_ record: DozeRecord, app: AppModel, openWindow: OpenWindowAction) {
        Task {
            if record.needsAnswer {
                await SleepJournal.shared.keepUnwatched(record) { app.server(id: $0) }
            }
            var request = PlayRequest(ratingKey: record.item.ratingKey, serverID: record.item.serverID)
            request.startAt = record.position
            openWindow(value: request)
            withAnimation(Theme.spring) { SleepJournal.shared.remove(record.id) }
            app.refresh()
        }
    }

    static func keepUnwatched(_ record: DozeRecord, app: AppModel) {
        Task {
            await SleepJournal.shared.keepUnwatched(record) { app.server(id: $0) }
            app.refresh()
        }
    }

    static func countAsWatched(_ record: DozeRecord) {
        withAnimation(Theme.spring) {
            SleepJournal.shared.update(record.id) {
                $0.answered = true
                $0.bannerDismissed = true
            }
        }
    }
}

// MARK: - Views

/// On the home screen the morning after: where you dozed off, and what to do about what played on.
struct DozeBanner: View {
    let record: DozeRecord
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.18))
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 21))
                    .foregroundStyle(Theme.accent)
                    .symbolEffect(.pulse)
            }
            .frame(width: 46, height: 46)

            VStack(alignment: .leading, spacing: 5) {
                Text("You dozed off during \(record.item.title)")
                    .font(.headline)
                Text(details)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if record.needsAnswer {
                    Text("You were probably asleep for \(record.sleptSummary). Keep them unwatched?")
                        .font(.callout)
                } else if record.answered, !record.sleptThrough.isEmpty {
                    Label("Kept \(record.sleptSummary) unwatched", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
                FlowLayout(spacing: 10) {
                    Button { DozeActions.resume(record, app: app, openWindow: openWindow) } label: {
                        Label("Resume from \(formatTime(record.position))", systemImage: "play.fill")
                    }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    if record.needsAnswer {
                        Button("Keep Unwatched") { DozeActions.keepUnwatched(record, app: app) }
                            .buttonStyle(PillButtonStyle())
                        Button("They Count") { DozeActions.countAsWatched(record) }
                            .buttonStyle(PillButtonStyle())
                    }
                }
                .padding(.top, 5)
            }
            .animation(Theme.spring, value: record.answered)

            Spacer(minLength: 0)

            Button {
                withAnimation(Theme.spring) { SleepJournal.shared.update(record.id) { $0.bannerDismissed = true } }
            } label: {
                Image(systemName: "xmark")
                    .font(.callout.weight(.semibold))
                    .padding(6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Dismiss")
        }
        .padding(18)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LinearGradient(
                    colors: [Theme.accent.opacity(0.16), Color.white.opacity(0.035)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Theme.accent.opacity(0.28))
        }
    }

    private var details: String {
        [record.item.code, "around \(formatTime(record.position))", record.whenText]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

/// Go to Sleep: one click for bedtime. It plays the Sleep Mix, or else what you were last watching,
/// with the sleep timer from Bedtime settings and, if chosen there, the screen dimmed.
enum GoToSleep {
    static let timerChoices = [0, 15, 30, 45, 60, 90, 120]

    struct Plan: Equatable {
        /// The Sleep Mix, or this video (from Continue Watching).
        var item: PlexItem?
        var minutes: Int
        var dims: Bool
        /// How many shows the Sleep Mix has (for the summary).
        var mixCount = 0

        var request: PlayRequest {
            var request: PlayRequest
            if let item {
                request = PlayRequest(ratingKey: item.ratingKey, serverID: item.serverID)
                request.sleepMinutes = minutes > 0 ? minutes : nil
            } else {
                request = .sleepMix(minutes: minutes)
            }
            request.startDimmed = dims
            return request
        }

        /// "Your Sleep Mix · 60-minute sleep timer · screen dimmed"
        var summary: String {
            var parts: [String] = []
            if let item {
                if item.type == "episode", let show = item.grandparentTitle {
                    let code = item.parentIndex.map { "S\($0) E\(item.index ?? 0)" }
                    parts.append([show, code].compactMap { $0 }.joined(separator: " "))
                } else {
                    parts.append(item.title)
                }
            } else {
                parts.append("Your Sleep Mix (\(mixCount) \(mixCount == 1 ? "show" : "shows"))")
            }
            parts.append(minutes > 0 ? "\(minutes)-minute sleep timer" : "no sleep timer")
            if dims { parts.append("screen dimmed") }
            return parts.joined(separator: " · ")
        }
    }

    static var minutes: Int {
        UserDefaults.standard.object(forKey: Prefs.goToSleepMinutes) as? Int ?? 60
    }

    @MainActor
    static func plan(continueItems: [PlexItem]) -> Plan? {
        let dims = UserDefaults.standard.bool(forKey: Prefs.goToSleepDims)
        let mixCount = SleepMix.shared.shows.count
        if mixCount > 0 { return Plan(item: nil, minutes: minutes, dims: dims, mixCount: mixCount) }
        guard let item = continueItems.first(where: \.isPlayable) else { return nil }
        return Plan(item: item, minutes: minutes, dims: dims)
    }
}

/// On Home: start bedtime in one click.
struct GoToSleepCard: View {
    let plan: GoToSleep.Plan
    @Environment(\.openWindow) private var openWindow
    // Read so the card updates as Bedtime settings change.
    @AppStorage(Prefs.goToSleepMinutes) private var minutes = 60
    @AppStorage(Prefs.goToSleepDims) private var dims = false
    private let stats = SleepStats.shared

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "bed.double.fill")
                .font(.system(size: 18))
                .foregroundStyle(Theme.accent)
                .frame(width: 40, height: 40)
                .background(Theme.accent.opacity(0.16), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Ready for bed?")
                    .font(.headline)
                Text(current.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                if let sentence = stats.sentence {
                    HStack(spacing: 8) {
                        if let suggested = stats.suggestedTimer, suggested != minutes {
                            Text("\(sentence) A \(suggested)-minute timer would cover most nights.")
                            Button("Use \(suggested) Minutes") { minutes = suggested }
                                .buttonStyle(.link)
                        } else {
                            Text(sentence)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            Button { openWindow(value: current.request) } label: {
                Label("Go to Sleep", systemImage: "moon.zzz.fill")
            }
            .buttonStyle(PillButtonStyle(prominent: true))
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .help("Start bedtime now (⇧⌘S). Change the timer and dimming in Settings → Bedtime.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.06))
        }
        .accessibilityElement(children: .combine)
    }

    private var current: GoToSleep.Plan {
        var plan = plan
        plan.minutes = minutes
        plan.dims = dims
        return plan
    }
}

/// On a title's page: pick up from where you dozed off.
struct DozeResumeButton: View {
    let record: DozeRecord
    let onShowPage: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { DozeActions.resume(record, app: app, openWindow: openWindow) } label: {
            Label(title, systemImage: "moon.zzz.fill")
        }
        .buttonStyle(PillButtonStyle())
        .help("Pick up from the last moment you were awake (\(record.whenText), at \(formatTime(record.position)))")
    }

    private var title: String {
        if onShowPage, let code = record.item.code { return "Dozed Off in \(code)" }
        return "Dozed Off at \(formatTime(record.position))"
    }
}

/// Pick comfort shows; play random episodes from them without touching watch history.
struct SleepMixView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var allShows: [PlexItem] = []
    @ViewState private var loading = true
    @ViewState private var filter = ""

    private var mix: SleepMix { SleepMix.shared }

    private var filtered: [PlexItem] {
        let text = filter.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? allShows : allShows.filter { $0.title.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                header.reveal()
                chosenShows.reveal(delay: 0.05)
                allShowsGrid.reveal(delay: 0.1)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 26)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Sleep Mix")
        .task(id: "\(app.refreshID)|\(app.serversKey)") { await load() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 18) {
                ZStack {
                    Circle().fill(Theme.accentGradient)
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 27))
                        .foregroundStyle(.white)
                        .symbolEffect(.breathe)
                }
                .frame(width: 64, height: 64)
                .shadow(color: Theme.glow.opacity(0.45), radius: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sleep Mix")
                        .font(.system(size: 30, weight: .bold))
                    Text("Random episodes from your comfort shows, played privately, so nothing you fall asleep to touches your watch history or Continue Watching.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 12) {
                Button { openWindow(value: PlayRequest.sleepMix(minutes: mix.minutes)) } label: {
                    Label("Start Sleep Mix", systemImage: "play.fill")
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .disabled(mix.shows.isEmpty)
                Picker("Sleep timer", selection: Binding(get: { mix.minutes }, set: { mix.minutes = $0 })) {
                    Text("No Sleep Timer").tag(0)
                    ForEach(SleepTimer.presets, id: \.self) { minutes in
                        Text("Sleep Timer: \(SleepTimer.presetTitle(minutes))").tag(minutes)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            Toggle(isOn: Binding(get: { mix.watchedOnly }, set: { mix.watchedOnly = $0 })) {
                Text("Only episodes you've seen")
                Text("No spoilers, and nothing new to stay awake for. Shows you haven't watched yet play any episode.")
            }
            .toggleStyle(.switch)
            if !mix.blocked.isEmpty {
                HStack {
                    Label("\(mix.blocked.count) \(mix.blocked.count == 1 ? "episode" : "episodes") left out", systemImage: "nosign")
                        .foregroundStyle(.secondary)
                    Button("Let Them Back In") { mix.clearBlocked() }
                }
            }
        }
    }

    private var chosenShows: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your Comfort Shows")
                .font(.title2.weight(.semibold))
            if mix.shows.isEmpty {
                Text("Pick a few below: the ones you know by heart.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(mix.shows) { show in
                            MixShowChip(show: show) { withAnimation(Theme.spring) { mix.remove(show) } }
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private var allShowsGrid: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Add Shows")
                    .font(.title2.weight(.semibold))
                Spacer()
                TextField("Filter shows", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            if loading, allShows.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
            } else if filtered.isEmpty {
                Text(allShows.isEmpty ? "No TV shows found on your servers." : "No shows match “\(filter)”.")
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 128, maximum: 150), spacing: 18)],
                    alignment: .leading,
                    spacing: 22
                ) {
                    ForEach(filtered) { show in
                        MixPickCard(show: show, chosen: mix.contains(show)) {
                            withAnimation(Theme.spring) { mix.toggle(show) }
                        }
                    }
                }
            }
        }
    }

    private func load() async {
        loading = true
        var shows: [PlexItem] = []
        await withTaskGroup(of: [PlexItem].self) { group in
            for library in app.libraries where library.type == "show" {
                guard let server = app.server(id: library.serverID) else { continue }
                group.addTask {
                    let page = try? await server.libraryItems(
                        section: library.key, sort: LibrarySort.title.rawValue, unwatchedOnly: false, start: 0, size: 600
                    )
                    return page?.items ?? []
                }
            }
            for await batch in group { shows += batch }
        }
        allShows = shows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        loading = false
    }
}

struct MixShowChip: View {
    let show: MixShow
    let remove: () -> Void
    @Environment(AppModel.self) private var app
    @ViewState private var hovering = false

    var body: some View {
        VStack(spacing: 7) {
            Color.clear
                .frame(width: 96, height: 144)
                .overlay { RemoteImage(url: app.server(id: show.serverID)?.imageURL(show.thumb, width: 192, height: 288)) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    Button(action: remove) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .black.opacity(0.6))
                    }
                    .buttonStyle(.plain)
                    .padding(5)
                    .opacity(hovering ? 1 : 0)
                    .help("Remove from Sleep Mix")
                }
                .scaleEffect(hovering ? 1.04 : 1)
            Text(show.title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .frame(width: 96)
        }
        .onHover { inside in withAnimation(Theme.hoverSpring) { hovering = inside } }
    }
}

struct MixPickCard: View {
    let show: PlexItem
    let chosen: Bool
    let toggle: () -> Void
    @Environment(AppModel.self) private var app
    @ViewState private var hovering = false

    var body: some View {
        Button(action: toggle) {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .overlay { RemoteImage(url: app.server(for: show)?.imageURL(show.posterPath, width: 300, height: 450)) }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                chosen ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(hovering ? 0.25 : 0.08)),
                                lineWidth: chosen ? 3 : 1
                            )
                    }
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: chosen ? "checkmark.circle.fill" : "plus.circle.fill")
                            .font(.title2)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, chosen ? Theme.accentDeep : Color.black.opacity(0.55))
                            .contentTransition(.symbolEffect(.replace))
                            .padding(8)
                            .opacity(chosen || hovering ? 1 : 0)
                    }
                    .shadow(color: chosen ? Theme.glow.opacity(0.5) : .clear, radius: 14)
                    .scaleEffect(hovering ? 1.03 : 1)
                Text(show.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(Theme.hoverSpring) { hovering = inside } }
        .animation(Theme.spring, value: chosen)
        .help(chosen ? "Remove from Sleep Mix" : "Add to Sleep Mix")
    }
}
