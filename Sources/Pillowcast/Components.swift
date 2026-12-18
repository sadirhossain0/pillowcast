import AppKit
import SwiftUI

enum Theme {
    static let accent = Color(red: 0.66, green: 0.60, blue: 1.0)
    static let background = Color(red: 0.067, green: 0.063, blue: 0.10)
    static let card = Color.white.opacity(0.06)
}

// MARK: - Images

/// Poster and artwork cache, so scrolling back through a library doesn't refetch every image.
@MainActor
final class ImageCache {
    static let shared = ImageCache()

    private let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 800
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

struct RemoteImage: View {
    let url: URL?
    @ViewState private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Color.white.opacity(0.05))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            if let hit = ImageCache.shared.cached(url) {
                image = hit
                return
            }
            image = nil
            let loaded = await ImageCache.shared.load(url)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

// MARK: - Small pieces

struct ProgressStrip: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(.black.opacity(0.55))
                Rectangle().fill(Theme.accent).frame(width: geo.size.width * value)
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
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(.black)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.accent, in: Capsule())
                .padding(6)
        } else if item.isWatched {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.black, Theme.accent)
                .padding(6)
        }
    }
}

struct AppMark: View {
    var size: CGFloat = 96

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.23, style: .continuous)
            .fill(LinearGradient(
                colors: [Color(red: 0.36, green: 0.27, blue: 0.86), Color(red: 0.10, green: 0.08, blue: 0.30)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            ))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: size * 0.46, weight: .medium))
                    .foregroundStyle(.white)
                    .offset(x: -size * 0.02, y: size * 0.01)
            }
            .shadow(color: Color(red: 0.36, green: 0.27, blue: 0.86).opacity(0.45), radius: size * 0.2, y: size * 0.06)
    }
}

struct NightBackdrop: View {
    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(
                colors: [Color(red: 0.22, green: 0.17, blue: 0.45).opacity(0.75), .clear],
                center: .top, startRadius: 0, endRadius: 650
            )
        }
        .ignoresSafeArea()
    }
}

// MARK: - Cards

/// Opens a player window for an item; for a show or season, its next episode.
@MainActor
struct PlayLauncher {
    let app: AppModel
    let openWindow: OpenWindowAction

    func play(_ item: PlexItem, resume: Bool = true) {
        if item.isPlayable {
            openWindow(value: PlayRequest(ratingKey: item.ratingKey, resume: resume))
        } else if item.isContainer {
            Task {
                if let episode = await app.episodeToPlay(in: item) {
                    openWindow(value: PlayRequest(ratingKey: episode.ratingKey, resume: resume))
                }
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
        if item.isPlayable || item.isContainer {
            Button(item.progress != nil ? "Resume" : "Play") { launcher.play(item) }
            if item.progress != nil {
                Button("Play from Beginning") { launcher.play(item, resume: false) }
            }
            Divider()
        }
        Button(item.isWatched ? "Mark as Unwatched" : "Mark as Watched") {
            Task { await app.setWatched(item, !item.isWatched) }
        }
    }
}

struct PosterCard: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @ViewState private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay { RemoteImage(url: app.server?.imageURL(item.posterPath, width: 320, height: 480)) }
                .overlay(alignment: .topTrailing) { ItemBadge(item: item) }
                .overlay(alignment: .bottom) {
                    if let progress = item.progress { ProgressStrip(value: progress) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(.white.opacity(hovering ? 0.55 : 0.08), lineWidth: hovering ? 2 : 1)
                )
                .shadow(color: .black.opacity(0.45), radius: hovering ? 14 : 5, y: hovering ? 8 : 3)
                .scaleEffect(hovering ? 1.03 : 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.cardTitle)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Text(item.cardSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .contentShape(Rectangle())
        .onHover { over in withAnimation(.easeOut(duration: 0.15)) { hovering = over } }
    }
}

/// Wide card used for "Continue Watching": clicking resumes straight away.
struct ContinueCard: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @ViewState private var hovering = false

    var body: some View {
        Button {
            PlayLauncher(app: app, openWindow: openWindow).play(item)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay { RemoteImage(url: app.server?.imageURL(item.landscapePath, width: 600, height: 338)) }
                    .overlay {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 44))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.black, .white.opacity(0.92))
                            .shadow(radius: 6)
                            .opacity(hovering ? 1 : 0)
                    }
                    .overlay(alignment: .bottom) {
                        if let progress = item.progress { ProgressStrip(value: progress) }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(hovering ? 0.55 : 0.08), lineWidth: hovering ? 2 : 1)
                    )
                    .shadow(color: .black.opacity(0.45), radius: hovering ? 14 : 5, y: hovering ? 8 : 3)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.cardTitle)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text([item.type == "episode" ? item.cardSubtitle : nil, item.remainingText]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in withAnimation(.easeOut(duration: 0.15)) { hovering = over } }
        .contextMenu { ItemContextMenu(item: item) }
    }
}
