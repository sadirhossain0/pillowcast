import AppKit
import Observation
import SwiftUI

/// How the app is laid out and coloured, chosen in Settings. The same three as on Windows and Android.
enum Look: String, CaseIterable, Identifiable {
    case sidebar, topTen, ember

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sidebar: "Sidebar"
        case .topTen: "Top 10"
        case .ember: "Ember"
        }
    }

    fileprivate var colors: (accent: Int, deep: Int, glow: Int, background: Int, surface: Int, bar: Int) {
        switch self {
        case .sidebar: (0x7FD1C7, 0x2F8F88, 0x9BE3C8, 0x1B2024, 0x232A2F, 0x14181B)
        case .topTen: (0xFFC062, 0xB9741A, 0xFFD894, 0x0A0B0E, 0x191B21, 0x111318)
        case .ember: (0xFF9466, 0xB64A20, 0xFFB487, 0x1A0F0E, 0x2C1B18, 0x251614)
        }
    }
}

/// The look in use. Views that read a `Theme` colour are drawn again when it changes.
@Observable
final class LookStore {
    static let shared = LookStore()

    var look = Look(rawValue: UserDefaults.standard.string(forKey: Prefs.look) ?? "") ?? .sidebar {
        didSet { UserDefaults.standard.set(look.rawValue, forKey: Prefs.look) }
    }
}

enum Theme {
    static var look: Look { LookStore.shared.look }
    static var accent: Color { color(look.colors.accent) }
    static var accentDeep: Color { color(look.colors.deep) }
    static var glow: Color { color(look.colors.glow) }
    static var background: Color { color(look.colors.background) }
    static var surface: Color { color(look.colors.surface) }
    /// The sidebar, or the bar along the top.
    static var bar: Color { color(look.colors.bar) }
    static let card = Color.white.opacity(0.06)
    static var accentGradient: LinearGradient {
        LinearGradient(colors: [accent, glow], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func color(_ hex: Int) -> Color {
        Color(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// Most movement in the app: quick to start, settles without a wobble.
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.82)
    /// Hover reactions: a little snappier and bouncier.
    static let hoverSpring = Animation.spring(response: 0.3, dampingFraction: 0.68)
}

// MARK: - Images

/// Poster and artwork cache, so scrolling back through a library doesn't refetch every image.
@MainActor
final class ImageCache {
    static let shared = ImageCache()

    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 900
        return cache
    }()
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]

    func cached(_ url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> NSImage? {
        if let hit = cached(url) { return hit }
        if let task = inFlight[url] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { () -> NSImage? in
            guard let result = try? await HTTP.session.data(from: url),
                  let response = result.1 as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode)
            else { return nil }
            return NSImage(data: result.0)
        }
        inFlight[url] = task
        let image = await task.value
        inFlight[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}

/// Artwork from a server: a shimmering placeholder while it loads, then the image fades in.
struct RemoteImage: View {
    let url: URL?
    @ViewState private var image: NSImage?
    @ViewState private var finished = false

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity.combined(with: .scale(scale: 1.04)))
            } else {
                Shimmer(active: url != nil && !finished)
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                finished = true
                return
            }
            if let hit = ImageCache.shared.cached(url) {
                image = hit
                finished = true
                return
            }
            image = nil
            finished = false
            let loaded = await ImageCache.shared.load(url)
            // Another picture is wanted by now.
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                image = loaded
                finished = true
            }
        }
    }
}

/// A soft band of light sweeping across a placeholder.
struct Shimmer: View {
    var active = true
    @ViewState private var sweep = false

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.05))
            .overlay {
                if active {
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.08), .clear],
                            startPoint: .leading, endPoint: .trailing
                        )
                        .frame(width: geo.size.width * 0.7)
                        .offset(x: sweep ? geo.size.width * 1.2 : -geo.size.width * 0.8)
                    }
                    .onAppear {
                        withAnimation(.easeInOut(duration: 1.3).repeatForever(autoreverses: false)) { sweep = true }
                    }
                }
            }
            .clipped()
    }
}

/// Backdrop art that slowly drifts closer, like a documentary pan.
struct KenBurnsImage: View {
    let url: URL?
    var duration: Double = 14
    @ViewState private var zoomed = false

    var body: some View {
        RemoteImage(url: url)
            .scaleEffect(zoomed ? 1.1 : 1.0, anchor: .center)
            .onAppear {
                zoomed = false
                withAnimation(.easeInOut(duration: duration)) { zoomed = true }
            }
    }
}

