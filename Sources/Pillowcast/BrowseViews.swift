import AppKit
import SwiftUI

// MARK: - Root

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch app.phase {
            case .starting:
                StatusView(message: nil)
            case .signedOut, .awaitingApproval:
                SignInView()
            case .loading(let message):
                StatusView(message: message)
            case .choosingServer:
                ServerPickerView()
            case .ready:
                BrowserView()
            case .failed(let message):
                FailureView(message: message)
            }
        }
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
        VStack(spacing: 16) {
            AppMark(size: 72)
            ProgressView().controlSize(.small)
            if let message {
                Text(message).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NightBackdrop())
    }
}

struct SignInView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 26) {
            AppMark(size: 104)

            VStack(spacing: 8) {
                Text("Pillowcast")
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                Text("Your Plex library on the Mac, with a sleep timer\nand picture in picture.")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }

            if case .awaitingApproval(let url) = app.phase {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser")
                        .font(.headline)
                    Text("Pillowcast carries on by itself once you allow it on plex.tv.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button("Open the Sign-In Page Again") { NSWorkspace.shared.open(url) }
                        Button("Cancel") { app.cancelSignIn() }
                    }
                    .padding(.top, 2)
                }
                .padding(22)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                VStack(spacing: 12) {
                    Button {
                        app.signIn()
                    } label: {
                        Text("Sign In with Plex")
                            .font(.headline)
                            .frame(minWidth: 220)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)

                    Text("You sign in on plex.tv in your browser. Pillowcast never sees your password.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NightBackdrop())
    }
}

struct FailureView: View {
    let message: String
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(Theme.accent)
            Text("Something went wrong")
                .font(.title2.weight(.semibold))
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: 10) {
                Button("Try Again") { Task { await app.retry() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                if !app.servers.isEmpty {
                    Button("Choose Another Server") { app.chooseServer() }
                }
                Button("Sign Out") { app.signOut() }
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NightBackdrop())
    }
}

struct ServerPickerView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 6) {
                Text("Choose a Server")
                    .font(.largeTitle.weight(.bold))
                if let user = app.user {
                    Text("Signed in as \(user.displayName)").foregroundStyle(.secondary)
                }
            }

            ScrollView {
                VStack(spacing: 10) {
                    ForEach(app.servers) { server in
                        ServerRow(server: server)
                    }
                }
                .padding(4)
            }
            .frame(maxWidth: 460, maxHeight: 380)
            .fixedSize(horizontal: false, vertical: true)

            Button("Sign Out") { app.signOut() }
                .buttonStyle(.link)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(NightBackdrop())
    }
}

private struct ServerRow: View {
    let server: PlexResource
    @Environment(AppModel.self) private var app
    @ViewState private var hovering = false

