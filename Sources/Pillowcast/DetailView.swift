import SwiftUI

/// Where a poster leads: a title's page, or a collection or playlist.
struct ItemPage: View {
    let item: PlexItem

    var body: some View {
        if item.isCollection {
            CollectionView(collection: item)
        } else if item.isPlaylist {
            PlaylistView(playlist: item)
        } else {
            ItemDetailView(item: item)
        }
    }
}

// MARK: - Title page

struct ItemDetailView: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @ViewState private var full: PlexItem?
    @ViewState private var nextEpisode: PlexItem?
    @ViewState private var extras: [PlexItem] = []
    @ViewState private var related: [PlexItem] = []
    @ViewState private var width: CGFloat = 1200

    /// A narrow window, such as one tiled to half the screen: the artwork beside the title is left out.
    private var compact: Bool { width < 640 }

    private var shown: PlexItem { full ?? item }
    private var server: PlexServer? { app.server(for: item) }

    private struct Fact: Hashable {
        let label: String
        let value: String
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                hero
                overview.reveal(delay: 0.1)
                if shown.type == "show" {
                    SeasonsSection(show: shown).reveal(delay: 0.16)
                } else if shown.type == "season" {
                    EpisodeList(parent: shown).reveal(delay: 0.16)
                }
                if !shown.roles.isEmpty {
                    MediaRow(title: "Cast", items: Array(shown.roles.prefix(30)), itemWidth: 120) { role in
                        NavigationLink(value: ActorRoute(role: role, serverID: shown.serverID)) {
                            CastCard(role: role, serverID: shown.serverID)
                        }
                        .buttonStyle(.plain)
                        .disabled(role.tagID == nil)
                    }
                    .reveal(delay: 0.2)
                }
                if !extras.isEmpty {
                    MediaRow(title: "Trailers & Extras", items: extras, itemWidth: 280) { extra in
                        ExtraCard(item: extra)
                    }
                    .transition(.opacity.combined(with: .offset(y: 16)))
                }
                if !related.isEmpty {
                    MediaRow(title: "More Like This", items: related, itemWidth: 150) { other in
                        NavigationLink(value: other) { PosterCard(item: other) }
                            .buttonStyle(.plain)
                            .contextMenu { ItemContextMenu(item: other) }
                    }
                    .transition(.opacity.combined(with: .offset(y: 16)))
                }
            }
            .padding(.bottom, 44)
        }
        .background(Theme.background)
        .navigationTitle(shown.cardTitle)
        .onChange(of: app.deletedIDs) { _, deleted in
            if deleted.contains(item.id) { dismiss() }
        }
        .task(id: "\(item.id)|\(app.refreshID)") { await load() }
    }

    private func load() async {
        guard let server else { return }
        let key = item.ratingKey
        async let extraItems = Self.fetchExtras(server, key)
        async let relatedItems = Self.fetchRelated(server, key, enabled: item.type == "movie" || item.type == "show")
        if let detailed = try? await server.metadata(key) { full = detailed }
        if shown.isContainer {
            let episode = await app.episodeToPlay(in: shown)
            withAnimation(Theme.spring) { nextEpisode = episode }
        }
        let (foundExtras, foundRelated) = await (extraItems, relatedItems)
        guard !Task.isCancelled else { return }
        withAnimation(Theme.spring) {
            extras = foundExtras
            related = foundRelated
        }
    }

    nonisolated private static func fetchExtras(_ server: PlexServer, _ key: String) async -> [PlexItem] {
        (try? await server.extras(key)) ?? []
    }

    nonisolated private static func fetchRelated(_ server: PlexServer, _ key: String, enabled: Bool) async -> [PlexItem] {
        guard enabled else { return [] }
        return (try? await server.related(key)) ?? []
    }

    // MARK: Hero

    private var hero: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(height: 500)
                .overlay {
                    RemoteImage(url: server?.imageURL(shown.backdropPath, width: 1920, height: 1080))
                        .visualEffect { content, proxy in
                            // Parallax: the artwork scrolls away at half speed.
                            let minY = proxy.frame(in: .scrollView).minY
                            return content.offset(y: minY < 0 ? -minY * 0.5 : 0)
                        }
                }
                .clipped()
                .overlay(
                    LinearGradient(
                        colors: [Theme.background.opacity(0.1), Theme.background.opacity(0.7), Theme.background],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(
                    LinearGradient(colors: [Theme.background.opacity(0.9), .clear], startPoint: .leading, endPoint: .trailing)
                )

            HStack(alignment: .bottom, spacing: 30) {
                if !compact { artwork.modifier(TiltOnHover()) }
                VStack(alignment: .leading, spacing: 10) {
                    if let eyebrow, !eyebrow.isEmpty {
                        Text(eyebrow)
                            .font(.headline)
                            .foregroundStyle(Theme.accent)
                    }
                    Text(shown.title)
                        .font(.system(size: compact ? 28 : 38, weight: .heavy))
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
                    if !metaLine.isEmpty {
                        Text(metaLine).foregroundStyle(.secondary)
                    }
                    if !shown.genres.isEmpty {
                        FlowLayout(spacing: 6) {
                            ForEach(shown.genres.prefix(4), id: \.self) { genre in
                                Text(genre)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(.white.opacity(0.08), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.1)))
                            }
                        }
                    }
                    actions.padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, compact ? 20 : 32)
            .reveal()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    @ViewBuilder
    private var artwork: some View {
        let isWide = shown.type == "episode"
        let size = isWide ? CGSize(width: 320, height: 180) : CGSize(width: 210, height: 315)
        Color.clear
            .frame(width: size.width, height: size.height)
            .overlay {
                RemoteImage(url: server?.imageURL(
                    isWide ? shown.landscapePath : shown.posterPath,
                    width: Int(size.width * 2), height: Int(size.height * 2)
                ))
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.12)))
            .shadow(color: .black.opacity(0.55), radius: 22, y: 12)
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
            parts.append(resolution.lowercased() == "4k" ? "4K" : Int(resolution) == nil ? resolution.uppercased() : resolution + "p")
        }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        let launcher = PlayLauncher(app: app, openWindow: openWindow)
        FlowLayout(spacing: 10) {
            if shown.isPlayable {
                Button { launcher.play(shown) } label: {
                    Label(shown.progress != nil ? "Resume" : "Play", systemImage: "play.fill")
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)

                if shown.progress != nil {
                    Button { launcher.play(shown, resume: false) } label: {
                        Label("From Beginning", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(PillButtonStyle())
                }
            } else if let episode = nextEpisode {
                Button { launcher.play(episode) } label: {
                    Label(
                        "\(episode.progress != nil ? "Resume" : "Play") \(episode.episodeCode ?? "")",
                        systemImage: "play.fill"
                    )
                }
                .buttonStyle(PillButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            if let doze = SleepJournal.shared.record(for: shown) {
                DozeResumeButton(record: doze, onShowPage: shown.type == "show")
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            if shown.isPlayable || nextEpisode != nil {
                Button { launcher.play(nextEpisode ?? shown, isPrivate: true) } label: {
                    Image(systemName: "eye.slash")
                }
                .buttonStyle(PillButtonStyle())
                .help("Play privately: doesn't update your watch history or Continue Watching")
            }

            if shown.type == "show" {
                Button { openWindow(value: PlayRequest.shuffle(shown)) } label: {
                    Image(systemName: "shuffle")
                }
                .buttonStyle(PillButtonStyle())
                .help("Shuffle: random episodes of this show, one after another")

                let inMix = SleepMix.shared.contains(shown)
                Button { withAnimation(Theme.spring) { SleepMix.shared.toggle(shown) } } label: {
                    Image(systemName: inMix ? "moon.stars.fill" : "moon.stars")
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(PillButtonStyle())
                .help(inMix ? "In your Sleep Mix (click to remove)" : "Add to Sleep Mix")
            }

            if let trailer = extras.first(where: \.isTrailer) {
                Button { launcher.play(trailer) } label: {
                    Label("Trailer", systemImage: "film")
                }
                .buttonStyle(PillButtonStyle())
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            Button {
                Task { await app.setWatched(shown, !shown.isWatched) }
            } label: {
                Label {
                    Text(shown.isWatched ? "Watched" : "Mark Watched")
                } icon: {
                    Image(systemName: shown.isWatched ? "checkmark.circle.fill" : "checkmark.circle")
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .buttonStyle(PillButtonStyle())
            .help(shown.isWatched ? "Mark as unwatched" : "Mark as watched")

            if app.canManage(shown) {
                Menu {
                    ManageItemButtons(item: shown)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(PillButtonStyle())
                .fixedSize()
                .help("Edit, refresh or delete")
            }

            if shown.type == "episode", let remaining = shown.remainingText {
                Text(remaining)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
        .animation(Theme.spring, value: nextEpisode?.id)
        .animation(Theme.spring, value: extras.count)
    }

    // MARK: Overview

    private var facts: [Fact] {
        var rows: [Fact] = []
        if !shown.directors.isEmpty {
            rows.append(Fact(label: "Directed by", value: shown.directors.prefix(3).joined(separator: ", ")))
        }
        if !shown.writers.isEmpty {
            rows.append(Fact(label: "Written by", value: shown.writers.prefix(3).joined(separator: ", ")))
        }
        if let studio = shown.studio, !studio.isEmpty {
            rows.append(Fact(label: "Studio", value: studio))
        }
        return rows
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let tagline = shown.tagline, !tagline.isEmpty {
                Text(tagline)
                    .font(.title3.italic())
                    .foregroundStyle(Theme.accent.opacity(0.9))
            }
            if let summary = shown.summary, !summary.isEmpty {
                Text(summary)
                    .font(.body)
                    .lineSpacing(4)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if !facts.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                    ForEach(facts, id: \.self) { fact in
                        GridRow {
                            Text(fact.label).foregroundStyle(.tertiary)
                            Text(fact.value)
                        }
                    }
                }
                .font(.callout)
            }
        }
        .frame(maxWidth: 780, alignment: .leading)
        .padding(.horizontal, 32)
    }
}

/// Tilts artwork towards the pointer, like holding a card up to the light.
struct TiltOnHover: ViewModifier {
    var degrees: Double = 9
    @ViewState private var tilt = CGSize.zero
    @ViewState private var size = CGSize(width: 1, height: 1)

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onContinuousHover { phase in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                    switch phase {
                    case .active(let point):
                        tilt = CGSize(
                            width: point.x / max(size.width, 1) - 0.5,
                            height: point.y / max(size.height, 1) - 0.5
                        )
                    case .ended:
                        tilt = .zero
                    }
                }
            }
            .rotation3DEffect(.degrees(Double(tilt.width) * degrees), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
            .rotation3DEffect(.degrees(Double(-tilt.height) * degrees), axis: (x: 1, y: 0, z: 0), perspective: 0.5)
    }
}

// MARK: - Cast and extras

struct CastCard: View {
    let role: PlexRole
    let serverID: String
    @Environment(AppModel.self) private var app
    @ViewState private var hovering = false

    private var initials: String {
        role.name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined()
    }

    var body: some View {
        VStack(spacing: 8) {
            Color.clear
                .frame(width: 104, height: 104)
                .overlay {
                    if role.thumb != nil {
                        RemoteImage(url: app.server(id: serverID)?.imageURL(role.thumb, width: 208, height: 208))
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [Theme.accentDeep.opacity(0.7), Theme.background],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                            Text(initials).font(.title2.weight(.bold)).foregroundStyle(.white.opacity(0.85))
                        }
                    }
                }
                .clipShape(Circle())
                .overlay(
                    Circle().strokeBorder(
                        hovering ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.1)),
                        lineWidth: hovering ? 2.5 : 1
                    )
                )
                .shadow(
                    color: hovering ? Theme.accentDeep.opacity(0.5) : .black.opacity(0.3),
                    radius: hovering ? 14 : 5, y: hovering ? 8 : 3
                )
                .scaleEffect(hovering ? 1.07 : 1)
            VStack(spacing: 2) {
                Text(role.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                if let character = role.character, !character.isEmpty {
                    Text(character)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(.center)
        }
        .frame(width: 120)
        .contentShape(Rectangle())
        .onHover { over in withAnimation(Theme.hoverSpring) { hovering = over } }
    }
}

/// A trailer or other extra: clicking plays it straight away.
struct ExtraCard: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var hovering = false

    var body: some View {
        Button {
            PlayLauncher(app: app, openWindow: openWindow).play(item)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { RemoteImage(url: app.server(for: item)?.imageURL(item.thumb, width: 560, height: 315)) }
                    .overlay(alignment: .topLeading) {
                        Text(item.extraLabel.uppercased())
                            .font(.caption2.weight(.heavy))
                            .tracking(1)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(8)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let length = item.durationText {
                            Text(length)
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.black.opacity(0.6), in: Capsule())
                                .padding(8)
                        }
                    }
                    .overlay {
                        if hovering {
                            PlayGlyph(size: 46).transition(.scale(scale: 0.5).combined(with: .opacity))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                hovering ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.08)),
                                lineWidth: hovering ? 2 : 1
                            )
                    )
                    .shadow(
                        color: hovering ? Theme.accentDeep.opacity(0.5) : .black.opacity(0.35),
                        radius: hovering ? 18 : 6, y: hovering ? 10 : 3
                    )
                    .scaleEffect(hovering ? 1.04 : 1)
                Text(item.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Theme.hoverSpring) { hovering = over } }
    }
}

// MARK: - Seasons and episodes

struct SeasonsSection: View {
    let show: PlexItem
    @Environment(AppModel.self) private var app
    @ViewState private var seasons: [PlexItem] = []
    @ViewState private var selected: String?
    @Namespace private var chipSpace

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Episodes")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 32)
            if seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(seasons) { season in
                            SeasonChip(season: season, isSelected: season.ratingKey == selected, namespace: chipSpace) {
                                withAnimation(Theme.spring) { selected = season.ratingKey }
                            }
                        }
                    }
                    .padding(.horizontal, 32)
                    .padding(.vertical, 2)
                }
            } else if let only = seasons.first {
                Text(only.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
            }

            ZStack(alignment: .top) {
                if let season = seasons.first(where: { $0.ratingKey == selected }) {
                    EpisodeList(parent: season)
                        .id(season.id)
                        .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity))
                }
            }
        }
        .task(id: "\(show.id)|\(app.refreshID)") {
            guard let server = app.server(for: show) else { return }
            seasons = (try? await server.children(show.ratingKey)) ?? seasons
            if selected == nil || !seasons.contains(where: { $0.ratingKey == selected }) {
                selected = (seasons.first { $0.unwatchedCount != nil && ($0.index ?? 0) > 0 } ?? seasons.first)?.ratingKey
            }
        }
    }
}

