import AppKit
import SwiftUI

// MARK: - Root

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var showsBedtimeSetup = false

    var body: some View {
        ZStack {
            switch app.phase {
            case .signedOut, .awaitingApproval:
                SignInView().transition(.opacity)
            case .ready:
                BrowserView().transition(.opacity.combined(with: .scale(scale: 1.02)))
            case .failed(let message):
                FailureView(message: message).transition(.opacity)
            case .starting, .loading:
                StatusView(message: loadingMessage).transition(.opacity)
            }
        }
        .overlay(alignment: .bottomTrailing) { UpdateBanner() }
        .animation(.easeInOut(duration: 0.4), value: screen)
        // Once, after signing in: choose how bedtime works.
        .onChange(of: app.phase == .ready, initial: true) { _, ready in
            guard ready, !UserDefaults.standard.bool(forKey: Prefs.didBedtimeSetup) else { return }
            UserDefaults.standard.set(true, forKey: Prefs.didBedtimeSetup)
            showsBedtimeSetup = true
        }
        .sheet(isPresented: $showsBedtimeSetup) { BedtimeSetupSheet() }
        .task {
            // A test launch (`--play-url`) only plays that URL and stays signed out,
            // so it never reads the saved Plex sign-in. SwiftUI may run this task more than once.
            if let url = Self.testURL {
                app.phase = .signedOut
                guard !Self.didOpenTestStream else { return }
                Self.didOpenTestStream = true
                // SwiftUI ignores openWindow until the first window has finished appearing.
                try? await Task.sleep(for: .milliseconds(400))
                openWindow(value: PlayRequest(ratingKey: "test", resume: false, testURL: url))
                return
            }
            await app.bootstrap()
        }
        .onAppear {
            let runner = ShortcutRunner(app: app, openWindow: openWindow)
            LinkRouter.shared.setHandler { url in Task { await runner.run(url) } }
        }
        .alert("Pillowcast", isPresented: Binding(
            get: { app.notice != nil },
            set: { if !$0 { app.notice = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.notice ?? "")
        }
    }

    /// Which screen is showing. A new loading message isn't a new screen.
    private var screen: Int {
        switch app.phase {
        case .starting, .loading: 0
        case .signedOut, .awaitingApproval: 1
        case .ready: 2
        case .failed: 3
        }
    }

    private var loadingMessage: String? {
        if case .loading(let message) = app.phase { message } else { nil }
    }

    /// `Pillowcast --play-url <url>` opens the player on any URL, without Plex. Handy for testing.
    private static let testURL: URL? = {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--play-url"), flag + 1 < args.count else { return nil }
        return URL(string: args[flag + 1])
    }()
    private static var didOpenTestStream = false
}

struct StatusView: View {
    let message: String?

    var body: some View {
        VStack(spacing: 24) {
            AppMark(size: 84, floats: true)
            VStack(spacing: 12) {
                ProgressView().controlSize(.small)
                if let message {
                    Text(message)
                        .foregroundStyle(.secondary)
                        .id(message)
                        .transition(.opacity.combined(with: .offset(y: 6)))
                }
            }
            .animation(.easeInOut(duration: 0.3), value: message)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NightBackdrop())
    }
}

struct SignInView: View {
    @Environment(AppModel.self) private var app

    private var approvalURL: URL? {
        if case .awaitingApproval(let url) = app.phase { url } else { nil }
    }

    var body: some View {
        VStack(spacing: 28) {
            AppMark(size: 112, floats: true).reveal()

            VStack(spacing: 10) {
                Text("Pillowcast")
                    .font(.system(size: 46, weight: .bold, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.white, Theme.accent], startPoint: .top, endPoint: .bottom))
                Text("Your Plex library on the Mac, made for falling asleep to.")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .reveal(delay: 0.08)

            HStack(spacing: 8) {
                FeatureChip(symbol: "moon.zzz.fill", title: "Sleep timer")
                FeatureChip(symbol: "pip.fill", title: "Picture in Picture")
                FeatureChip(symbol: "forward.fill", title: "Skip intros")
                FeatureChip(symbol: "server.rack", title: "All your servers")
            }
            .reveal(delay: 0.16)

            ZStack {
                if let url = approvalURL {
                    waiting(url)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.94).combined(with: .opacity),
                            removal: .opacity
                        ))
                } else {
                    signInButton.transition(.opacity)
                }
            }
            .animation(Theme.spring, value: approvalURL)
            .reveal(delay: 0.24)
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NightBackdrop())
    }

    private var signInButton: some View {
        VStack(spacing: 14) {
            Button { app.signIn() } label: {
                Label("Sign In with Plex", systemImage: "person.crop.circle.fill")
                    .font(.headline)
                    .frame(minWidth: 220)
                    .padding(.vertical, 2)
            }
            .buttonStyle(PillButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)

            Text("You sign in on plex.tv in your browser. Pillowcast never sees your password,\nand remembers you after that.")
                .font(.caption)
                .multilineTextAlignment(.center)
                .foregroundStyle(.tertiary)
        }
    }

    private func waiting(_ url: URL) -> some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.small)
            Text("Finish signing in in your browser")
                .font(.headline)
            Text("Pillowcast carries on by itself once you allow it on plex.tv.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Open the Sign-In Page Again") { NSWorkspace.shared.open(url) }
                    .buttonStyle(PillButtonStyle())
                Button("Cancel") { app.cancelSignIn() }
                    .buttonStyle(PillButtonStyle())
            }
            .padding(.top, 2)
        }
        .padding(24)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.1)))
    }
}