    var body: some View {
        Button {
            Task { await app.connect(to: server) }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "server.rack")
                    .font(.title2)
                    .foregroundStyle(Theme.accent)
                    .frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name).font(.headline)
                    Text(server.owned ? "Your server" : "Shared with you")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Circle()
                    .fill(server.presence ? Color.green : Color.gray)
                    .frame(width: 8, height: 8)
                    .help(server.presence ? "Online" : "Last seen offline")
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .background(Color.white.opacity(hovering ? 0.1 : 0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Browser

enum SidebarItem: Hashable {
    case home
    case library(PlexLibrary)
}

struct BrowserView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var selection: SidebarItem? = .home
    @ViewState private var path = NavigationPath()
    @ViewState private var searchText = ""

    private var isSearching: Bool { searchText.trimmingCharacters(in: .whitespaces).count >= 2 }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Label("Home", systemImage: "house").tag(SidebarItem.home)
                Section("Libraries") {
                    ForEach(app.libraries) { library in
                        Label(library.title, systemImage: library.type == "movie" ? "film" : "tv")
                            .tag(SidebarItem.library(library))
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 300)
            .safeAreaInset(edge: .bottom) { AccountFooter() }
        } detail: {
            NavigationStack(path: $path) {
                Group {
                    if isSearching {
                        SearchResultsView(query: searchText.trimmingCharacters(in: .whitespaces))
                    } else {
                        switch selection ?? .home {
                        case .home: HomeView()
                        case .library(let library): LibraryView(library: library).id(library.key)
                        }
                    }
                }
                .navigationDestination(for: PlexItem.self) { ItemDetailView(item: $0) }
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
                Button { app.refresh() } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                    .help("Refresh (⌘R)")
            }
        }
    }
}

private struct AccountFooter: View {
    @Environment(AppModel.self) private var app
    @ViewState private var pinProfile: PlexHomeUser?
    @ViewState private var switchError: String?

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
            if app.servers.count > 1 {
                Section("Switch Server") {
                    ForEach(app.servers) { server in
                        Button(server.name) { Task { await app.connect(to: server) } }
                            .disabled(server.clientIdentifier == app.server?.machineID)
                    }
                }
            }
            Button("Sign Out") { app.signOut() }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "server.rack")
                    .foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(app.server?.name ?? "Not connected")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if let user = app.user {
                        Text(user.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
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

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 26))
                .foregroundStyle(Theme.accent)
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
                pin = ""
            }
            working = false
        }
    }
}

// MARK: - Home

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var hubs: [PlexHub] = []
    @ViewState private var loading = true
    @ViewState private var error: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 34) {
                ForEach(hubs) { hub in
                    HubRow(hub: hub)
                }
            }
            .padding(.vertical, 26)
        }
        .overlay {
            if hubs.isEmpty {
                if loading {
                    ProgressView()
                } else {
                    ContentUnavailableView(
                        "Nothing Here Yet",
                        systemImage: "moon.stars",
                        description: Text(error ?? "Add movies or shows to your Plex libraries and they'll show up here.")
                    )
                }
            }
        }
        .navigationTitle("Home")
        .task(id: app.refreshID) { await load() }
    }

    private func load() async {
        guard let server = app.server else { return }
        do {
            let video = Set(["movie", "show", "season", "episode"])
            hubs = try await server.homeHubs().compactMap { hub in
                let items = hub.items.filter { video.contains($0.type) }
                return items.isEmpty ? nil : PlexHub(title: hub.title, identifier: hub.identifier, items: items)
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}

struct HubRow: View {
    let hub: PlexHub

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(hub.title)
                .font(.title2.weight(.semibold))
                .padding(.horizontal, 30)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(hub.items) { item in
                        if hub.isContinueWatching {
                            ContinueCard(item: item).frame(width: 300)
                        } else {
                            NavigationLink(value: item) { PosterCard(item: item) }
                                .buttonStyle(.plain)
                                .frame(width: 150)
                                .contextMenu { ItemContextMenu(item: item) }
                        }
                    }
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 8)
            }
        }
    }
}

// MARK: - Library grid

enum LibrarySort: String, CaseIterable, Identifiable {
    case title = "titleSort"
    case added = "addedAt:desc"
    case released = "originallyAvailableAt:desc"
    case rating = "audienceRating:desc"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .title: "Title"
        case .added: "Recently Added"
        case .released: "Release Date"
        case .rating: "Rating"
        }
    }
}

struct PosterGrid: View {
    let items: [PlexItem]
    var onReachEnd: (() -> Void)? = nil

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 24)],
            alignment: .leading,
            spacing: 30
        ) {
            ForEach(items) { item in
                NavigationLink(value: item) { PosterCard(item: item) }
                    .buttonStyle(.plain)
                    .contextMenu { ItemContextMenu(item: item) }
                    .onAppear {
                        if item.id == items.last?.id { onReachEnd?() }
                    }
            }
        }
        .padding(30)
    }
}

