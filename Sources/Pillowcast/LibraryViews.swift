import SwiftUI

// MARK: - Shared pieces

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

/// A grid of posters that fade and settle into place as they scroll into view.
struct PosterGrid: View {
    let items: [PlexItem]
    var onReachEnd: (() -> Void)? = nil

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 26)],
            alignment: .leading,
            spacing: 32
        ) {
            ForEach(items) { item in
                NavigationLink(value: item) { PosterCard(item: item) }
                    .buttonStyle(.plain)
                    .contextMenu { ItemContextMenu(item: item) }
                    .scrollTransition(.animated(.smooth(duration: 0.35))) { content, phase in
                        content
                            .opacity(phase.isIdentity ? 1 : 0.25)
                            .scaleEffect(phase.isIdentity ? 1 : 0.93)
                            .offset(y: phase == .bottomTrailing ? 14 : 0)
                    }
                    .onAppear {
                        if item.id == items.last?.id { onReachEnd?() }
                    }
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
    }
}

/// Shimmering poster shapes while a grid loads.
struct GridSkeleton: View {
    var aspect: CGFloat = 2 / 3

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 26)],
            alignment: .leading,
            spacing: 32
        ) {
            ForEach(0..<18, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 9) {
                    Shimmer()
                        .aspectRatio(aspect, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    Shimmer().frame(width: 110, height: 11).clipShape(Capsule())
                    Shimmer().frame(width: 60, height: 9).clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 24)
        .allowsHitTesting(false)
    }
}

/// A page's large title, with a count underneath that rolls when it changes.
struct PageHeader<Accessory: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 30, weight: .bold))
                    .lineLimit(1)
                Text(subtitle.isEmpty ? " " : subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(.snappy, value: subtitle)
            }
            Spacer(minLength: 12)
            accessory()
        }
        .padding(.horizontal, 32)
        .padding(.top, 20)
    }
}