private struct FeatureChip: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(Theme.accent)
            Text(title)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(.white.opacity(0.07), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
    }
}

struct FailureView: View {
    let message: String
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(Theme.accentGradient)
                .symbolEffect(.pulse, options: .repeating.speed(0.5))
                .reveal()
            VStack(spacing: 8) {
                Text("Something went wrong")
                    .font(.title2.weight(.semibold))
                Text(message)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
            .reveal(delay: 0.06)
            HStack(spacing: 10) {
                Button { Task { await app.retry() } } label: {
                    Label("Try Again", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                Button("Sign Out") { app.signOut() }
                    .buttonStyle(PillButtonStyle())
            }
            .padding(.top, 6)
            .reveal(delay: 0.12)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NightBackdrop())
    }
}

// MARK: - Browser

enum SidebarItem: Hashable {
    case home
    case sleepMix
    case library(PlexLibrary)
    /// A server's playlists, by the server's machine identifier.
    case playlists(String)
}

struct BrowserView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var selection: SidebarItem? = .home
    @ViewState private var path = NavigationPath()
    @ViewState private var searchText = ""
    @FocusState private var searchFocused: Bool
    @ViewState private var columns: NavigationSplitViewVisibility = .all
    /// Below this width (a window tiled to half the screen) the sidebar tucks away; the toolbar button brings it back.
    private static let sidebarWidth: CGFloat = 820
    @ViewState private var isNarrow = false
    /// Sidebar pages to go back to, newest last.
    @ViewState private var earlierPages: [SidebarItem?] = []
    /// Where Forward goes, newest last: a pushed page (the whole path then) or a sidebar page.
    @ViewState private var laterSteps: [HistoryStep] = []
    /// Set while Back or Forward changes the path or sidebar, so the change isn't recorded as new navigation.
    @ViewState private var moving: HistoryMove?

    private enum HistoryStep {
        case path(NavigationPath)
        case page(SidebarItem?)
    }

    private enum HistoryMove { case back, forward }