struct LibraryView: View {
    let library: PlexLibrary
    @Environment(AppModel.self) private var app
    @AppStorage("librarySort") private var sortRaw = LibrarySort.title.rawValue
    @AppStorage("libraryUnwatchedOnly") private var unwatchedOnly = false
    @ViewState private var items: [PlexItem] = []
    @ViewState private var total = 0
    @ViewState private var loading = false
    @ViewState private var error: String?
    @ViewState private var generation = 0

    private static let pageSize = 120

    var body: some View {
        ScrollView {
            PosterGrid(items: items) { Task { await loadMore() } }
            if loading, !items.isEmpty {
                ProgressView().padding(.bottom, 30)
            }
        }
        .overlay {
            if items.isEmpty {
                if loading {
                    ProgressView()
                } else {
                    ContentUnavailableView(
                        unwatchedOnly ? "All Caught Up" : "Empty Library",
                        systemImage: unwatchedOnly ? "checkmark.circle" : "film.stack",
                        description: Text(error ?? (unwatchedOnly ? "Everything here has been watched." : "This library has no items yet."))
                    )
                }
            }
        }
        .navigationTitle(library.title)
        .navigationSubtitle(total > 0 ? "\(total) \(library.type == "movie" ? "movies" : "shows")" : "")
        .toolbar {
            ToolbarItem {
                Menu {
                    Picker("Sort By", selection: $sortRaw) {
                        ForEach(LibrarySort.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Unwatched Only", isOn: $unwatchedOnly)
                } label: {
                    Label("Sort and Filter", systemImage: "line.3.horizontal.decrease.circle")
                }
                .help("Sort and filter")
            }
        }
        .task(id: "\(library.key)|\(sortRaw)|\(unwatchedOnly)") { await reload() }
    }

    private func reload() async {
        generation += 1
        items = []
        total = 0
        error = nil
        await loadPage(start: 0, generation: generation)
    }

    private func loadMore() async {
        guard !loading, items.count < total else { return }
        await loadPage(start: items.count, generation: generation)
    }

    private func loadPage(start: Int, generation token: Int) async {
        guard let server = app.server else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await server.libraryItems(
                section: library.key, sort: sortRaw, unwatchedOnly: unwatchedOnly,
                start: start, size: Self.pageSize
            )
            guard token == generation else { return }
            let known = Set(items.map(\.ratingKey))
            items += page.items.filter { !known.contains($0.ratingKey) }
            total = page.total
        } catch {
            if token == generation { self.error = error.localizedDescription }
        }
    }
}

struct SearchResultsView: View {
    let query: String
    @Environment(AppModel.self) private var app
    @ViewState private var results: [PlexItem] = []
    @ViewState private var loading = false

