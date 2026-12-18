import AppKit
import SwiftUI

// MARK: - Root

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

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
        .animation(.easeInOut(duration: 0.4), value: screen)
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
    case library(PlexLibrary)
    /// A server's playlists, by the server's machine identifier.
    case playlists(String)
}

struct BrowserView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var selection: SidebarItem? = .home
    @ViewState private var path = NavigationPath()
    @ViewState private var searchText = ""

    private var query: String { searchText.trimmingCharacters(in: .whitespaces) }
    private var isSearching: Bool { query.count >= 2 }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Home", systemImage: "house").tag(SidebarItem.home)
                ForEach(app.servers) { server in
                    Section {
                        serverRows(server)
                    } header: {
                        serverHeader(server)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
            .safeAreaInset(edge: .bottom) { AccountFooter() }
        } detail: {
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
            .background(Theme.background)
        }
        .searchable(text: $searchText, placement: .toolbar, prompt: "Movies, shows, episodes")
        .onChange(of: selection) {
            path = NavigationPath()
            searchText = ""
        }
        .onChange(of: isSearching) { path = NavigationPath() }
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

    @ViewBuilder
    private func page(_ item: SidebarItem) -> some View {
        switch item {
        case .home: HomeView()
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

private struct AccountFooter: View {
    @Environment(AppModel.self) private var app
    @ViewState private var pinProfile: PlexHomeUser?
    @ViewState private var switchError: String?
    @ViewState private var hovering = false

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
    @Environment(AppModel.self) private var app
    @AppStorage(Prefs.quality) private var quality = StreamQuality.original.rawValue
    @AppStorage(Prefs.directPlay) private var directPlay = true
    @AppStorage(Prefs.autoplay) private var autoplay = true
    @AppStorage(Prefs.hideDuringPiP) private var hideDuringPiP = true
    @AppStorage(Prefs.sleepFade) private var sleepFade = true
    @AppStorage(Prefs.sleepAction) private var sleepAction = SleepTimer.EndAction.pause.rawValue
    @AppStorage(Prefs.autoSkipIntro) private var autoSkipIntro = false

    var body: some View {
        Form {
            Section("Playback") {
                Picker("Streaming quality", selection: $quality) {
                    ForEach(StreamQuality.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Toggle("Play files directly when the Mac supports them", isOn: $directPlay)
                Toggle("Play the next episode automatically", isOn: $autoplay)
                Toggle("Skip intros automatically", isOn: $autoSkipIntro)
                Text("Skip Intro and Skip Credits appear when your Plex server has detected them (a Plex Pass feature).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Picture in Picture") {
                Toggle("Hide the player window while in Picture in Picture", isOn: $hideDuringPiP)
            }
            Section("Sleep Timer") {
                Toggle("Fade out the audio over the last minute", isOn: $sleepFade)
                Picker("When the timer ends", selection: $sleepAction) {
                    ForEach(SleepTimer.EndAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
            }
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
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}