    private var query: String { searchText.trimmingCharacters(in: .whitespaces) }
    private var isSearching: Bool { query.count >= 2 }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            List(selection: $selection) {
                Label("Home", systemImage: "house").tag(SidebarItem.home)
                Label("Sleep Mix", systemImage: "moon.stars").tag(SidebarItem.sleepMix)
                ForEach(app.servers) { server in
                    Section {
                        serverRows(server)
                    } header: {
                        serverHeader(server)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 230, max: 320)
            .safeAreaInset(edge: .bottom) { AccountFooter() }
        } detail: {
            VStack(spacing: 0) {
                if Theme.look != .sidebar {
                    TopBar(selection: selection ?? .home) { item in
                        if item == selection {
                            // Already there: back to its first page.
                            path = NavigationPath()
                            searchText = ""
                        } else {
                            selection = item
                        }
                    }
                }
                NavigationStack(path: $path) {
                    ZStack {
                        if isSearching {
                            SearchResultsView(query: query)
                                .transition(.opacity)
                        } else {
                            page(selection ?? .home)
                                .id(selection)
                                .transition(.opacity.combined(with: .offset(y: 10)))
                        }
                    }
                    .animation(.easeInOut(duration: 0.25), value: selection)
                    .animation(.easeInOut(duration: 0.2), value: isSearching)
                    .navigationDestination(for: PlexItem.self) { ItemPage(item: $0) }
                    .navigationDestination(for: ActorRoute.self) { ActorView(route: $0) }
                }
            }
            .background(Theme.background)
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Movies, shows, episodes")
        .searchFocused($searchFocused)
        .modifier(ManageDialogs(app: app))
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.sidebarWidth } action: { narrow in
            // Only when crossing the line, so showing the sidebar by hand in a narrow window sticks.
            guard narrow != isNarrow else { return }
            isNarrow = narrow
            showOrHideSidebar()
        }
        .onChange(of: Theme.look) { showOrHideSidebar() }
        .onChange(of: selection) { old, _ in
            switch moving {
            case .back:
                laterSteps.append(.page(old))
            case .forward:
                earlierPages.append(old)
            case nil:
                earlierPages.append(old)
                if earlierPages.count > 50 { earlierPages.removeFirst() }
                laterSteps.removeAll()
            }
            // Leaving a pushed page this way isn't a step back, so Forward mustn't lead to it.
            moving = path.isEmpty ? nil : .forward
            path = NavigationPath()
            searchText = ""
            updateNavigation()
        }
        .onChange(of: path) { old, new in
            if moving == nil {
                if new.count < old.count {
                    // The toolbar's back button, or Back.
                    laterSteps.append(.path(old))
                } else {
                    laterSteps.removeAll()
                }
            }
            moving = nil
            updateNavigation()
        }
        .onChange(of: isSearching) {
            path = NavigationPath()
            updateNavigation()
        }
        .onAppear {
            if Theme.look != .sidebar { columns = .detailOnly }
            let navigation = BrowserNavigation.shared
            navigation.back = { goBack() }
            navigation.forward = { goForward() }
            navigation.home = {
                searchText = ""
                if selection == .home { path = NavigationPath() } else { selection = .home }
            }
            navigation.search = { searchFocused = true }
            navigation.startWatchingGestures()
            updateNavigation()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { app.refresh() } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, value: app.refreshID)
                }
                .help("Refresh (⌘R)")
            }
        }
    }

    /// Only the Sidebar look has one, and only when there's room.
    private func showOrHideSidebar() {
        withAnimation(.easeInOut(duration: 0.25)) {
            columns = isNarrow || Theme.look != .sidebar ? .detailOnly : .all
        }
    }

    private func goBack() {
        if !path.isEmpty {
            path.removeLast()
        } else if isSearching {
            searchText = ""
        } else {
            while let previous = earlierPages.popLast() {
                guard previous != selection else { continue }
                moving = .back
                selection = previous
                break
            }
        }
        updateNavigation()
    }

    private func goForward() {
        switch laterSteps.popLast() {
        case .path(let later):
            moving = .forward
            path = later
        case .page(let later):
            guard later != selection else { return goForward() }
            moving = .forward
            selection = later
        case nil:
            break
        }
        updateNavigation()
    }

    private func updateNavigation() {
        let navigation = BrowserNavigation.shared
        let back = !path.isEmpty || isSearching || !earlierPages.isEmpty
        if navigation.canGoBack != back { navigation.canGoBack = back }
        if navigation.canGoForward != !laterSteps.isEmpty { navigation.canGoForward = !laterSteps.isEmpty }
    }

    @ViewBuilder
    private func page(_ item: SidebarItem) -> some View {
        switch item {
        case .home: HomeView()
        case .sleepMix: SleepMixView()
        case .library(let library): LibraryView(library: library)
        case .playlists(let serverID): PlaylistsView(serverID: serverID)
        }
    }

    @ViewBuilder
    private func serverRows(_ server: ServerState) -> some View {
        if server.isOnline {
            ForEach(server.libraries) { library in
                Label(library.title, systemImage: library.type == "movie" ? "film" : "tv")
                    .tag(SidebarItem.library(library))
                    .contextMenu { ManageLibraryButtons(library: library) }
            }
            Label("Playlists", systemImage: "list.and.film")
                .tag(SidebarItem.playlists(server.id))
        } else if server.isConnecting {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("Connecting…").foregroundStyle(.secondary)
            }
        } else {
            Button {
                Task { await app.reconnect(server.id) }
            } label: {
                Label("Offline — Try Again", systemImage: "arrow.clockwise")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(server.error ?? "This server didn't answer.")
        }
    }

    private func serverHeader(_ server: ServerState) -> some View {
        HStack(spacing: 6) {
            Text(server.name).lineLimit(1)
            if !server.resource.owned {
                Text("SHARED")
                    .font(.system(size: 8, weight: .heavy))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.white.opacity(0.1), in: Capsule())
            }
            Spacer(minLength: 4)
            Circle()
                .fill(server.isOnline ? Color.green : (server.isConnecting ? Color.orange : Color.gray))
                .frame(width: 7, height: 7)
                .shadow(color: server.isOnline ? .green.opacity(0.7) : .clear, radius: 3)
                .help(server.isOnline ? "Connected" : (server.isConnecting ? "Connecting" : "Offline"))
        }
    }
}