    var body: some View {
        ScrollView {
            PosterGrid(items: results)
        }
        .overlay {
            if results.isEmpty {
                if loading {
                    ProgressView()
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .navigationTitle("Search")
        .task(id: query) {
            // Wait for a pause in typing before asking the server.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let server = app.server else { return }
            loading = true
            let found = (try? await server.search(query)) ?? []
            guard !Task.isCancelled else { return }
            results = found
            loading = false
        }
    }
}

// MARK: - Detail

struct ItemDetailView: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var full: PlexItem?
    @ViewState private var nextEpisode: PlexItem?

    private var shown: PlexItem { full ?? item }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                hero
                if let summary = shown.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.body)
                        .lineSpacing(3)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: 760, alignment: .leading)
                        .padding(.horizontal, 36)
                }
                credits
                if shown.type == "show" {
                    SeasonsSection(show: shown)
                } else if shown.type == "season" {
                    EpisodeList(parentKey: shown.ratingKey)
                }
            }
            .padding(.bottom, 44)
        }
        .background(Theme.background)
        .navigationTitle(shown.cardTitle)
        .task(id: "\(item.ratingKey)|\(app.refreshID)") { await load() }
    }

    private func load() async {
        guard let server = app.server else { return }
        if let detailed = try? await server.metadata(item.ratingKey) { full = detailed }
        if shown.isContainer { nextEpisode = await app.episodeToPlay(in: shown) }
    }

    // MARK: Hero

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(height: 470)
                .overlay { RemoteImage(url: app.server?.imageURL(shown.backdropPath, width: 1920, height: 1080)) }
                .clipped()
                .overlay(
                    LinearGradient(
                        colors: [Theme.background.opacity(0.15), Theme.background.opacity(0.75), Theme.background],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(
                    LinearGradient(colors: [Theme.background.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
                )

            HStack(alignment: .bottom, spacing: 28) {
                artwork
                VStack(alignment: .leading, spacing: 10) {
                    if let eyebrow {
                        Text(eyebrow)
                            .font(.headline)
                            .foregroundStyle(Theme.accent)
                    }
                    Text(shown.title)
                        .font(.system(size: 34, weight: .bold))
                        .lineLimit(2)
                    if !metaLine.isEmpty {
                        Text(metaLine).foregroundStyle(.secondary)
                    }
                    if !shown.genres.isEmpty {
                        Text(shown.genres.prefix(4).joined(separator: " · "))
                            .font(.callout)
                            .foregroundStyle(.tertiary)
                    }
                    actions.padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 36)
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if shown.type == "episode" {
            Color.clear
                .frame(width: 320, height: 180)
                .overlay { RemoteImage(url: app.server?.imageURL(shown.landscapePath, width: 640, height: 360)) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
        } else {
            Color.clear
                .frame(width: 200, height: 300)
                .overlay { RemoteImage(url: app.server?.imageURL(shown.posterPath, width: 400, height: 600)) }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 16, y: 8)
        }
    }

    private var eyebrow: String? {
        switch shown.type {
        case "episode": [shown.grandparentTitle, shown.episodeCode].compactMap { $0 }.joined(separator: " · ")
        case "season": shown.parentTitle
        default: nil
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        if shown.type == "episode", let aired = shown.airDateText {
            parts.append(aired)
        } else if let year = shown.year {
            parts.append(String(year))
        }
        if let rating = shown.contentRating { parts.append(rating) }
        if shown.type == "show", let seasons = shown.childCount {
            parts.append("\(seasons) season\(seasons == 1 ? "" : "s")")
        }
        if shown.isPlayable, let length = shown.durationText { parts.append(length) }
        if let score = shown.audienceRating ?? shown.rating { parts.append(String(format: "★ %.1f", score)) }
        if let resolution = shown.media.first?.videoResolution {
            parts.append(resolution.lowercased() == "4k" ? "4K" : resolution.uppercased().hasSuffix("P") ? resolution : resolution + "p")
        }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        let launcher = PlayLauncher(app: app, openWindow: openWindow)
        HStack(spacing: 10) {
            if shown.isPlayable {
                Button {
                    launcher.play(shown)
                } label: {
                    Label(shown.progress != nil ? "Resume" : "Play", systemImage: "play.fill")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)

                if shown.progress != nil {
                    Button { launcher.play(shown, resume: false) } label: {
                        Label("From Beginning", systemImage: "arrow.counterclockwise")
                    }
                }
            } else if let episode = nextEpisode {
                Button {
                    launcher.play(episode)
                } label: {
                    Label(
                        "\(episode.progress != nil ? "Resume" : "Play") \(episode.episodeCode ?? "")",
                        systemImage: "play.fill"
                    )
                    .frame(minWidth: 90)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }

            Button {
                Task { await app.setWatched(shown, !shown.isWatched) }
            } label: {
                Label(shown.isWatched ? "Watched" : "Mark Watched",
                      systemImage: shown.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .help(shown.isWatched ? "Mark as unwatched" : "Mark as watched")

            if shown.type == "episode", let remaining = shown.remainingText {
                Text(remaining)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
        .controlSize(.large)
    }

    @ViewBuilder
    private var credits: some View {
        let directors = shown.directors.prefix(3)
        let cast = shown.cast.prefix(6)
        if !directors.isEmpty || !cast.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if !directors.isEmpty {
                    Text("Directed by ").foregroundStyle(.tertiary) + Text(directors.joined(separator: ", "))
                }
                if !cast.isEmpty {
                    Text("Starring ").foregroundStyle(.tertiary) + Text(cast.joined(separator: ", "))
                }
            }
            .font(.callout)
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 36)
        }
    }
}

// MARK: - Seasons and episodes

struct SeasonsSection: View {
    let show: PlexItem
    @Environment(AppModel.self) private var app
    @ViewState private var seasons: [PlexItem] = []
    @ViewState private var selected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons) { season in
                            SeasonChip(season: season, isSelected: season.ratingKey == selected) {
                                selected = season.ratingKey
                            }
                        }
                    }
                    .padding(.horizontal, 36)
                }
            } else if let only = seasons.first {
                Text(only.title)
                    .font(.title3.weight(.semibold))
                    .padding(.horizontal, 36)
            }

            if let selected {
                EpisodeList(parentKey: selected).id(selected)
            }
        }
        .task(id: "\(show.ratingKey)|\(app.refreshID)") {
            guard let server = app.server else { return }
            seasons = (try? await server.children(show.ratingKey)) ?? seasons
            if selected == nil || !seasons.contains(where: { $0.ratingKey == selected }) {
                selected = (seasons.first { $0.unwatchedCount != nil && ($0.index ?? 0) > 0 } ?? seasons.first)?.ratingKey
            }
        }
    }
}