// MARK: - Motion helpers

/// Fades and lifts content in when it appears, after `delay` seconds (for staggered sections).
struct RevealOnAppear: ViewModifier {
    var delay: Double = 0
    @ViewState private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 18)
            .onAppear { withAnimation(Theme.spring.delay(delay)) { shown = true } }
    }
}

extension View {
    func reveal(delay: Double = 0) -> some View { modifier(RevealOnAppear(delay: delay)) }
}

// MARK: - Small pieces

struct ProgressStrip: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.55))
                Capsule()
                    .fill(Theme.accentGradient)
                    .frame(width: max(4, geo.size.width * value))
            }
        }
        .frame(height: 4)
    }
}

struct ItemBadge: View {
    let item: PlexItem

    var body: some View {
        if let count = item.unwatchedCount {
            Text("\(count)")
                .font(.caption2.weight(.heavy).monospacedDigit())
                .foregroundStyle(.black)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.accentGradient, in: Capsule())
                .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                .padding(7)
        } else if item.isWatched {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, Theme.accent)
                .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
                .padding(7)
        }
    }
}

/// A round frosted play button drawn over artwork.
struct PlayGlyph: View {
    var size: CGFloat = 52

    var body: some View {
        Image(systemName: "play.fill")
            .font(.system(size: size * 0.38, weight: .bold))
            .foregroundStyle(.white)
            .offset(x: size * 0.03)
            .frame(width: size, height: size)
            .background(.ultraThinMaterial, in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.4)))
            .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
            .environment(\.colorScheme, .dark)
    }
}

struct AppMark: View {
    var size: CGFloat = 96
    var floats = false
    @ViewState private var up = false

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
            .fill(LinearGradient(
                colors: [Color(red: 0.40, green: 0.30, blue: 0.92), Color(red: 0.10, green: 0.08, blue: 0.30)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(.white)
                    .symbolEffect(.pulse, options: .repeating.speed(0.25), isActive: floats)
                    .offset(x: -size * 0.02, y: size * 0.01)
            }
            .shadow(color: Theme.accentDeep.opacity(0.55), radius: size * 0.22, y: size * 0.06)
            .offset(y: floats && up ? -size * 0.06 : 0)
            .onAppear {
                guard floats else { return }
                withAnimation(.easeInOut(duration: 3).repeatForever(autoreverses: true)) { up = true }
            }
    }
}

/// The dark sky behind the sign-in and status screens, with slowly drifting light.
struct NightBackdrop: View {
    @ViewState private var drift = false

    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(
                colors: [Theme.accentDeep.opacity(0.35), .clear],
                center: drift ? UnitPoint(x: 0.35, y: 0.05) : UnitPoint(x: 0.65, y: 0.0),
                startRadius: 0, endRadius: 700
            )
            RadialGradient(
                colors: [Theme.glow.opacity(0.18), .clear],
                center: drift ? UnitPoint(x: 0.9, y: 0.95) : UnitPoint(x: 0.7, y: 1.0),
                startRadius: 0, endRadius: 520
            )
            StarField()
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeInOut(duration: 12).repeatForever(autoreverses: true)) { drift = true }
        }
    }
}

/// Faint stars that twinkle out of step with each other.
struct StarField: View {
    private static let stars: [(x: CGFloat, y: CGFloat, size: CGFloat, phase: Double)] = (0..<70).map { i in
        var generator = SeededGenerator(seed: UInt64(i + 1) &* 2_654_435_761)
        return (
            CGFloat.random(in: 0...1, using: &generator),
            CGFloat.random(in: 0...0.85, using: &generator),
            CGFloat.random(in: 1...2.4, using: &generator),
            Double.random(in: 0...(2 * .pi), using: &generator)
        )
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                for star in Self.stars {
                    let alpha = 0.15 + 0.35 * (0.5 + 0.5 * sin(t * 0.8 + star.phase))
                    let rect = CGRect(x: star.x * size.width, y: star.y * size.height, width: star.size, height: star.size)
                    canvas.fill(Path(ellipseIn: rect), with: .color(.white.opacity(alpha)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Repeatable random numbers, so the stars stay put between launches.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

// MARK: - Buttons

/// Rounded "pill" buttons for detail pages and the home banner. Prominent ones glow in the accent colours.
struct PillButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        PillLabel(configuration: configuration, prominent: prominent)
    }

    private struct PillLabel: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @ViewState private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.callout.weight(.semibold))
                .labelStyle(.titleAndIcon)
                // Never squeezed into a column of syllables: rows of these wrap instead (`FlowLayout`).
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .foregroundStyle(prominent ? Color.black : Color.white)
                .background {
                    if prominent {
                        Capsule().fill(Theme.accentGradient)
                    } else {
                        Capsule().fill(.white.opacity(hovering ? 0.18 : 0.1))
                    }
                }
                .overlay(Capsule().strokeBorder(.white.opacity(prominent ? 0.25 : 0.12)))
                .shadow(
                    color: prominent ? Theme.accentDeep.opacity(hovering ? 0.65 : 0.35) : .clear,
                    radius: hovering ? 18 : 9, y: 5
                )
                .scaleEffect(configuration.isPressed ? 0.95 : (hovering ? 1.04 : 1))
                .opacity(isEnabled ? 1 : 0.45)
                .animation(Theme.hoverSpring, value: hovering)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
        }
    }
}