/// The Top 10 and Ember looks: what the sidebar has, along the top.
private struct TopBar: View {
    let selection: SidebarItem
    let open: (SidebarItem) -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 14) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Theme.look == .ember ? 8 : 2) {
                    button("Home", .home)
                    button("Sleep Mix", .sleepMix)
                    ForEach(app.servers) { server in
                        if server.isOnline {
                            ForEach(server.libraries) { library in
                                button(named(library.title, on: server), .library(library))
                                    .contextMenu { ManageLibraryButtons(library: library) }
                            }
                            button(named("Playlists", on: server), .playlists(server.id))
                        }
                    }
                }
                .padding(.leading, 24)
            }
            AccountFooter()
                .frame(width: 240)
        }
        .background(Theme.look == .ember ? Theme.background : Theme.bar)
    }

    private func named(_ title: String, on server: ServerState) -> String {
        app.hasSeveralServers ? "\(title) · \(server.name)" : title
    }

    private func button(_ title: String, _ item: SidebarItem) -> some View {
        let chosen = item == selection
        let pill = Theme.look == .ember
        return Button { open(item) } label: {
            Text(title)
                .font(.callout.weight(chosen ? .bold : .semibold))
                .foregroundStyle(pill && chosen ? Color.black : Color.white.opacity(chosen ? 1 : 0.75))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, pill ? 16 : 12)
                .padding(.vertical, 9)
                .background(pill ? (chosen ? Theme.accent : Theme.surface) : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct AccountFooter: View {
    @Environment(AppModel.self) private var app
    @ViewState private var pinProfile: PlexHomeUser?
    @ViewState private var switchError: String?
    @ViewState private var hovering = false
    @ViewState private var hoveringSettings = false

    private var name: String { app.activeProfile?.title ?? app.user?.displayName ?? "Signed in" }

    private var serverSummary: String {
        let online = app.servers.filter(\.isOnline).count
        switch app.servers.count {
        case 0: return "No servers"
        case 1: return app.servers[0].name
        default:
            return online == app.servers.count ? "\(online) servers" : "\(online) of \(app.servers.count) servers online"
        }
    }

    private var offline: [ServerState] { app.servers.filter { !$0.isOnline && !$0.isConnecting } }

    var body: some View {
        HStack(spacing: 6) {
            accountMenu
            // Settings, without hunting for the app menu or knowing ⌘,.
            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 46)
                    .background(
                        Color.white.opacity(hoveringSettings ? 0.09 : 0.04),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveringSettings = $0 }
            .animation(.easeOut(duration: 0.15), value: hoveringSettings)
            .help("Settings (⌘,)")
        }
        .padding(10)
        .sheet(item: $pinProfile) { profile in
            ProfilePINSheet(profile: profile)
        }
        .alert(
            "Couldn't switch profile",
            isPresented: Binding(get: { switchError != nil }, set: { if !$0 { switchError = nil } })
        ) {
            Button("OK") { switchError = nil }
        } message: {
            Text(switchError ?? "")
        }
    }

    private var accountMenu: some View {
        Menu {
            if app.profiles.count > 1 {
                Section("Switch Profile") {
                    ForEach(app.profiles) { profile in
                        let isActive = profile.uuid == app.activeProfile?.uuid
                        Button {
                            if profile.isProtected {
                                pinProfile = profile
                            } else {
                                Task {
                                    do { try await app.switchProfile(to: profile, pin: nil) } catch {
                                        switchError = error.localizedDescription
                                    }
                                }
                            }
                        } label: {
                            Label(
                                profile.title,
                                systemImage: isActive ? "checkmark" : (profile.isProtected ? "lock.fill" : "person.crop.circle")
                            )
                        }
                        .disabled(isActive)
                    }
                }
            }
            if !offline.isEmpty {
                Section("Offline Servers") {
                    ForEach(offline) { server in
                        Button("Reconnect to \(server.name)") { Task { await app.reconnect(server.id) } }
                    }
                }
            }
            Divider()
            SettingsLink { Text("Settings…") }
            Button("Check for Updates…") { Updater.shared.checkFromMenu() }
            Button("Sign Out") { app.signOut() }
        } label: {
            HStack(spacing: 10) {
                Text(String(name.prefix(1)).uppercased())
                    .font(.callout.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(width: 30, height: 30)
                    .background(Theme.accentGradient, in: Circle())
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(serverSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(8)
            .background(
                Color.white.opacity(hovering ? 0.09 : 0.04),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.snappy, value: serverSummary)
    }
}

/// Asks for a protected profile's PIN, which the person types themselves.
private struct ProfilePINSheet: View {
    let profile: PlexHomeUser
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var pin = ""
    @ViewState private var error: String?
    @ViewState private var working = false
    @ViewState private var shakes = 0

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 26))
                .foregroundStyle(Theme.accentGradient)
                .symbolEffect(.bounce, value: shakes)
            Text("Enter the PIN for \(profile.title)")
                .font(.title3.weight(.semibold))
            SecureField("PIN", text: $pin)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .frame(width: 160)
                .onSubmit(submit)
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .transition(.opacity)
            }
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Switch") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(pin.isEmpty || working)
            }
        }
        .padding(28)
        .frame(width: 320)
        .animation(.easeOut(duration: 0.2), value: error)
    }

    private func submit() {
        guard !pin.isEmpty, !working else { return }
        working = true
        error = nil
        Task {
            do {
                try await app.switchProfile(to: profile, pin: pin)
                dismiss()
            } catch {
                self.error = error.localizedDescription
                shakes += 1
                pin = ""
            }
            working = false
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    var body: some View {
        TabView {
            LookSettings()
                .tabItem { Label("Look", systemImage: "paintpalette") }
            PlaybackSettings()
                .tabItem { Label("Playback", systemImage: "play.rectangle") }
            BedtimeSettings()
                .tabItem { Label("Bedtime", systemImage: "moon.zzz") }
            AccountSettings()
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
            ServerSettings()
                .tabItem { Label("Server", systemImage: "server.rack") }
            UpdateSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
        }
        .frame(width: 540)
    }
}

private struct LookSettings: View {
    var body: some View {
        Form {
            Picker("Look", selection: Binding(get: { LookStore.shared.look }, set: { LookStore.shared.look = $0 })) {
                ForEach(Look.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.radioGroup)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PlaybackSettings: View {
    @AppStorage(Prefs.quality) private var quality = StreamQuality.original.rawValue
    @AppStorage(Prefs.directPlay) private var directPlay = true
    @AppStorage(Prefs.autoplay) private var autoplay = true
    @AppStorage(Prefs.hideDuringPiP) private var hideDuringPiP = true
    @AppStorage(Prefs.autoSkipIntro) private var autoSkipIntro = true
    @AppStorage(Prefs.autoSkipCredits) private var autoSkipCredits = true
    @AppStorage(Prefs.keepOnTop) private var keepOnTop = false
    @AppStorage(Prefs.miniOpacity) private var miniOpacity = 1.0
    @AppStorage(Prefs.subtitleSize) private var subtitleSize = SubtitleSize.medium.rawValue
    @AppStorage(Prefs.menuBarControls) private var menuBarControls = true

    var body: some View {
        Form {
            Section {
                Picker("Streaming quality", selection: $quality) {
                    ForEach(StreamQuality.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Play files directly when the Mac supports them", isOn: $directPlay)
                Toggle("Play the next episode automatically", isOn: $autoplay)
                Toggle("Skip intros automatically", isOn: $autoSkipIntro)
                Toggle("Skip credits automatically", isOn: $autoSkipCredits)
                Picker("Subtitle size", selection: $subtitleSize) {
                    ForEach(SubtitleSize.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text("Playback")
            } footer: {
                Text("Skip Intro and Skip Credits appear when your Plex server has detected them (a Plex Pass feature).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Keep new player windows on top of other windows", isOn: $keepOnTop)
                Picker("Mini player", selection: $miniOpacity) {
                    ForEach(PlayerController.miniOpacities, id: \.self) { Text(opacityTitle($0)).tag($0) }
                }
                Toggle("Hide the player window while in Picture in Picture", isOn: $hideDuringPiP)
                Toggle("Show controls in the menu bar", isOn: $menuBarControls)
            } header: {
                Text("Windows")
            } footer: {
                Text("Picture in Picture always floats above other windows. The mini player can also let clicks through to the windows below it (⌃⌘L). The menu bar moon plays, pauses and sets the sleep timer without finding the window.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Shown once after signing in: the few bedtime choices that matter most. All of them are in Settings → Bedtime too.
private struct BedtimeSetupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Prefs.goToSleepMinutes) private var minutes = 60
    @AppStorage(Prefs.goToSleepDims) private var dims = false
    @AppStorage(Prefs.sleepFade) private var fade = true
    @AppStorage(Prefs.sleepFadeMinutes) private var fadeMinutes = 3
    @AppStorage(Prefs.hideSubtitlesWhenSleeping) private var hideSubtitles = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Theme.accentGradient)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Set up bedtime")
                        .font(.title2.weight(.semibold))
                    Text("You can change these any time in Settings → Bedtime.")
                        .foregroundStyle(.secondary)
                }
            }
            .padding([.horizontal, .top], 24)

            Form {
                Picker("Go to Sleep starts a sleep timer of", selection: $minutes) {
                    ForEach(GoToSleep.timerChoices, id: \.self) { Text($0 == 0 ? "None" : "\($0) minutes").tag($0) }
                }
                Toggle("Start Go to Sleep with the screen dimmed", isOn: $dims)
                Toggle("Fade the sound out as the timer runs out", isOn: $fade)
                Picker("Fade over the last", selection: $fadeMinutes) {
                    ForEach(SleepTimer.fadeChoices, id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
                }
                .disabled(!fade)
                Toggle("Turn subtitles off when a sleep timer starts", isOn: $hideSubtitles)
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Text("Tip: add comfort shows to your Sleep Mix, and Go to Sleep plays them at random.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 24)
        }
        .frame(width: 520)
    }
}

private struct BedtimeSettings: View {
    @AppStorage(Prefs.sleepFade) private var sleepFade = true
    @AppStorage(Prefs.sleepAction) private var sleepAction = SleepTimer.EndAction.pause.rawValue
    @AppStorage(Prefs.stillWatching) private var stillWatching = 60
    @AppStorage(Prefs.bedtimeLook) private var bedtimeLook = true
    @AppStorage(Prefs.sleptThrough) private var sleptThrough = SleptThroughMode.ask.rawValue
    @AppStorage(Prefs.sleepFadeMinutes) private var fadeMinutes = 3
    @AppStorage(Prefs.hideSubtitlesWhenSleeping) private var hideSubtitles = false
    @AppStorage(Prefs.goToSleepMinutes) private var goToSleepMinutes = 60
    @AppStorage(Prefs.goToSleepDims) private var goToSleepDims = false

    var body: some View {
        Form {
            Section {
                Picker("Sleep timer", selection: $goToSleepMinutes) {
                    ForEach(GoToSleep.timerChoices, id: \.self) { Text($0 == 0 ? "None" : "\($0) minutes").tag($0) }
                }
                Toggle("Start with the screen dimmed", isOn: $goToSleepDims)
                SleepStatsRow()
            } header: {
                Text("Go to Sleep")
            } footer: {
                Text("The Go to Sleep button on Home plays your Sleep Mix, or what you were last watching if the mix is empty.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Sleep Timer") {
                Toggle("Fade out the audio as the timer runs out", isOn: $sleepFade)
                Toggle("Dim and warm the picture as the timer runs out", isOn: $bedtimeLook)
                Picker("Fade the sound over the last", selection: $fadeMinutes) {
                    ForEach(SleepTimer.fadeChoices, id: \.self) { Text($0 == 1 ? "1 minute" : "\($0) minutes").tag($0) }
                }
                .disabled(!sleepFade)
                Toggle("Turn subtitles off when a sleep timer starts", isOn: $hideSubtitles)
                Picker("When the timer ends", selection: $sleepAction) {
                    ForEach(SleepTimer.EndAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
            }
            Section {
                Picker("Ask “Still watching?”", selection: $stillWatching) {
                    ForEach(StillWatching.choices, id: \.self) { Text(StillWatching.title($0)).tag($0) }
                }
                Picker("Episodes that play while you're asleep", selection: $sleptThrough) {
                    ForEach(SleptThroughMode.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } header: {
                Text("Falling Asleep")
            } footer: {
                Text("With no keyboard or mouse input for that long, Pillowcast asks quietly, then fades out and pauses. It remembers where you dozed off, so you can pick up from there.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                ShortcutExample(title: "Next episode of a show", link: "pillowcast://play?show=The%20Office")
                ShortcutExample(title: "…with a 45-minute sleep timer", link: "pillowcast://play?show=The%20Office&sleep=45")
                ShortcutExample(title: "Sleep timer on what's playing", link: "pillowcast://sleep?minutes=45")
                ShortcutExample(title: "Stop after 2 more episodes", link: "pillowcast://sleep?episodes=2")
                ShortcutExample(title: "Start the Sleep Mix", link: "pillowcast://mix")
            } header: {
                Text("Shortcuts")
            } footer: {
                Text("In the Shortcuts app, add an “Open URLs” action with one of these links. Add &private=1 to play without touching your watch history; pillowcast://pause and pillowcast://resume work too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ShortcutExample: View {
    let title: String
    let link: String
    @ViewState private var copied = false

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Text(link)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(link, forType: .string)
                    withAnimation { copied = true }
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        withAnimation { copied = false }
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.borderless)
                .help("Copy link")
            }
        } label: {
            Text(title)
        }
    }
}

private struct AccountSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Form {
            Section {
                LabeledContent("Signed in as", value: app.user?.displayName ?? "Not signed in")
                if app.profiles.count > 1, let profile = app.activeProfile {
                    LabeledContent("Profile", value: profile.title)
                }
                ForEach(app.servers) { server in
                    LabeledContent(
                        server.name,
                        value: server.isOnline ? "Connected" : (server.isConnecting ? "Connecting…" : "Offline")
                    )
                }
                if app.user != nil || !app.servers.isEmpty {
                    Button("Sign Out", role: .destructive) { app.signOut() }
                }
            } header: {
                Text("Account")
            } footer: {
                Text("Your sign-in is kept in your Mac's keychain, so Pillowcast remembers you.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Updates

/// A small card in the corner once a downloaded update is ready.
private struct UpdateBanner: View {
    @ViewState private var dismissed: String?
    @ViewState private var showingNotes = false

    var body: some View {
        if let version = Updater.shared.readyVersion, dismissed != version {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pillowcast \(version) is ready").font(.headline)
                    Text("It installs when you quit.").font(.caption).foregroundStyle(.secondary)
                }
                if let notes = Updater.shared.releaseNotes {
                    Button("What's New") { showingNotes.toggle() }
                        .popover(isPresented: $showingNotes, arrowEdge: .top) { ReleaseNotesView(version: version, notes: notes) }
                }
                Button("Restart to Update") { Updater.shared.installAndRelaunch() }
                    .buttonStyle(.borderedProminent)
                Button {
                    dismissed = version
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Hide until next time")
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

/// The release's notes from GitHub, in a popover over the update banner.
private struct ReleaseNotesView: View {
    let version: String
    let notes: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("What's new in \(version)").font(.headline)
                ForEach(Array(notes.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                    Text(Self.format(line))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(18)
        }
        .frame(width: 380)
        .frame(maxHeight: 420)
    }

    /// One line of Markdown: headings in bold, list markers as bullets, inline links and emphasis kept.
    private static func format(_ line: String) -> AttributedString {
        var text = line.trimmingCharacters(in: .whitespaces)
        var heading = false
        while text.hasPrefix("#") { text.removeFirst(); heading = true }
        text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("- ") || text.hasPrefix("* ") { text = "•  " + text.dropFirst(2) }
        var result = (try? AttributedString(markdown: text)) ?? AttributedString(text)
        if heading { result.font = .headline }
        return result
    }
}

private struct UpdateSettings: View {
    @AppStorage(Prefs.autoUpdate) private var autoUpdate = true

    var body: some View {
        Form {
            Section {
                Toggle("Download and install updates automatically", isOn: $autoUpdate)
                LabeledContent("Version", value: Updater.currentVersion)
                HStack {
                    Text(status)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let version = Updater.shared.readyVersion {
                        Button("Restart to Update to \(version)") { Updater.shared.installAndRelaunch() }
                    } else {
                        Button("Check Now") { Updater.shared.checkFromMenu() }
                            .disabled(isBusy)
                    }
                }
            } footer: {
                Text("Pillowcast checks GitHub for a new version a few times a day, downloads it in the background, and installs it when you quit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var isBusy: Bool {
        switch Updater.shared.phase {
        case .checking, .downloading: true
        default: false
        }
    }

    private var status: String {
        switch Updater.shared.phase {
        case .idle: "Not checked yet"
        case .checking: "Checking…"
        case .downloading(let version): "Downloading \(version)…"
        case .ready(let version): "Version \(version) is ready"
        case .upToDate: "Up to date"
        case .failed(let message): message
        }
    }
}

/// Settings → Bedtime: what Pillowcast has learned about how long you take to fall asleep.
private struct SleepStatsRow: View {
    private let stats = SleepStats.shared

    var body: some View {
        let n = stats.nights.count
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(stats.sentence ?? "Learning how long you take to fall asleep")
                Text(n < SleepStats.enough
                     ? "After \(SleepStats.enough) nights that end with the sleep timer, Home suggests a timer length. \(n) so far. Kept on this Mac only."
                     : "From your last \(min(n, 30)) nights that ended with the sleep timer. Kept on this Mac only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if n > 0 { Button("Forget") { stats.clear() } }
        }
    }
}
