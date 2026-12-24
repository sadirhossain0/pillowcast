import SwiftUI

/// "Living Room is offline, so its shows aren't here." With a way to try again.
private struct OfflineServersNotice: View {
    let servers: [ServerState]
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(headline)
                    .font(.callout.weight(.semibold))
                Text("Check that the server's computer is awake and Plex Media Server is running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                Task {
                    for server in servers { await app.reconnect(server.id) }
                    app.refreshID = UUID()
                }
            } label: {
                Label("Try Again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(PillButtonStyle())
            .help(servers.compactMap(\.error).first ?? "")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.orange.opacity(0.22))
        }
    }

    private var headline: String {
        let names = servers.map(\.name)
        let list = names.count <= 2 ? names.joined(separator: " and ") : "\(names.count) of your servers"
        let verb = names.count == 1 ? "is" : "are"
        let whose = names.count == 1 ? "its" : "their"
        return "\(list) \(verb) offline, so \(whose) shows aren't here."
    }
}

/// The first page: a banner of recently added titles, then Continue Watching from every server,
/// then each server's own rows.
struct HomeView: View {
    @Environment(AppModel.self) private var app
    @ViewState private var featured: [PlexItem] = []
    @ViewState private var continueItems: [PlexItem] = []
    @ViewState private var hubs: [PlexHub] = []
    @ViewState private var topTen: [RankedItem] = []
    @ViewState private var loading = true
    @ViewState private var error: String?