extension PageHeader where Accessory == EmptyView {
    init(title: String, subtitle: String = "") {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// The top of a collection, playlist or actor page: soft artwork behind a poster and title.
struct BannerHeader<Actions: View>: View {
    let title: String
    var eyebrow: String? = nil
    var subtitle: String = ""
    var summary: String? = nil
    var artURL: URL? = nil
    var posterURL: URL? = nil
    var posterAspect: CGFloat = 2 / 3
    var circular = false
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(height: 340)
                .overlay {
                    RemoteImage(url: artURL ?? posterURL)
                        .blur(radius: artURL == nil ? 50 : 0)
                        .opacity(artURL == nil ? 0.55 : 0.8)
                }
                .clipped()
                .overlay(
                    LinearGradient(
                        colors: [Theme.background.opacity(0.15), Theme.background.opacity(0.8), Theme.background],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(LinearGradient(colors: [Theme.background.opacity(0.8), .clear], startPoint: .leading, endPoint: .trailing))

            HStack(alignment: .bottom, spacing: 26) {
                poster
                VStack(alignment: .leading, spacing: 8) {
                    if let eyebrow {
                        Text(eyebrow)
                            .font(.caption.weight(.heavy))
                            .tracking(1.6)
                            .foregroundStyle(Theme.accent)
                    }
                    Text(title)
                        .font(.system(size: 34, weight: .bold))
                        .lineLimit(2)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                    }
                    if let summary, !summary.isEmpty {
                        Text(summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                            .frame(maxWidth: 640, alignment: .leading)
                    }
                    actions().padding(.top, 6)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 32)
            .reveal()
        }
    }

    private var poster: some View {
        let width: CGFloat = circular ? 150 : (posterAspect >= 1 ? 190 : 160)
        let shape = RoundedRectangle(cornerRadius: circular ? width / 2 : 12, style: .continuous)
        return Color.clear
            .frame(width: width, height: width / posterAspect)
            .overlay { RemoteImage(url: posterURL) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
    }
}

extension BannerHeader where Actions == EmptyView {
    init(
        title: String, eyebrow: String? = nil, subtitle: String = "", summary: String? = nil,
        artURL: URL? = nil, posterURL: URL? = nil, posterAspect: CGFloat = 2 / 3, circular: Bool = false
    ) {
        self.init(
            title: title, eyebrow: eyebrow, subtitle: subtitle, summary: summary, artURL: artURL,
            posterURL: posterURL, posterAspect: posterAspect, circular: circular
        ) { EmptyView() }
    }
}

// MARK: - Library

struct LibraryView: View {
    let library: PlexLibrary
    @Environment(AppModel.self) private var app
    @AppStorage("librarySort") private var sortRaw = LibrarySort.title.rawValue
    @AppStorage("libraryUnwatchedOnly") private var unwatchedOnly = false
    @ViewState private var tab: Tab = .all
    @ViewState private var items: [PlexItem] = []
    @ViewState private var total = 0
    @ViewState private var loading = true
    @ViewState private var error: String?
    @ViewState private var generation = 0
    /// What the titles showing were asked for with, so coming back to this page keeps them and your place.
    @ViewState private var loadedAs: String?
    @ViewState private var collections: [PlexItem]?

    enum Tab: String, CaseIterable, Identifiable {
        case all = "All"
        case collections = "Collections"
        var id: String { rawValue }
    }

    private static let pageSize = 120
    private var server: PlexServer? { app.server(id: library.serverID) }
    private var noun: String { library.type == "movie" ? "movies" : "shows" }

    private var subtitle: String {
        switch tab {
        case .all:
            guard total > 0 else { return "" }
            return "\(total) \(unwatchedOnly ? "unwatched " : "")\(noun)"
        case .collections:
            guard let collections else { return "" }
            return "\(collections.count) collection\(collections.count == 1 ? "" : "s")"
        }
    }

    var body: some View {
        ScrollView {
            PageHeader(title: library.title, subtitle: subtitle) {
                Picker("Show", selection: $tab) {
                    ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            ZStack(alignment: .top) {
                content
                    .id(tab)
                    .transition(.opacity.combined(with: .offset(y: 10)))
            }
            .animation(.easeInOut(duration: 0.25), value: tab)
            if loading, !items.isEmpty, tab == .all {
                ProgressView().padding(.bottom, 30)
            }
        }
        .navigationTitle(library.title)
        .navigationSubtitle(app.hasSeveralServers ? (app.serverName(library.serverID) ?? "") : "")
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
                .disabled(tab != .all)
            }
            if server?.isOwned == true {
                ToolbarItem {
                    Menu {
                        ManageLibraryButtons(library: library)
                    } label: {
                        Label("Manage Library", systemImage: "ellipsis.circle")
                    }
                    .help("Scan for files, refresh details, empty the trash")
                }
            }
        }
        .task(id: "\(request)|\(app.refreshID)") { await reload() }
        .task(id: "\(library.id)|\(tab)|\(app.refreshID)") {
            if tab == .collections { await loadCollections() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .all:
            if !items.isEmpty {
                PosterGrid(items: items) { Task { await loadMore() } }
            } else if loading {
                GridSkeleton()
            } else {
                ContentUnavailableView(
                    unwatchedOnly ? "All Caught Up" : "Empty Library",
                    systemImage: unwatchedOnly ? "checkmark.circle" : "film.stack",
                    description: Text(error ?? (unwatchedOnly ? "Everything here has been watched." : "This library has no items yet."))
                )
                .frame(minHeight: 380)
            }
        case .collections:
            if let collections, !collections.isEmpty {
                PosterGrid(items: collections)
            } else if collections == nil {
                GridSkeleton()
            } else {
                ContentUnavailableView(
                    "No Collections",
                    systemImage: "square.stack",
                    description: Text("Collections you make in Plex show up here.")
                )
                .frame(minHeight: 380)
            }
        }
    }

    private var request: String { "\(library.id)|\(sortRaw)|\(unwatchedOnly)|\(app.libraryVersion)" }

    private func reload() async {
        let wanted = request
        if loadedAs == wanted { return await refreshInPlace() }
        loadedAs = nil
        generation += 1
        items = []
        total = 0
        error = nil
        await loadPage(start: 0, generation: generation)
        if !Task.isCancelled, error == nil { loadedAs = wanted }
    }

    /// The same titles again, for what may have changed about them, keeping your place.
    private func refreshInPlace() async {
        let token = generation
        guard let page = try? await server?.libraryItems(
            section: library.key, sort: sortRaw, unwatchedOnly: unwatchedOnly,
            start: 0, size: max(items.count, Self.pageSize)
        ), token == generation, !Task.isCancelled else { return }
        items = page.items
        total = page.total
    }

    private func loadMore() async {
        guard !loading, items.count < total else { return }
        await loadPage(start: items.count, generation: generation)
    }

    private func loadPage(start: Int, generation token: Int) async {
        guard let server else {
            loading = false
            error = "The server this is on isn't connected."
            return
        }
        loading = true
        // Only the newest request says when loading is over.
        defer { if token == generation { loading = false } }
        do {
            let page = try await server.libraryItems(
                section: library.key, sort: sortRaw, unwatchedOnly: unwatchedOnly,
                start: start, size: Self.pageSize
            )
            guard token == generation else { return }
            let known = Set(items.map(\.id))
            items += page.items.filter { !known.contains($0.id) }
            total = page.total
        } catch {
            if token == generation, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func loadCollections() async {
        guard let server else { return }
        let found = (try? await server.collections(section: library.key)) ?? collections ?? []
        guard !Task.isCancelled else { return }
        withAnimation(Theme.spring) { collections = found }
    }
}

// MARK: - Collections

struct CollectionView: View {
    let collection: PlexItem
    @Environment(AppModel.self) private var app
    @ViewState private var items: [PlexItem]?

    private var server: PlexServer? { app.server(for: collection) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                BannerHeader(
                    title: collection.title,
                    eyebrow: "COLLECTION",
                    subtitle: items.map { "\($0.count) title\($0.count == 1 ? "" : "s")" } ?? collection.cardSubtitle,
                    summary: collection.summary,
                    artURL: server?.imageURL(collection.art ?? items?.first?.backdropPath, width: 1600, height: 900),
                    posterURL: server?.imageURL(collection.posterPath, width: 320, height: 480)
                )
                if let items {
                    PosterGrid(items: items)
                } else {
                    GridSkeleton()
                }
            }
            .padding(.bottom, 30)
        }
        .background(Theme.background)
        .navigationTitle(collection.title)
        .task(id: "\(collection.id)|\(app.refreshID)") {
            guard let server else { return }
            let path = collection.key.isEmpty ? "/library/collections/\(collection.ratingKey)/children" : collection.key
            let found = (try? await server.items(at: path)) ?? items ?? []
            guard !Task.isCancelled else { return }
            withAnimation(Theme.spring) { items = found }
        }
    }
}

// MARK: - Playlists

struct PlaylistsView: View {
    let serverID: String
    @Environment(AppModel.self) private var app
    @ViewState private var playlists: [PlexItem]?

    var body: some View {
        ScrollView {
            PageHeader(
                title: "Playlists",
                subtitle: playlists.map { "\($0.count) playlist\($0.count == 1 ? "" : "s")" } ?? ""
            )
            if let playlists, !playlists.isEmpty {
                PosterGrid(items: playlists)
            } else if playlists == nil {
                GridSkeleton(aspect: 1)
            } else {
                ContentUnavailableView(
                    "No Playlists",
                    systemImage: "list.and.film",
                    description: Text("Video playlists you make in Plex show up here.")
                )
                .frame(minHeight: 380)
            }
        }
        .navigationTitle("Playlists")
        .navigationSubtitle(app.hasSeveralServers ? (app.serverName(serverID) ?? "") : "")
        .task(id: "\(serverID)|\(app.refreshID)") {
            guard let server = app.server(id: serverID) else { return }
            let found = (try? await server.playlists()) ?? playlists ?? []
            guard !Task.isCancelled else { return }
            withAnimation(Theme.spring) { playlists = found }
        }
    }
}

struct PlaylistView: View {
    let playlist: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var items: [PlexItem]?

    private var server: PlexServer? { app.server(for: playlist) }

    private var subtitle: String {
        let count = items.map { "\($0.count) item\($0.count == 1 ? "" : "s")" } ?? playlist.cardSubtitle
        return [count, playlist.durationText ?? ""].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    var body: some View {
        let launcher = PlayLauncher(app: app, openWindow: openWindow)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                BannerHeader(
                    title: playlist.title,
                    eyebrow: "PLAYLIST",
                    subtitle: subtitle,
                    summary: playlist.summary,
                    posterURL: server?.imageURL(playlist.posterPath, width: 400, height: 400),
                    posterAspect: 1
                ) {
                    Button {
                        if let first = items?.first(where: \.isPlayable) { launcher.play(first, playlist: playlist) }
                    } label: {
                        Label("Play", systemImage: "play.fill")
                    }
                    .buttonStyle(PillButtonStyle(prominent: true))
                    .disabled(items?.contains(where: \.isPlayable) != true)
                }

                if let items {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.offset) { offset, item in
                            MediaListRow(item: item, heading: heading(item, number: offset + 1), details: details(item)) {
                                launcher.play(item, playlist: playlist)
                            }
                            .reveal(delay: min(Double(offset) * 0.03, 0.3))
                        }
                    }
                    .padding(.horizontal, 20)
                } else {
                    VStack(spacing: 2) { ForEach(0..<4, id: \.self) { _ in RowSkeleton() } }
                        .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 40)
        }
        .background(Theme.background)
        .navigationTitle(playlist.title)
        .task(id: "\(playlist.id)|\(app.refreshID)") {
            guard let server else { return }
            let found = (try? await server.playlistItems(playlist.ratingKey)) ?? items ?? []
            guard !Task.isCancelled else { return }
            withAnimation(Theme.spring) { items = found }
        }
    }

    private func heading(_ item: PlexItem, number: Int) -> String {
        item.type == "episode" ? "\(number). \(item.cardTitle) — \(item.title)" : "\(number). \(item.title)"
    }

    private func details(_ item: PlexItem) -> String {
        let label = item.type == "episode" ? item.episodeCode : item.year.map(String.init)
        return [label, item.durationText, item.remainingText].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

// MARK: - Search

struct SearchResultsView: View {
    let query: String
    @Environment(AppModel.self) private var app
    @ViewState private var groups: [SearchGroup] = []
    @ViewState private var loading = true

    struct SearchGroup: Identifiable {
        let id: String
        let name: String
        let items: [PlexItem]
    }

    private var summary: String {
        let count = groups.reduce(0) { $0 + $1.items.count }
        return loading && groups.isEmpty ? "" : "\(count) result\(count == 1 ? "" : "s")"
    }

    var body: some View {
        ScrollView {
            PageHeader(title: "Results for “\(query)”", subtitle: summary)
            if groups.isEmpty {
                if loading {
                    GridSkeleton()
                } else {
                    ContentUnavailableView.search(text: query).frame(minHeight: 380)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups) { group in
                        if app.hasSeveralServers {
                            Text("On \(group.name)")
                                .font(.title3.weight(.semibold))
                                .padding(.horizontal, 32)
                                .padding(.top, 18)
                        }
                        PosterGrid(items: group.items)
                    }
                }
            }
        }
        .navigationTitle("Search")
        .task(id: "\(query)|\(app.serversKey)") {
            // Wait for a pause in typing before asking the servers.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            loading = true
            let text = query
            let servers = app.connectedServers
            var found: [Int: SearchGroup] = [:]
            await withTaskGroup(of: (Int, [PlexItem]).self) { group in
                for (index, server) in servers.enumerated() {
                    group.addTask { (index, (try? await server.search(text)) ?? []) }
                }
                for await (index, items) in group where !items.isEmpty {
                    found[index] = SearchGroup(id: servers[index].machineID, name: servers[index].name, items: items)
                }
            }
            guard !Task.isCancelled else { return }
            withAnimation(Theme.spring) { groups = found.keys.sorted().compactMap { found[$0] } }
            loading = false
        }
    }
}

// MARK: - Actors

/// An actor, and which server's libraries to look through for their other titles.
struct ActorRoute: Hashable {
    let role: PlexRole
    let serverID: String
}

struct ActorView: View {
    let route: ActorRoute
    @Environment(AppModel.self) private var app
    @ViewState private var items: [PlexItem]?

    private var server: PlexServer? { app.server(id: route.serverID) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                BannerHeader(
                    title: route.role.name,
                    eyebrow: "ACTOR",
                    subtitle: items.map { "In \($0.count) title\($0.count == 1 ? "" : "s") in your libraries" } ?? "",
                    posterURL: server?.imageURL(route.role.thumb, width: 300, height: 300),
                    posterAspect: 1,
                    circular: true
                )
                if let items, !items.isEmpty {
                    PosterGrid(items: items)
                } else if items == nil {
                    GridSkeleton()
                } else {
                    ContentUnavailableView(
                        "Nothing Else Here",
                        systemImage: "person.crop.rectangle.stack",
                        description: Text("\(route.role.name) isn't in anything else in your libraries.")
                    )
                    .frame(minHeight: 300)
                }
            }
            .padding(.bottom, 30)
        }
        .background(Theme.background)
        .navigationTitle(route.role.name)
        .task(id: route) { await load() }
    }

    private func load() async {
        guard let server, let actorID = route.role.tagID else {
            items = []
            return
        }
        let sections = app.libraries.filter { $0.serverID == route.serverID }.map(\.key)
        var found: [PlexItem] = []
        await withTaskGroup(of: [PlexItem].self) { group in
            for section in sections {
                group.addTask { (try? await server.items(section: section, actorID: actorID)) ?? [] }
            }
            for await list in group { found += list }
        }
        guard !Task.isCancelled else { return }
        found.sort { ($0.year ?? 0) > ($1.year ?? 0) }
        withAnimation(Theme.spring) { items = found }
    }
}