/// A season button. The highlighted pill glides from one season to the next.
private struct SeasonChip: View {
    let season: PlexItem
    let isSelected: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(season.title)
                if season.isWatched {
                    Image(systemName: "checkmark").font(.caption2.weight(.bold))
                }
            }
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .foregroundStyle(isSelected ? Color.black : Color.primary)
            .background {
                if isSelected {
                    Capsule()
                        .fill(Theme.accentGradient)
                        .matchedGeometryEffect(id: "selectedSeason", in: namespace)
                } else {
                    Capsule().fill(Color.white.opacity(hovering ? 0.14 : 0.08))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

struct EpisodeList: View {
    let parent: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var episodes: [PlexItem]?

    var body: some View {
        let launcher = PlayLauncher(app: app, openWindow: openWindow)
        LazyVStack(alignment: .leading, spacing: 2) {
            if let episodes {
                ForEach(Array(episodes.enumerated()), id: \.element.id) { offset, episode in
                    MediaListRow(
                        item: episode,
                        heading: "\(episode.index.map { "\($0). " } ?? "")\(episode.title)",
                        details: [episode.durationText, episode.airDateText, episode.remainingText]
                            .compactMap { $0 }.joined(separator: "  ·  ")
                    ) {
                        launcher.play(episode)
                    }
                    .reveal(delay: min(Double(offset) * 0.03, 0.3))
                }
            } else {
                ForEach(0..<3, id: \.self) { _ in RowSkeleton() }
            }
        }
        .padding(.horizontal, 20)
        .task(id: "\(parent.id)|\(app.refreshID)") {
            guard let server = app.server(for: parent) else { return }
            let found = try? await server.children(parent.ratingKey)
            guard !Task.isCancelled else { return }
            episodes = found ?? episodes ?? []
        }
    }
}

/// A wide row with a thumbnail: an episode in a season, or an item in a playlist.
struct MediaListRow: View {
    let item: PlexItem
    let heading: String
    var details: String = ""
    let action: () -> Void
    @Environment(AppModel.self) private var app
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 18) {
                Color.clear
                    .frame(width: 224, height: 126)
                    .overlay { RemoteImage(url: app.server(for: item)?.imageURL(item.landscapePath, width: 448, height: 252)) }
                    .overlay(alignment: .bottom) {
                        if let progress = item.progress { ProgressStrip(value: progress).padding(6) }
                    }
                    .overlay {
                        if hovering {
                            PlayGlyph(size: 42).transition(.scale(scale: 0.5).combined(with: .opacity))
                        }
                    }
                    .overlay(alignment: .topTrailing) { ItemBadge(item: item) }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: .black.opacity(hovering ? 0.45 : 0.25), radius: hovering ? 12 : 4, y: 4)
                    .scaleEffect(hovering ? 1.03 : 1)

                VStack(alignment: .leading, spacing: 6) {
                    Text(heading)
                        .font(.headline)
                        .lineLimit(2)
                    if !details.isEmpty {
                        Text(details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let summary = item.summary, !summary.isEmpty {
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
            .background(
                Color.white.opacity(hovering ? 0.06 : 0),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Theme.hoverSpring) { hovering = over } }
        .contextMenu { ItemContextMenu(item: item) }
    }
}

/// A shimmering stand-in for a row while episodes load.
struct RowSkeleton: View {
    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Shimmer()
                .frame(width: 224, height: 126)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 10) {
                Shimmer().frame(width: 220, height: 14).clipShape(Capsule())
                Shimmer().frame(width: 120, height: 10).clipShape(Capsule())
                Shimmer().frame(height: 10).clipShape(Capsule())
                Shimmer().frame(width: 260, height: 10).clipShape(Capsule())
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
        }
        .padding(12)
        .allowsHitTesting(false)
    }
}