    private var isEmpty: Bool { featured.isEmpty && continueItems.isEmpty && hubs.isEmpty }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                if !app.offlineServers.isEmpty, !app.connectedServers.isEmpty {
                    OfflineServersNotice(servers: app.offlineServers)
                        .padding(.horizontal, 32)
                        .padding(.top, 14)
                        .transition(.opacity)
                }
                if let night = SleepJournal.shared.bannerRecord {
                    DozeBanner(record: night)
                        .padding(.horizontal, 32)
                        .padding(.top, 14)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                // The Sidebar look starts with what you were watching; the others with a big picture.
                switch Theme.look {
                case .sidebar:
                    continueRow
                    goToSleep
                    rows(hubs)
                case .topTen:
                    hero
                    goToSleep
                    if topTen.count >= 3 {
                        MediaRow(title: "Your Top \(topTen.count)", items: topTen, itemWidth: 226) { RankedPoster(ranked: $0) }
                            .reveal(delay: 0.04)
                    }
                    continueRow
                    rows(hubs)
                case .ember:
                    hero
                    goToSleep
                    continueRow
                    posterWall
                    rows(hubs.filter { !isRecent($0) })
                }
            }
            .padding(.top, featured.isEmpty || Theme.look == .sidebar ? 18 : 0)
            .padding(.bottom, 36)
        }
        .overlay {
            if isEmpty {
                if loading {
                    HomeSkeleton().transition(.opacity)
                } else {
                    ContentUnavailableView(
                        "Nothing Here Yet",
                        systemImage: "moon.stars",
                        description: Text(error ?? "Add movies or shows to your Plex libraries and they'll show up here.")
                    )
                }
            }
        }
        .animation(.easeOut(duration: 0.3), value: loading)
        .animation(Theme.spring, value: app.offlineServers.map(\.id))
        .animation(Theme.spring, value: SleepJournal.shared.bannerRecord?.id)
        .navigationTitle("Home")
        .task(id: "\(app.refreshID)|\(app.serversKey)") { await load() }
        .task(id: "\(Theme.look.rawValue)|\(app.refreshID)|\(app.serversKey)") { await loadTopTen() }
    }

    @ViewBuilder
    private var hero: some View {
        if !featured.isEmpty {
            HeroCarousel(items: featured)
                .padding(.horizontal, Theme.look == .topTen ? 0 : 32)
                .padding(.top, Theme.look == .topTen ? 0 : 14)
                .reveal()
        }
    }

    @ViewBuilder
    private var goToSleep: some View {
        if let plan = GoToSleep.plan(continueItems: continueItems) {
            GoToSleepCard(plan: plan)
                .padding(.horizontal, 32)
                .transition(.opacity)
        }
    }

    @ViewBuilder
    private var continueRow: some View {
        if !continueItems.isEmpty {
            MediaRow(title: "Continue Watching", items: continueItems, itemWidth: 320) { item in
                ContinueCard(item: item)
            }
            .reveal(delay: 0.06)
        }
    }

    private func rows(_ hubs: [PlexHub]) -> some View {
        ForEach(Array(hubs.enumerated()), id: \.element.id) { index, hub in
            MediaRow(
                title: hub.title,
                subtitle: app.hasSeveralServers ? hub.serverName : nil,
                items: hub.items,
                itemWidth: 158
            ) { item in
                NavigationLink(value: item) { PosterCard(item: item) }
                    .buttonStyle(.plain)
                    .contextMenu { ItemContextMenu(item: item) }
            }
            .reveal(delay: 0.1 + Double(min(index, 6)) * 0.05)
        }
    }

    private func isRecent(_ hub: PlexHub) -> Bool { hub.identifier.lowercased().contains("recent") }

    /// Ember shows what's new as a wall of posters instead of rows.
    @ViewBuilder
    private var posterWall: some View {
        let items = wallItems
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("Recently Added").font(.title2.weight(.bold))
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 18, alignment: .top)], spacing: 22) {
                    ForEach(items) { item in
                        NavigationLink(value: item) { PosterCard(item: item) }
                            .buttonStyle(.plain)
                            .contextMenu { ItemContextMenu(item: item) }
                    }
                }
            }
            .padding(.horizontal, 32)
        }
    }

    private var wallItems: [PlexItem] {
        var seen = Set<String>()
        return Array(hubs.filter(isRecent).flatMap(\.items).filter { seen.insert($0.id).inserted }.prefix(28))
    }

    /// What you've played most, across every library.
    private func loadTopTen() async {
        guard Theme.look == .topTen else { return }
        var all: [PlexItem] = []
        for state in app.servers {
            guard let server = state.connection else { continue }
            for library in state.libraries {
                if let items = try? await server.mostPlayed(section: library.key) { all += items }
            }
        }
        guard !Task.isCancelled else { return }
        let top = all.sorted { ($0.viewCount ?? 0) > ($1.viewCount ?? 0) }.prefix(10)
        topTen = top.enumerated().map { RankedItem(rank: $0.offset + 1, item: $0.element) }
    }

    private func load() async {
        let servers = app.connectedServers
        guard !servers.isEmpty else { return }

        var perServer: [[PlexHub]] = Array(repeating: [], count: servers.count)
        var failures: [String] = []
        await withTaskGroup(of: (Int, Result<[PlexHub], Error>).self) { group in
            for (index, server) in servers.enumerated() {
                group.addTask {
                    do { return (index, .success(try await server.homeHubs())) } catch { return (index, .failure(error)) }
                }
            }
            for await (index, result) in group {
                switch result {
                case .success(let found): perServer[index] = found
                case .failure(let failure): failures.append(failure.localizedDescription)
                }
            }
        }
        guard !Task.isCancelled else { return }
        // Nobody answered, such as just after waking up: what's here is better than an empty page.
        if failures.count == servers.count, !isEmpty { return }

        let video: Set<String> = ["movie", "show", "season", "episode"]
        var continuing: [(order: Int, item: PlexItem)] = []
        var rows: [PlexHub] = []
        for hubList in perServer {
            for var hub in hubList {
                hub.items = hub.items.filter { video.contains($0.type) }
                guard !hub.items.isEmpty else { continue }
                if hub.isContinueWatching {
                    for item in hub.items { continuing.append((continuing.count, item)) }
                } else {
                    rows.append(hub)
                }
            }
        }

        // One Continue Watching row for every server. Across servers the most recently
        // watched comes first; otherwise Plex's own order stays.
        var seen = Set<String>()
        let several = servers.count > 1
        let merged = continuing
            .filter { seen.insert($0.item.id).inserted }
            .sorted { a, b in
                guard several else { return a.order < b.order }
                let (x, y) = (a.item.lastViewedAt ?? 0, b.item.lastViewedAt ?? 0)
                return x != y ? x > y : a.order < b.order
            }
            .map(\.item)

        withAnimation(Theme.spring) {
            continueItems = merged
            hubs = rows
            featured = Self.pickFeatured(from: rows)
        }
        error = failures.count == servers.count ? failures.first : nil
        loading = false
    }

    /// The banner: recently added movies and shows with backdrop art; seasons and episodes when
    /// there aren't enough of those.
    private static func pickFeatured(from hubs: [PlexHub]) -> [PlexItem] {
        let recent = hubs.filter { $0.identifier.lowercased().contains("recent") }
        let candidates = (recent + hubs).flatMap(\.items).filter { $0.backdropPath != nil }
        var seen = Set<String>()
        var picks = candidates.filter { ["movie", "show"].contains($0.type) && seen.insert($0.id).inserted }
        if picks.count < 3 {
            picks += candidates.filter { seen.insert($0.id).inserted }
        }
        return Array(picks.prefix(6))
    }
}