// MARK: - Playing

/// Opens a player window for an item; for a show or season its next episode; for a playlist its first item.
@MainActor
struct PlayLauncher {
    let app: AppModel
    let openWindow: OpenWindowAction

    /// `isPrivate`: plays without updating watch history or Continue Watching.
    func play(_ item: PlexItem, resume: Bool = true, playlist: PlexItem? = nil, isPrivate: Bool = false) {
        if item.isPlayable {
            openWindow(value: PlayRequest(
                ratingKey: item.ratingKey, resume: resume,
                serverID: item.serverID, playlistKey: playlist?.ratingKey, isPrivate: isPrivate
            ))
        } else if item.isContainer {
            Task {
                if let episode = await app.episodeToPlay(in: item) {
                    openWindow(value: PlayRequest(
                        ratingKey: episode.ratingKey, resume: resume, serverID: episode.serverID, isPrivate: isPrivate
                    ))
                }
            }
        } else if item.isPlaylist {
            Task {
                guard let server = app.server(for: item),
                      let first = try? await server.playlistItems(item.ratingKey).first(where: \.isPlayable)
                else { return }
                openWindow(value: PlayRequest(
                    ratingKey: first.ratingKey, resume: resume,
                    serverID: first.serverID, playlistKey: item.ratingKey, isPrivate: isPrivate
                ))
            }
        }
    }
}

struct ItemContextMenu: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let launcher = PlayLauncher(app: app, openWindow: openWindow)
        if item.isPlayable || item.isContainer || item.isPlaylist {
            Button(item.progress != nil ? "Resume" : "Play") { launcher.play(item) }
            if item.progress != nil {
                Button("Play from Beginning") { launcher.play(item, resume: false) }
            }
            Button("Play Privately") { launcher.play(item, isPrivate: true) }
        }
        if item.type == "show" {
            Button("Shuffle Episodes") { launcher.openWindow(value: PlayRequest.shuffle(item)) }
            let inMix = SleepMix.shared.contains(item)
            Button(inMix ? "Remove from Sleep Mix" : "Add to Sleep Mix") { SleepMix.shared.toggle(item) }
        }
        if item.isPlayable || item.isContainer {
            Divider()
            Button(item.isWatched ? "Mark as Unwatched" : "Mark as Watched") {
                Task { await app.setWatched(item, !item.isWatched) }
            }
        }
        if app.canManage(item) {
            Divider()
            ManageItemButtons(item: item)
        }
    }
}

// MARK: - Cards

/// A poster that lifts and glows when the pointer is over it.
struct PosterCard: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @ViewState private var hovering = false

    private var aspect: CGFloat { item.isPlaylist ? 1 : 2 / 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Color.clear
                .aspectRatio(aspect, contentMode: .fit)
                .overlay {
                    RemoteImage(url: app.server(for: item)?.imageURL(
                        item.posterPath, width: 360, height: Int(360 / aspect)
                    ))
                }
                .overlay {
                    // A light sheen across the artwork on hover.
                    LinearGradient(
                        colors: [.white.opacity(hovering ? 0.16 : 0), .clear],
                        startPoint: .topLeading, endPoint: .center
                    )
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topTrailing) { ItemBadge(item: item) }
                .overlay(alignment: .bottom) {
                    if let progress = item.progress {
                        ProgressStrip(value: progress).padding(.horizontal, 8).padding(.bottom, 8)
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
                    radius: hovering ? 20 : 6, y: hovering ? 12 : 3
                )
                .scaleEffect(hovering ? 1.05 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.cardTitle)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(hovering ? Color.white : Color.primary)
                    .lineLimit(1)
                Text(item.cardSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .offset(y: hovering ? 4 : 0)
        }
        .contentShape(Rectangle())
        .onHover { over in withAnimation(Theme.hoverSpring) { hovering = over } }
    }
}

