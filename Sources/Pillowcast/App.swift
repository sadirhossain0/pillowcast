import AppKit
import SwiftUI

/// SwiftUI's `State` property wrapper. Recent SDKs make the `@State` spelling a macro whose
/// plugin ships only with full Xcode, so a Mac with just the Command Line Tools can't build it.
/// Reaching the wrapper through this alias builds the same way everywhere.
typealias ViewState<Value> = SwiftUI.State<Value>

/// UserDefaults keys shared by the settings window and the player.
enum Prefs {
    static let quality = "streamQuality"
    static let directPlay = "preferDirectPlay"
    static let autoplay = "autoplayNext"
    static let hideDuringPiP = "hideWindowDuringPiP"
    static let sleepFade = "sleepFadeOut"
    static let sleepAction = "sleepEndAction"
    static let volume = "playerVolume"
    static let autoSkipIntro = "autoSkipIntro"
    static let autoSkipCredits = "autoSkipCredits"
    static let stillWatching = "stillWatchingMinutes"
    static let bedtimeLook = "bedtimeLook"
    static let sleptThrough = "sleptThroughEpisodes"
    static let keepOnTop = "keepPlayerOnTop"
    static let miniOpacity = "miniPlayerOpacity"
    static let autoUpdate = "updateAutomatically"
    static let sleepFadeMinutes = "sleepFadeMinutes"
    static let subtitleSize = "subtitleSize"
    static let hideSubtitlesWhenSleeping = "hideSubtitlesWhenSleeping"
    static let menuBarControls = "showMenuBarControls"
    static let goToSleepMinutes = "goToSleepMinutes"
    static let goToSleepDims = "goToSleepDimsScreen"
    static let didBedtimeSetup = "didBedtimeSetup"
    static let look = "look"

    /// The app used to be called Nightcap, with a different bundle ID and so a separate settings file.
    /// Copies those settings (Plex device ID, last server, preferences) over once.
    static func migrateFromNightcap() {
        let defaults = UserDefaults.standard
        let flag = "migratedFromNightcap"
        guard let bundleID = Bundle.main.bundleIdentifier, !defaults.bool(forKey: flag) else { return }
        defaults.set(true, forKey: flag)
        guard let old = defaults.persistentDomain(forName: "app.nightcap.player") else { return }
        let current = defaults.persistentDomain(forName: bundleID) ?? [:]
        for (key, value) in old where current[key] == nil {
            defaults.set(value, forKey: key)
        }
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            quality: StreamQuality.original.rawValue,
            directPlay: true,
            autoplay: true,
            hideDuringPiP: true,
            sleepFade: true,
            sleepAction: SleepTimer.EndAction.pause.rawValue,
            volume: 1.0,
            autoSkipIntro: true,
            autoSkipCredits: true,
            stillWatching: 60,
            bedtimeLook: true,
            sleptThrough: SleptThroughMode.ask.rawValue,
            keepOnTop: false,
            miniOpacity: 1.0,
            autoUpdate: true,
            sleepFadeMinutes: 3,
            subtitleSize: 100,
            hideSubtitlesWhenSleeping: false,
            menuBarControls: true,
        ])
    }
}

@main
struct PillowcastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @ViewState private var model: AppModel
    @AppStorage(Prefs.menuBarControls) private var menuBarControls = true

    init() {
        Prefs.migrateFromNightcap()
        Prefs.registerDefaults()
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        WindowGroup("Pillowcast", id: "main") {
            RootView()
                .environment(model)
                // Small enough to tile to half of even a 1280-point screen.
                .frame(minWidth: 620, minHeight: 480)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1240, height: 820)
        // pillowcast:// links are taken by AppDelegate, so no window is opened for them.
        .handlesExternalEvents(matching: [])
        .commands {
            PlaybackCommands()
            GoCommands()
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updater.shared.checkFromMenu() }
            }
            CommandGroup(after: .toolbar) {
                Button("Refresh") { model.refresh() }
                    .keyboardShortcut("r")
                    .disabled(model.phase != .ready)
            }
        }

        WindowGroup("Now Playing", id: "player", for: PlayRequest.self) { $request in
            if let request {
                PlayerWindowView(request: request)
                    .environment(model)
                    .tint(Theme.accent)
                    .preferredColorScheme(.dark)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 720)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])

        // Play, pause and the sleep timer from the menu bar, without finding the window in the dark.
        MenuBarExtra("Pillowcast", systemImage: "moon.stars", isInserted: $menuBarControls) {
            MenuBarControls()
                .environment(model)
        }

        Settings {
            SettingsView()
                .environment(model)
                .tint(Theme.accent)
        }
    }
}