struct RankedItem: Identifiable {
    let rank: Int
    let item: PlexItem
    var id: String { item.id }
}

/// A poster with its place beside it, partly behind.
private struct RankedPoster: View {
    let ranked: RankedItem

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text("\(ranked.rank)")
                .font(.system(size: 210, weight: .black).width(.compressed))
                .kerning(ranked.rank >= 10 ? -14 : 0)
                .foregroundStyle(LinearGradient(colors: [.white.opacity(0.38), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom))
                .fixedSize()
                .offset(y: -10)
                .accessibilityLabel("Number \(ranked.rank)")
            NavigationLink(value: ranked.item) { PosterCard(item: ranked.item) }
                .buttonStyle(.plain)
                .contextMenu { ItemContextMenu(item: ranked.item) }
                .frame(width: 140)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(width: 226, height: 262, alignment: .topLeading)
    }
}

// MARK: - Banner

/// The big banner at the top of Home. It moves on every few seconds (never while the pointer is
/// over it), crossfading the artwork, which slowly drifts closer while it's showing.
struct HeroCarousel: View {
    let items: [PlexItem]
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var index = 0
    @ViewState private var hovering = false
    @ViewState private var width: CGFloat = 1000

    /// A narrow window, such as one tiled to half the screen: a shorter banner with smaller text.
    private var compact: Bool { width < 620 }

    /// Ember: words on one side, the picture on the other.
    private var split: Bool { Theme.look == .ember && !compact }
    /// Top 10: edge to edge.
    private var wide: Bool { Theme.look == .topTen }
    private var radius: CGFloat { wide ? 0 : 22 }

    private var current: PlexItem { items[min(index, items.count - 1)] }