/// Wide card for "Continue Watching": the title sits on the artwork, and clicking resumes straight away.
struct ContinueCard: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var hovering = false

    private var subtitle: String {
        [item.type == "episode" ? item.cardSubtitle : nil, item.remainingText].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Button {
            PlayLauncher(app: app, openWindow: openWindow).play(item)
        } label: {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { RemoteImage(url: app.server(for: item)?.imageURL(item.landscapePath, width: 640, height: 360)) }
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.cardTitle)
                            .font(.headline)
                            .lineLimit(1)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                                .lineLimit(1)
                        }
                        if let progress = item.progress {
                            ProgressStrip(value: progress).padding(.top, 2)
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(12)
                }
                .overlay {
                    if hovering {
                        PlayGlyph(size: 50).transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            hovering ? AnyShapeStyle(Theme.accentGradient) : AnyShapeStyle(Color.white.opacity(0.08)),
                            lineWidth: hovering ? 2 : 1
                        )
                )
                .shadow(
                    color: hovering ? Theme.accentDeep.opacity(0.5) : .black.opacity(0.35),
                    radius: hovering ? 20 : 6, y: hovering ? 12 : 3
                )
                .scaleEffect(hovering ? 1.04 : 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(Theme.hoverSpring) { hovering = over } }
        .contextMenu { ItemContextMenu(item: item) }
    }
}

// MARK: - Rows

/// A titled, sideways-scrolling row. Arrow buttons appear on hover to page through it, and
/// trackpad scrolling settles on a card edge.
struct MediaRow<Item: Identifiable, Card: View>: View {
    let title: String
    var subtitle: String? = nil
    let items: [Item]
    let itemWidth: CGFloat
    var spacing: CGFloat = 18
    @ViewBuilder let card: (Item) -> Card
    @ViewState private var hovering = false
    @ViewState private var leadingID: Item.ID?
    @ViewState private var visibleWidth: CGFloat = 800

    private var leadingIndex: Int {
        leadingID.flatMap { id in items.firstIndex { $0.id == id } } ?? 0
    }

    private var pageSize: Int { max(1, Int(visibleWidth / (itemWidth + spacing)) - 1) }
    private var canGoBack: Bool { leadingIndex > 0 }
    private var canGoForward: Bool { leadingIndex + pageSize + 1 < items.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.title2.weight(.bold))
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    pagerButton("chevron.left", enabled: canGoBack) { page(-1) }
                    pagerButton("chevron.right", enabled: canGoForward) { page(1) }
                }
                .opacity(hovering && items.count > pageSize ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: hovering)
            }
            .padding(.horizontal, 32)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    ForEach(items) { item in
                        card(item).frame(width: itemWidth)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 32)
                .padding(.vertical, 14)
            }
            .scrollPosition(id: $leadingID, anchor: .leading)
            .scrollTargetBehavior(.viewAligned)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { visibleWidth = $0 }
        }
        .onHover { hovering = $0 }
    }

    private func pagerButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .frame(width: 28, height: 28)
                .background(.white.opacity(enabled ? 0.12 : 0.04), in: Circle())
                .foregroundStyle(.white.opacity(enabled ? 0.9 : 0.3))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func page(_ direction: Int) {
        guard !items.isEmpty else { return }
        let target = min(max(leadingIndex + direction * pageSize, 0), items.count - 1)
        withAnimation(Theme.spring) { leadingID = items[target].id }
    }
}

/// A row that carries on below when it runs out of width, like words in a paragraph.
struct FlowLayout: Layout {
    var spacing: CGFloat = 10

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func rows(_ subviews: Subviews, within maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            // Half a point of slack, so rounding can't push the last item down.
            if let last = rows.last, last.width + spacing + size.width <= maxWidth + 0.5 {
                rows[rows.count - 1].width += spacing + size.width
            } else {
                rows.append(Row(width: size.width))
            }
            rows[rows.count - 1].items.append((index, size))
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
        }
        return rows
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = self.rows(subviews, within: proposal.width ?? .infinity)
        return CGSize(
            width: rows.map(\.width).max() ?? 0,
            height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, within: bounds.width) {
            var x = bounds.minX
            for (index, size) in row.items {
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    anchor: .topLeading, proposal: ProposedViewSize(size)
                )
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
}