private struct SeasonChip: View {
    let season: PlexItem
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(season.title)
                if season.isWatched {
                    Image(systemName: "checkmark").font(.caption2.weight(.bold))
                }
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .foregroundStyle(isSelected ? Color.black : Color.primary)
            .background(isSelected ? Theme.accent : Color.white.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct EpisodeList: View {
    let parentKey: String
    @Environment(AppModel.self) private var app
    @ViewState private var episodes: [PlexItem] = []

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(episodes) { episode in
                EpisodeRow(episode: episode)
            }
        }
        .padding(.horizontal, 24)
        .task(id: "\(parentKey)|\(app.refreshID)") {
            guard let server = app.server else { return }
            episodes = (try? await server.children(parentKey)) ?? episodes
        }
    }
}

struct EpisodeRow: View {
    let episode: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var hovering = false

    private var details: String {
        [episode.durationText, episode.airDateText, episode.remainingText]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }

    var body: some View {
        Button {
            PlayLauncher(app: app, openWindow: openWindow).play(episode)
        } label: {
            HStack(alignment: .top, spacing: 18) {
                Color.clear
                    .frame(width: 224, height: 126)
                    .overlay { RemoteImage(url: app.server?.imageURL(episode.thumb, width: 448, height: 252)) }
                    .overlay(alignment: .bottom) {
                        if let progress = episode.progress { ProgressStrip(value: progress) }
                    }
                    .overlay {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 40))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.black, .white.opacity(0.92))
                            .shadow(radius: 6)
                            .opacity(hovering ? 1 : 0)
                    }
                    .overlay(alignment: .topTrailing) { ItemBadge(item: episode) }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 6) {
                    Text("\(episode.index.map { "\($0). " } ?? "")\(episode.title)")
                        .font(.headline)
                        .lineLimit(2)
                    if !details.isEmpty {
                        Text(details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let summary = episode.summary, !summary.isEmpty {
                        Text(summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                }
                .padding(.top, 2)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.white.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu { ItemContextMenu(item: episode) }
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
            Section("Account") {
                LabeledContent("Signed in as", value: app.user?.displayName ?? "Not signed in")
                LabeledContent("Server", value: app.server?.name ?? "Not connected")
                if app.server != nil || app.user != nil {
                    Button("Sign Out", role: .destructive) { app.signOut() }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}