    var body: some View {
        let item = current
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .overlay {
                    KenBurnsImage(
                        url: app.server(for: item)?.imageURL(item.backdropPath, width: 1920, height: 1080),
                        duration: 12
                    )
                    .id(item.id)
                    .transition(.opacity)
                }
                .clipped()
                .overlay(
                    LinearGradient(
                        colors: wide
                            ? [.clear, Theme.background.opacity(0.4), Theme.background]
                            : [.clear, .black.opacity(0.3), .black.opacity(0.88)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .opacity(split ? 0 : 1)
                )
                .overlay(
                    LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .leading, endPoint: .center)
                        .opacity(split ? 0 : 1)
                )
                .padding(.leading, split ? width * 0.42 : 0)

            details(item)
                .id(item.id)
                .transition(.asymmetric(insertion: .offset(x: 28).combined(with: .opacity), removal: .opacity))
                .padding(compact ? 20 : 36)
                .frame(maxWidth: split ? width * 0.42 : nil, maxHeight: split ? .infinity : nil, alignment: .leading)
        }
        .frame(height: compact ? 340 : (wide ? 520 : 430))
        .frame(maxWidth: .infinity)
        .background(split ? Theme.surface : Color.clear)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(alignment: .bottomTrailing) { dots.padding(26) }
        .overlay { arrows }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(wide ? 0 : 0.08)))
        .shadow(color: .black.opacity(wide ? 0 : 0.45), radius: 24, y: 12)
        .onHover { over in withAnimation(.easeOut(duration: 0.2)) { hovering = over } }
        .task(id: "\(index)|\(hovering)|\(items.count)") {
            guard !hovering, items.count > 1 else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            advance(by: 1)
        }
    }

    private func details(_ item: PlexItem) -> some View {
        let launcher = PlayLauncher(app: app, openWindow: openWindow)
        let meta = metaLine(item)
        return VStack(alignment: .leading, spacing: 12) {
            Text(eyebrow(item))
                .font(.caption.weight(.heavy))
                .tracking(1.6)
                .foregroundStyle(Theme.accent)
            Text(wide ? item.cardTitle.uppercased() : item.cardTitle)
                .font(wide
                    ? Font.system(size: compact ? 48 : 88, weight: .heavy).width(.compressed)
                    : Font.system(size: compact ? 28 : 40, weight: .heavy))
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
            if !meta.isEmpty {
                Text(meta)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.white.opacity(0.75))
            }
            if let summary = item.summary, !summary.isEmpty {
                Text(summary)
                    .font(.callout)
                    .lineLimit(compact ? 2 : 3)
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(maxWidth: 540, alignment: .leading)
            }
            HStack(spacing: 10) {
                Button { launcher.play(item) } label: {
                    Label(item.progress != nil ? "Resume" : "Play", systemImage: "play.fill")
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                NavigationLink(value: item) {
                    Label("More Info", systemImage: "info.circle")
                }
                .buttonStyle(PillButtonStyle())
            }
            .padding(.top, 6)
        }
        .foregroundStyle(.white)
    }

    private func eyebrow(_ item: PlexItem) -> String {
        if app.hasSeveralServers, let name = app.serverName(item.serverID) {
            return "NEW ON \(name.uppercased())"
        }
        return "RECENTLY ADDED"
    }

    private func metaLine(_ item: PlexItem) -> String {
        var parts: [String] = []
        if item.type == "season" || item.type == "episode" { parts.append(item.cardSubtitle) }
        if let year = item.year { parts.append(String(year)) }
        if let rating = item.contentRating { parts.append(rating) }
        if item.type == "movie", let length = item.durationText { parts.append(length) }
        if let score = item.audienceRating ?? item.rating { parts.append(String(format: "★ %.1f", score)) }
        return parts.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    private var dots: some View {
        HStack(spacing: 6) {
            ForEach(items.indices, id: \.self) { i in
                Capsule()
                    .fill(i == index ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.35)))
                    .frame(width: i == index ? 22 : 7, height: 7)
                    .contentShape(Rectangle().inset(by: -4))
                    .onTapGesture { go(to: i) }
            }
        }
        .opacity(items.count > 1 ? 1 : 0)
    }

    private var arrows: some View {
        HStack {
            arrow("chevron.left") { advance(by: -1) }
            Spacer()
            arrow("chevron.right") { advance(by: 1) }
        }
        .padding(.horizontal, 14)
        .opacity(hovering && items.count > 1 ? 1 : 0)
    }

    private func arrow(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.2)))
                .environment(\.colorScheme, .dark)
        }
        .buttonStyle(.plain)
    }

    private func advance(by step: Int) {
        guard !items.isEmpty else { return }
        go(to: (index + step + items.count) % items.count)
    }

    private func go(to target: Int) {
        guard target != index else { return }
        withAnimation(.easeInOut(duration: 0.9)) { index = target }
    }
}

// MARK: - Loading

/// Shimmering stand-ins for the banner and the first rows while Home loads.
struct HomeSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            Shimmer()
                .frame(height: 430)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 16) {
                    Shimmer().frame(width: 220, height: 20).clipShape(Capsule())
                    HStack(spacing: 18) {
                        ForEach(0..<8, id: \.self) { _ in
                            Shimmer()
                                .frame(width: 158, height: 237)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 32)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .allowsHitTesting(false)
    }
}
