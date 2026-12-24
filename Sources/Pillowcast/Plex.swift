import Foundation
import os
import Security
import SystemConfiguration

/// Sign-in and Keychain events, readable later with `log show --predicate 'subsystem == "app.pillowcast.player"'`.
let authLog = Logger(subsystem: "app.pillowcast.player", category: "auth")

// MARK: - Client identity

/// The headers every Plex request carries, so the server and plex.tv know which app and device is asking.
enum PlexIdentity {
    static let product = "Pillowcast"
    static let version = "1.0"

    static let clientIdentifier: String = {
        let key = "plexClientIdentifier"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    /// Header values must be plain ASCII, and Mac names often contain a curly apostrophe.
    static let deviceName: String = {
        let raw = (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
        let ascii = String(String.UnicodeScalarView(
            raw.replacingOccurrences(of: "\u{2019}", with: "'").unicodeScalars.filter(\.isASCII)
        ))
        return ascii.isEmpty ? "Mac" : ascii
    }()

    static let platformVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }()

    /// The platform named when asking for a converted stream. Plex picks its conversion settings
    /// by platform and has none for "macOS", so it answered those requests with 400 Bad Request.
    /// The tvOS profile suits AVPlayer: HLS with H.264, and AAC, AC3 or E-AC3 sound copied as is.
    static let streamingPlatform = "tvOS"

    static var headers: [String: String] {
        [
            "Accept": "application/json",
            "X-Plex-Client-Identifier": clientIdentifier,
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Platform": "macOS",
            "X-Plex-Platform-Version": platformVersion,
            "X-Plex-Device": "Mac",
            "X-Plex-Device-Name": deviceName,
            "X-Plex-Provides": "player",
        ]
    }
}

// MARK: - Errors and HTTP

enum PlexError: LocalizedError {
    case http(Int)
    case invalidResponse
    case message(String)

    var errorDescription: String? {
        switch self {
        case .http(401): "Your Plex sign-in has expired. Please sign in again."
        case .http(let code): "The server answered with an error (HTTP \(code))."
        case .invalidResponse: "The server sent a response Pillowcast couldn't read."
        case .message(let text): text
        }
    }
}

enum Query {
    private static let allowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    static func encode(_ items: [(String, String)]) -> String {
        items.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
    }
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        config.httpMaximumConnectionsPerHost = 8
        config.urlCache = URLCache(memoryCapacity: 64 << 20, diskCapacity: 512 << 20)
        return URLSession(configuration: config)
    }()

    static func request(
        _ url: URL,
        method: String = "GET",
        token: String? = nil,
        timeout: TimeInterval? = nil,
        extraHeaders: [String: String] = [:]
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in PlexIdentity.headers { request.setValue(value, forHTTPHeaderField: name) }
        for (name, value) in extraHeaders { request.setValue(value, forHTTPHeaderField: name) }
        if let token {
            request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
            // Signed requests answer per profile, so never reuse a cached reply from another profile.
            request.cachePolicy = .reloadIgnoringLocalCacheData
        }
        if let timeout { request.timeoutInterval = timeout }
        return request
    }

    @discardableResult
    static func data(
        _ url: URL,
        method: String = "GET",
        token: String? = nil,
        timeout: TimeInterval? = nil,
        extraHeaders: [String: String] = [:]
    ) async throws -> Data {
        let req = request(url, method: method, token: token, timeout: timeout, extraHeaders: extraHeaders)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw PlexError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw PlexError.http(http.statusCode) }
        return data
    }

    static func json<T: Decodable>(
        _ type: T.Type,
        _ url: URL,
        method: String = "GET",
        token: String? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        let body = try await data(url, method: method, token: token, timeout: timeout)
        do {
            return try JSONDecoder().decode(T.self, from: body)
        } catch {
            throw PlexError.invalidResponse
        }
    }
}

// MARK: - Lenient decoding
// Plex is loose about JSON types (numbers sometimes arrive as strings, arrays go missing when
// empty), so every model decodes field by field and never fails on one odd value.

struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    func string(_ key: Key) -> String? {
        if let v = try? decodeIfPresent(String.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return String(v) }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return String(v) }
        return nil
    }

    func int(_ key: Key) -> Int? {
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return Int(v) }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) ?? Double(s).map { Int($0) } }
        return nil
    }

    func double(_ key: Key) -> Double? {
        if let v = try? decodeIfPresent(Double.self, forKey: key) { return v }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Double(s) }
        return nil
    }

    func bool(_ key: Key) -> Bool? {
        if let v = try? decodeIfPresent(Bool.self, forKey: key) { return v }
        if let v = try? decodeIfPresent(Int.self, forKey: key) { return v != 0 }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s == "1" || s.lowercased() == "true" }
        return nil
    }

    func list<T: Decodable>(_ key: Key) -> [T] {
        (try? decodeIfPresent([Lossy<T>].self, forKey: key))?.compactMap(\.value) ?? []
    }
}

// MARK: - plex.tv models

struct PlexPin: Decodable {
    let id: Int
    let code: String
    let authToken: String?
}

struct PlexUser: Decodable {
    let id: Int?
    let uuid: String?
    let username: String?
    let title: String?
    let thumb: String?

    var displayName: String { title ?? username ?? "Plex user" }
}

/// A profile in the account's Plex Home (family members, kids, guests).
struct PlexHomeUser: Decodable, Identifiable, Hashable, Sendable {
    let id: Int
    let uuid: String
    let title: String
    let isAdmin: Bool
    /// Switching to this profile needs its PIN.
    let isProtected: Bool

    enum CodingKeys: String, CodingKey {
        case id, uuid, title, username, friendlyName, admin
        case isProtected = "protected"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.int(.id) ?? 0
        uuid = c.string(.uuid) ?? ""
        title = c.string(.title) ?? c.string(.friendlyName) ?? c.string(.username) ?? "Profile"
        isAdmin = c.bool(.admin) ?? false
        isProtected = c.bool(.isProtected) ?? false
    }

    /// The older plex.tv endpoints answer in XML: `<User id="…" uuid="…" title="…" protected="1" …/>`.
    init(attributes a: [String: String]) {
        id = Int(a["id"] ?? "") ?? 0
        uuid = a["uuid"] ?? ""
        title = a["title"] ?? a["username"] ?? "Profile"
        isAdmin = a["admin"] == "1" || a["admin"] == "true"
        isProtected = a["protected"] == "1" || a["protected"] == "true"
    }
}

/// Collects each element's attributes from a small XML document.
final class XMLAttributeCollector: NSObject, XMLParserDelegate {
    private(set) var elements: [(name: String, attributes: [String: String])] = []

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]
    ) {
        elements.append((elementName, attributeDict))
    }

    static func parse(_ data: Data) -> [(name: String, attributes: [String: String])] {
        let collector = XMLAttributeCollector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        parser.parse()
        return collector.elements
    }
}

struct PlexConnection: Decodable, Hashable, Sendable {
    let uri: String
    let local: Bool
    let relay: Bool
    let ipv6: Bool
    let proto: String

    enum CodingKeys: String, CodingKey {
        case uri, local, relay
        case ipv6 = "IPv6"
        case proto = "protocol"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uri = c.string(.uri) ?? ""
        local = c.bool(.local) ?? false
        relay = c.bool(.relay) ?? false
        ipv6 = c.bool(.ipv6) ?? false
        proto = c.string(.proto) ?? ""
    }

    /// Lower is better: local HTTPS, local HTTP, remote, then Plex's slow relay.
    var rank: Int {
        if relay { return 3 }
        if local { return proto == "https" ? 0 : 1 }
        return 2
    }
}

struct PlexResource: Decodable, Identifiable, Hashable, Sendable {
    let name: String
    let product: String
    let provides: String
    let clientIdentifier: String
    let accessToken: String?
    let owned: Bool
    let presence: Bool
    let connections: [PlexConnection]

    var id: String { clientIdentifier }
    var isServer: Bool { provides.split(separator: ",").contains("server") }

    enum CodingKeys: String, CodingKey {
        case name, product, provides, clientIdentifier, accessToken, owned, presence, connections
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.string(.name) ?? "Plex Server"
        product = c.string(.product) ?? ""
        provides = c.string(.provides) ?? ""
        clientIdentifier = c.string(.clientIdentifier) ?? UUID().uuidString
        accessToken = c.string(.accessToken)
        owned = c.bool(.owned) ?? false
        presence = c.bool(.presence) ?? true
        connections = c.list(.connections)
    }
}

// MARK: - Media server models

struct PlexLibrary: Decodable, Identifiable, Hashable, Sendable {
    let key: String
    let title: String
    let type: String
    /// The server this library lives on (its machine identifier), filled in after loading.
    var serverID = ""

    var id: String { serverID + "/" + key }

    enum CodingKeys: String, CodingKey { case key, title, type }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = c.string(.key) ?? ""
        title = c.string(.title) ?? "Library"
        type = c.string(.type) ?? ""
    }
}

struct PlexStream: Decodable, Identifiable, Hashable, Sendable {
    let id: Int
    let streamType: Int
    let codec: String?
    let displayTitle: String?
    let extendedDisplayTitle: String?
    let title: String?
    let language: String?
    let selected: Bool
    let isDefault: Bool

    var label: String { extendedDisplayTitle ?? displayTitle ?? title ?? language ?? "Track \(id)" }

    enum CodingKeys: String, CodingKey {
        case id, streamType, codec, displayTitle, extendedDisplayTitle, title, language, selected
        case isDefault = "default"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.int(.id) ?? 0
        streamType = c.int(.streamType) ?? 0
        codec = c.string(.codec)
        displayTitle = c.string(.displayTitle)
        extendedDisplayTitle = c.string(.extendedDisplayTitle)
        title = c.string(.title)
        language = c.string(.language)
        selected = c.bool(.selected) ?? false
        isDefault = c.bool(.isDefault) ?? false
    }
}

struct PlexPart: Decodable, Hashable, Sendable {
    let id: Int
    let key: String?
    /// Where the file is on the server. Only the server's owner is told.
    let file: String?
    let container: String?
    let duration: Int?
    /// "sd" when the server has made timeline preview thumbnails for this file.
    let indexes: String?
    let streams: [PlexStream]

    var hasPreviewThumbnails: Bool { indexes?.contains("sd") == true }

    enum CodingKeys: String, CodingKey {
        case id, key, file, container, duration, indexes
        case streams = "Stream"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.int(.id) ?? 0
        key = c.string(.key)
        file = c.string(.file)
        container = c.string(.container)
        duration = c.int(.duration)
        indexes = c.string(.indexes)
        streams = c.list(.streams)
    }
}

struct PlexMedia: Decodable, Hashable, Sendable {
    let duration: Int?
    let container: String?
    let videoCodec: String?
    let audioCodec: String?
    let videoResolution: String?
    let parts: [PlexPart]

    enum CodingKeys: String, CodingKey {
        case duration, container, videoCodec, audioCodec, videoResolution
        case parts = "Part"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        duration = c.int(.duration)
        container = c.string(.container)
        videoCodec = c.string(.videoCodec)
        audioCodec = c.string(.audioCodec)
        videoResolution = c.string(.videoResolution)
        parts = c.list(.parts)
    }
}

/// Where Plex detected an intro or the credits (needs Plex Pass on the server to be detected).
struct PlexMarker: Decodable, Identifiable, Hashable, Sendable {
    let id: Int
    let type: String
    /// Seconds.
    let start: Double
    let end: Double
    /// For credits: true when nothing but credits follows.
    let isFinal: Bool

    var isIntro: Bool { type == "intro" }
    var isCredits: Bool { type == "credits" }

    enum CodingKeys: String, CodingKey {
        case id, type, startTimeOffset, endTimeOffset
        case isFinal = "final"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = c.string(.type) ?? ""
        start = Double(c.int(.startTimeOffset) ?? 0) / 1000
        end = Double(c.int(.endTimeOffset) ?? 0) / 1000
        id = c.int(.id) ?? Int(start * 1000)
        isFinal = c.bool(.isFinal) ?? false
    }
}

/// An actor and the character they play, with their photo.
struct PlexRole: Decodable, Identifiable, Hashable, Sendable {
    /// Plex's tag id: filters a library to this actor's titles.
    let tagID: Int?
    let name: String
    let character: String?
    let thumb: String?

    var id: String { "\(tagID ?? 0)-\(name)" }

    enum CodingKeys: String, CodingKey { case id, tag, role, thumb }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tagID = c.int(.id)
        name = c.string(.tag) ?? ""
        character = c.string(.role)
        thumb = c.string(.thumb)
    }
}

private struct PlexTag: Decodable {
    let tag: String
    enum CodingKeys: String, CodingKey { case tag }
    init(from decoder: Decoder) throws {
        tag = (try decoder.container(keyedBy: CodingKeys.self)).string(.tag) ?? ""
    }
}

/// One movie, show, season or episode ("Metadata" in Plex's API).
struct PlexItem: Decodable, Identifiable, Hashable, Sendable {
    let ratingKey: String
    let key: String
    let type: String
    let title: String
    let summary: String?
    let year: Int?
    let thumb: String?
    let art: String?
    let parentThumb: String?
    let grandparentThumb: String?
    let grandparentArt: String?
    let parentTitle: String?
    let grandparentTitle: String?
    let parentRatingKey: String?
    let grandparentRatingKey: String?
    let index: Int?
    let parentIndex: Int?
    let duration: Int?
    let viewOffset: Int?
    let viewCount: Int?
    let leafCount: Int?
    let viewedLeafCount: Int?
    let childCount: Int?
    let contentRating: String?
    let audienceRating: Double?
    let rating: Double?
    let originallyAvailableAt: String?
    let genres: [String]
    let directors: [String]
    let writers: [String]
    let roles: [PlexRole]
    let media: [PlexMedia]
    let markers: [PlexMarker]
    /// For extras: "trailer", "behindTheScenes", "deletedScene", …
    let subtype: String?
    let extraType: Int?
    /// A playlist's mosaic of its items' posters.
    let composite: String?
    let tagline: String?
    let studio: String?
    let addedAt: Int?
    let lastViewedAt: Int?
    let librarySectionID: Int?
    /// The server this item lives on (its machine identifier), filled in after loading.
    var serverID = ""

    /// Unique across servers: two servers can use the same ratingKey.
    var id: String { serverID + "/" + ratingKey }
    var cast: [String] { roles.map(\.name) }

    enum CodingKeys: String, CodingKey {
        case ratingKey, key, type, title, summary, year, thumb, art, parentThumb, grandparentThumb
        case grandparentArt, parentTitle, grandparentTitle, parentRatingKey, grandparentRatingKey
        case index, parentIndex, duration, viewOffset, viewCount, leafCount, viewedLeafCount
        case childCount, contentRating, audienceRating, rating, originallyAvailableAt
        case subtype, extraType, composite, tagline, studio, addedAt, lastViewedAt, librarySectionID
        case genre = "Genre", director = "Director", writer = "Writer", role = "Role", media = "Media", marker = "Marker"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ratingKey = c.string(.ratingKey) ?? ""
        key = c.string(.key) ?? ""
        type = c.string(.type) ?? ""
        title = c.string(.title) ?? ""
        summary = c.string(.summary)
        year = c.int(.year)
        thumb = c.string(.thumb)
        art = c.string(.art)
        parentThumb = c.string(.parentThumb)
        grandparentThumb = c.string(.grandparentThumb)
        grandparentArt = c.string(.grandparentArt)
        parentTitle = c.string(.parentTitle)
        grandparentTitle = c.string(.grandparentTitle)
        parentRatingKey = c.string(.parentRatingKey)
        grandparentRatingKey = c.string(.grandparentRatingKey)
        index = c.int(.index)
        parentIndex = c.int(.parentIndex)
        duration = c.int(.duration)
        viewOffset = c.int(.viewOffset)
        viewCount = c.int(.viewCount)
        leafCount = c.int(.leafCount)
        viewedLeafCount = c.int(.viewedLeafCount)
        childCount = c.int(.childCount)
        contentRating = c.string(.contentRating)
        audienceRating = c.double(.audienceRating)
        rating = c.double(.rating)
        originallyAvailableAt = c.string(.originallyAvailableAt)
        genres = (c.list(.genre) as [PlexTag]).map(\.tag)
        directors = (c.list(.director) as [PlexTag]).map(\.tag)
        writers = (c.list(.writer) as [PlexTag]).map(\.tag)
        roles = (c.list(.role) as [PlexRole]).filter { !$0.name.isEmpty }
        subtype = c.string(.subtype)
        extraType = c.int(.extraType)
        composite = c.string(.composite)
        tagline = c.string(.tagline)
        studio = c.string(.studio)
        addedAt = c.int(.addedAt)
        lastViewedAt = c.int(.lastViewedAt)
        librarySectionID = c.int(.librarySectionID)
        media = c.list(.media)
        markers = (c.list(.marker) as [PlexMarker])
            .filter { ($0.isIntro || $0.isCredits) && $0.end > $0.start }
            .sorted { $0.start < $1.start }
    }

    static func == (a: PlexItem, b: PlexItem) -> Bool {
        a.serverID == b.serverID && a.ratingKey == b.ratingKey && a.viewOffset == b.viewOffset
            && a.viewCount == b.viewCount && a.viewedLeafCount == b.viewedLeafCount
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(serverID)
        hasher.combine(ratingKey)
    }

    // MARK: Presentation helpers

    var isPlayable: Bool { ["movie", "episode", "clip"].contains(type) }
    var isContainer: Bool { type == "show" || type == "season" }
    var isCollection: Bool { type == "collection" }
    var isPlaylist: Bool { type == "playlist" }

    /// What kind of extra this is: "Trailer", "Behind the Scenes", …
    var extraLabel: String {
        switch subtype ?? "" {
        case "trailer": return "Trailer"
        case "behindTheScenes": return "Behind the Scenes"
        case "deletedScene": return "Deleted Scene"
        case "featurette": return "Featurette"
        case "interview": return "Interview"
        case "sceneOrSample", "scene": return "Scene"
        case "short": return "Short"
        default: break
        }
        switch extraType ?? 0 {
        case 1: return "Trailer"
        case 2: return "Deleted Scene"
        case 3: return "Interview"
        case 5: return "Behind the Scenes"
        case 6: return "Scene"
        case 9: return "Featurette"
        case 10: return "Short"
        default: return "Extra"
        }
    }

    var isTrailer: Bool { subtype == "trailer" || extraType == 1 }

    var isWatched: Bool {
        if isContainer { return (leafCount ?? 0) > 0 && viewedLeafCount == leafCount }
        return (viewCount ?? 0) > 0
    }

    var unwatchedCount: Int? {
        guard isContainer, let leaves = leafCount else { return nil }
        let left = leaves - (viewedLeafCount ?? 0)
        return left > 0 ? left : nil
    }

    /// Fraction watched, for items that were started but not finished.
    var progress: Double? {
        guard let offset = viewOffset, offset > 0, let total = duration, total > 0 else { return nil }
        return min(1, Double(offset) / Double(total))
    }

    var episodeCode: String? {
        guard type == "episode" else { return nil }
        return "S\(parentIndex ?? 0) · E\(index ?? 0)"
    }

    var posterPath: String? {
        switch type {
        case "episode": grandparentThumb ?? parentThumb ?? thumb
        case "season": thumb ?? parentThumb
        case "playlist": composite ?? thumb
        default: thumb
        }
    }

    var landscapePath: String? {
        type == "episode" ? (thumb ?? art ?? grandparentArt) : (art ?? thumb)
    }

    var backdropPath: String? { art ?? grandparentArt }

    var cardTitle: String {
        switch type {
        case "episode": grandparentTitle ?? title
        case "season": parentTitle ?? title
        default: title
        }
    }

    var cardSubtitle: String {
        switch type {
        case "episode": [episodeCode, title].compactMap { $0 }.joined(separator: " — ")
        case "season": title
        case "show": leafCount.map { "\($0) episode\($0 == 1 ? "" : "s")" } ?? year.map(String.init) ?? ""
        case "collection": childCount.map { "\($0) item\($0 == 1 ? "" : "s")" } ?? ""
        case "playlist": leafCount.map { "\($0) item\($0 == 1 ? "" : "s")" } ?? ""
        case "clip": extraLabel
        default: year.map(String.init) ?? ""
        }
    }

    var durationText: String? { duration.map(formatDuration(ms:)) }

    var remainingText: String? {
        guard let offset = viewOffset, let total = duration, offset > 0, total > offset else { return nil }
        return "\(formatDuration(ms: total - offset)) left"
    }

    var airDateText: String? {
        guard let raw = originallyAvailableAt else { return nil }
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        parser.locale = Locale(identifier: "en_US_POSIX")
        guard let date = parser.date(from: String(raw.prefix(10))) else { return nil }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}

struct PlexHub: Decodable, Identifiable, Sendable {
    var title: String
    let identifier: String
    var items: [PlexItem]
    var serverID = ""
    var serverName = ""

    var id: String { serverID + "/" + identifier + title }

    mutating func stamp(_ server: PlexServer) {
        serverID = server.machineID
        serverName = server.name
        for i in items.indices { items[i].serverID = server.machineID }
    }

    var isContinueWatching: Bool {
        let id = identifier.lowercased()
        // Current servers call it "home.continue"; older ones "home.ondeck" or "…continueWatching".
        return id == "home.continue" || id.hasSuffix(".continue")
            || id.contains("continuewatching") || id.contains("ondeck") || id.contains("inprogress")
    }

    enum CodingKeys: String, CodingKey {
        case title, hubIdentifier
        case items = "Metadata"
    }

    init(title: String, identifier: String, items: [PlexItem], serverID: String = "", serverName: String = "") {
        self.title = title
        self.identifier = identifier
        self.items = items
        self.serverID = serverID
        self.serverName = serverName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = c.string(.title) ?? ""
        identifier = c.string(.hubIdentifier) ?? UUID().uuidString
        items = c.list(.items)
    }
}

struct PlexContainer: Decodable {
    let size: Int?
    let totalSize: Int?
    var items: [PlexItem]
    var directories: [PlexLibrary]
    var hubs: [PlexHub]

    /// Marks everything in the response with the server it came from.
    mutating func stamp(_ server: PlexServer) {
        for i in items.indices { items[i].serverID = server.machineID }
        for i in directories.indices { directories[i].serverID = server.machineID }
        for i in hubs.indices { hubs[i].stamp(server) }
    }

    enum CodingKeys: String, CodingKey {
        case size, totalSize
        case items = "Metadata"
        case directories = "Directory"
        case hubs = "Hub"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = c.int(.size)
        totalSize = c.int(.totalSize)
        items = (c.list(.items) as [PlexItem]).filter { !$0.ratingKey.isEmpty }
        directories = c.list(.directories)
        hubs = c.list(.hubs)
    }
}

private struct Envelope: Decodable {
    let container: PlexContainer
    enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
}

// MARK: - plex.tv

enum PlexTV {
    static func createPin() async throws -> PlexPin {
        try await HTTP.json(PlexPin.self, URL(string: "https://plex.tv/api/v2/pins?strong=true")!, method: "POST")
    }

    static func checkPin(_ id: Int) async throws -> PlexPin {
        try await HTTP.json(PlexPin.self, URL(string: "https://plex.tv/api/v2/pins/\(id)")!)
    }

    /// The page where the person approves this app with their own Plex account, in their browser.
    static func authURL(code: String) -> URL {
        let params = Query.encode([
            ("clientID", PlexIdentity.clientIdentifier),
            ("code", code),
            ("context[device][product]", PlexIdentity.product),
        ])
        return URL(string: "https://app.plex.tv/auth#?\(params)")!
    }

    static func user(token: String) async throws -> PlexUser {
        try await HTTP.json(PlexUser.self, URL(string: "https://plex.tv/api/v2/user")!, token: token)
    }

    static func resources(token: String) async throws -> [PlexResource] {
        let url = URL(string: "https://plex.tv/api/v2/resources?includeHttps=1&includeRelay=1&includeIPv6=1")!
        return try await HTTP.json([Lossy<PlexResource>].self, url, token: token).compactMap(\.value)
    }

    // MARK: Plex Home profiles

    private struct HomeUsersEnvelope: Decodable {
        let users: [PlexHomeUser]
        enum CodingKeys: String, CodingKey { case users }
        init(from decoder: Decoder) throws {
            users = (try decoder.container(keyedBy: CodingKeys.self)).list(.users)
        }
    }

    /// The account's Plex Home profiles. Uses the v2 JSON endpoint, falling back to the older XML one.
    static func homeUsers(token: String) async throws -> [PlexHomeUser] {
        if let data = try? await HTTP.data(URL(string: "https://plex.tv/api/v2/home/users")!, token: token),
           let home = try? JSONDecoder().decode(HomeUsersEnvelope.self, from: data), !home.users.isEmpty
        {
            return home.users
        }
        let data = try await HTTP.data(URL(string: "https://plex.tv/api/home/users")!, token: token)
        if let home = try? JSONDecoder().decode(HomeUsersEnvelope.self, from: data), !home.users.isEmpty {
            return home.users
        }
        return XMLAttributeCollector.parse(data)
            .filter { $0.name == "User" }
            .map { PlexHomeUser(attributes: $0.attributes) }
    }

    /// Switches to another Plex Home profile and returns that profile's token.
    /// `pin` is the profile's PIN, typed in by the person, for protected profiles.
    static func switchHomeUser(_ user: PlexHomeUser, pin: String?, token: String) async throws -> String {
        var query: [(String, String)] = []
        if let pin, !pin.isEmpty { query.append(("pin", pin)) }
        let suffix = query.isEmpty ? "" : "?" + Query.encode(query)
        let endpoints = [
            "https://plex.tv/api/v2/home/users/\(user.uuid)/switch",
            "https://plex.tv/api/home/users/\(user.id)/switch",
        ]
        var lastError: Error = PlexError.invalidResponse
        for endpoint in endpoints {
            guard let url = URL(string: endpoint + suffix) else { continue }
            do {
                let data = try await HTTP.data(url, method: "POST", token: token)
                if let newToken = extractToken(from: data) { return newToken }
            } catch PlexError.http(let code) where [401, 403, 422].contains(code) {
                throw PlexError.message(
                    (pin ?? "").isEmpty ? "\(user.title) is protected with a PIN." : "That PIN isn't right."
                )
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func extractToken(from data: Data) -> String? {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in ["authToken", "authenticationToken"] {
                if let value = json[key] as? String, !value.isEmpty { return value }
            }
        }
        for element in XMLAttributeCollector.parse(data) {
            if let value = element.attributes["authenticationToken"] ?? element.attributes["authToken"], !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

// MARK: - Streaming quality

/// How big Plex draws subtitles into the picture (the server burns them in, so size is the style it offers).
enum SubtitleSize: Int, CaseIterable, Identifiable {
    case small = 75, medium = 100, large = 125, larger = 150, huge = 200

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        case .larger: "Larger"
        case .huge: "Huge"
        }
    }

    static var current: SubtitleSize {
        SubtitleSize(rawValue: UserDefaults.standard.integer(forKey: Prefs.subtitleSize)) ?? .medium
    }
}

enum StreamQuality: String, CaseIterable, Identifiable {
    case original, mbps20, mbps12, mbps8, mbps4, mbps2

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: "Maximum (play original when possible)"
        case .mbps20: "20 Mbps, 1080p"
        case .mbps12: "12 Mbps, 1080p"
        case .mbps8: "8 Mbps, 1080p"
        case .mbps4: "4 Mbps, 720p"
        case .mbps2: "2 Mbps, 720p"
        }
    }

    var maxBitrate: Int? {
        switch self {
        case .original: nil
        case .mbps20: 20_000
        case .mbps12: 12_000
        case .mbps8: 8_000
        case .mbps4: 4_000
        case .mbps2: 2_000
        }
    }

    var resolution: String {
        switch self {
        case .original: "3840x2160"
        case .mbps20, .mbps12, .mbps8: "1920x1080"
        case .mbps4, .mbps2: "1280x720"
        }
    }

    static var current: StreamQuality {
        StreamQuality(rawValue: UserDefaults.standard.string(forKey: Prefs.quality) ?? "") ?? .original
    }
}

// MARK: - A connected media server

struct PlexServer: Hashable, Sendable {
    let name: String
    let machineID: String
    let baseURL: URL
    let token: String
    let isLocal: Bool
    /// The signed-in account owns it, so it can change its settings and libraries.
    var isOwned = false

    func url(_ path: String, _ query: [(String, String)] = [], includeToken: Bool = false) -> URL {
        var items = query
        if includeToken { items.append(("X-Plex-Token", token)) }
        var text = baseURL.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        text += path.hasPrefix("/") ? path : "/" + path
        if !items.isEmpty { text += (path.contains("?") ? "&" : "?") + Query.encode(items) }
        return URL(string: text) ?? baseURL
    }

    private func get(_ path: String, _ query: [(String, String)] = []) async throws -> PlexContainer {
        var container = try await HTTP.json(Envelope.self, url(path, query), token: token).container
        container.stamp(self)
        return container
    }

    func send(_ path: String, _ query: [(String, String)] = [], method: String = "GET") async throws {
        try await HTTP.data(url(path, query), method: method, token: token)
    }

    func libraries() async throws -> [PlexLibrary] {
        try await get("/library/sections").directories
    }

    func homeHubs() async throws -> [PlexHub] {
        try await get("/hubs", [("count", "16")]).hubs
    }

    func libraryItems(section: String, sort: String, unwatchedOnly: Bool, start: Int, size: Int) async throws
        -> (items: [PlexItem], total: Int)
    {
        var query = [
            ("sort", sort),
            ("X-Plex-Container-Start", "\(start)"),
            ("X-Plex-Container-Size", "\(size)"),
        ]
        if unwatchedOnly { query.append(("unwatched", "1")) }
        let container = try await get("/library/sections/\(section)/all", query)
        return (container.items, container.totalSize ?? container.size ?? container.items.count)
    }

    /// What you've played most in a library.
    func mostPlayed(section: String) async throws -> [PlexItem] {
        try await libraryItems(section: section, sort: "viewCount:desc", unwatchedOnly: false, start: 0, size: 10)
            .items.filter { ($0.viewCount ?? 0) > 0 }
    }

    func metadata(_ ratingKey: String) async throws -> PlexItem {
        guard let item = try await get("/library/metadata/\(ratingKey)", [("includeMarkers", "1")]).items.first else {
            throw PlexError.message("That item is no longer on the server.")
        }
        return item
    }

    func children(_ ratingKey: String) async throws -> [PlexItem] {
        try await get("/library/metadata/\(ratingKey)/children").items
    }

    func allLeaves(_ ratingKey: String) async throws -> [PlexItem] {
        try await get("/library/metadata/\(ratingKey)/allLeaves").items
    }

    func search(_ text: String) async throws -> [PlexItem] {
        let hubs = try await get("/hubs/search", [("query", text), ("limit", "30")]).hubs
        var seen = Set<String>()
        return hubs.flatMap(\.items).filter {
            ["movie", "show", "season", "episode"].contains($0.type) && seen.insert($0.ratingKey).inserted
        }
    }

    /// "More Like This": titles Plex suggests alongside this one.
    func related(_ ratingKey: String) async throws -> [PlexItem] {
        let container = try await get("/library/metadata/\(ratingKey)/related", [("count", "24")])
        var seen = Set<String>()
        return (container.hubs.flatMap(\.items) + container.items).filter {
            ["movie", "show"].contains($0.type) && $0.ratingKey != ratingKey && seen.insert($0.ratingKey).inserted
        }
    }

    /// Trailers, behind-the-scenes and other extras.
    func extras(_ ratingKey: String) async throws -> [PlexItem] {
        try await get("/library/metadata/\(ratingKey)/extras").items.filter { $0.type == "clip" }
    }

    func collections(section: String) async throws -> [PlexItem] {
        try await get("/library/sections/\(section)/collections").items
    }

    func playlists() async throws -> [PlexItem] {
        try await get("/playlists", [("playlistType", "video")]).items.filter(\.isPlaylist)
    }

    func playlistItems(_ ratingKey: String) async throws -> [PlexItem] {
        try await get("/playlists/\(ratingKey)/items").items
    }

    /// The items at a path Plex gave out, such as a collection's `key`.
    func items(at path: String) async throws -> [PlexItem] {
        try await get(path).items
    }

    /// The titles in one library that this actor appears in.
    func items(section: String, actorID: Int) async throws -> [PlexItem] {
        try await get("/library/sections/\(section)/all", [("actor", "\(actorID)")]).items
    }

    /// The timeline preview thumbnails for a file, in Roku's BIF format.
    func previewThumbnails(partID: Int) async throws -> Data {
        try await HTTP.data(url("/library/parts/\(partID)/indexes/sd"), token: token, timeout: 60)
    }

    func setWatched(_ ratingKey: String, _ watched: Bool) async throws {
        try await send(
            watched ? "/:/scrobble" : "/:/unscrobble",
            [("identifier", "com.plexapp.plugins.library"), ("key", ratingKey)]
        )
    }

    /// Sets where a video resumes from (what "Continue Watching" shows), without playing it.
    func setProgress(_ ratingKey: String, seconds: Double) async throws {
        try await send("/:/progress", [
            ("key", ratingKey),
            ("identifier", "com.plexapp.plugins.library"),
            ("time", "\(Int(seconds * 1000))"),
            ("state", "stopped"),
        ])
    }

    /// Saves the audio / subtitle choice on the server, the same way Plex's own apps do.
    func selectStreams(partID: Int, audioID: Int?, subtitleID: Int?) async throws {
        var query = [("allParts", "1")]
        if let audioID { query.append(("audioStreamID", "\(audioID)")) }
        if let subtitleID { query.append(("subtitleStreamID", "\(subtitleID)")) }
        try await send("/library/parts/\(partID)", query, method: "PUT")
    }

    /// Tells the server where playback is, which drives "Continue Watching" and watched status.
    func reportTimeline(ratingKey: String, state: String, timeMs: Int, durationMs: Int, session: String) async {
        let target = url("/:/timeline", [
            ("ratingKey", ratingKey),
            ("key", "/library/metadata/\(ratingKey)"),
            ("state", state),
            ("time", "\(timeMs)"),
            ("duration", "\(durationMs)"),
            ("playbackTime", "\(timeMs)"),
            ("hasMDE", "1"),
        ])
        _ = try? await HTTP.data(target, token: token, extraHeaders: ["X-Plex-Session-Identifier": session])
    }

    func stopTranscode(session: String) async {
        try? await send("/video/:/transcode/universal/stop", [("session", session)])
    }

    func imageURL(_ path: String?, width: Int, height: Int) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        // Actor photos and some artwork are full web addresses already.
        if path.hasPrefix("http") { return URL(string: path) }
        return url("/photo/:/transcode", [
            ("width", "\(width)"), ("height", "\(height)"),
            ("minSize", "1"), ("upscale", "1"), ("url", path),
        ], includeToken: true)
    }

    func directPlayURL(part: PlexPart) -> URL? {
        guard let key = part.key, !key.isEmpty else { return nil }
        return url(key, [], includeToken: true)
    }

    /// An HLS stream from Plex's transcoder. With directStream on, video that is already
    /// compatible is only repackaged, not re-encoded.
    func transcodeURL(ratingKey: String, session: String, quality: StreamQuality) -> URL {
        var query = transcodeQuery(ratingKey: ratingKey, session: session, quality: quality)
        query.append(("X-Plex-Token", token))
        return url("/video/:/transcode/universal/start.m3u8", query)
    }

    /// Asks the server whether it will stream this item before starting, as Plex's own apps do.
    /// Returns the server's reason when it refuses, and nil when it agrees or doesn't say.
    func transcodeRefusal(ratingKey: String, session: String, quality: StreamQuality) async -> String? {
        let target = url(
            "/video/:/transcode/universal/decision",
            transcodeQuery(ratingKey: ratingKey, session: session, quality: quality)
        )
        let request = HTTP.request(target, token: token, extraHeaders: [
            "X-Plex-Session-Identifier": session,
            "X-Plex-Platform": PlexIdentity.streamingPlatform,
        ])
        // A refusal can come with an HTTP error status, and its body still says why, so read it either way.
        guard let (data, response) = try? await HTTP.session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode
        else { return nil }
        let container = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["MediaContainer"]
            as? [String: Any] ?? [:]
        func code(_ key: String) -> Int? { (container[key] as? Int) ?? (container[key] as? String).flatMap { Int($0) } }
        func text(_ key: String) -> String? {
            guard let value = container[key] as? String, !value.isEmpty else { return nil }
            return value
        }
        // Plex's decision codes: 1xxx means it can play; 2xxx and up mean it can't, and why.
        if let general = code("generalDecisionCode"), general >= 2000 {
            let reason = text("transcodeDecisionText") ?? text("generalDecisionText") ?? "No reason given"
            return "Your Plex server won't stream this video: \(reason) (code \(general))."
        }
        if (400..<600).contains(status), status != 404 {
            return "Your Plex server refused to stream this video (HTTP \(status))."
        }
        return nil
    }

    private func transcodeQuery(ratingKey: String, session: String, quality: StreamQuality) -> [(String, String)] {
        var query: [(String, String)] = [
            ("path", "/library/metadata/\(ratingKey)"),
            ("mediaIndex", "0"),
            ("partIndex", "0"),
            ("protocol", "hls"),
            ("fastSeek", "1"),
            ("copyts", "1"),
            ("directPlay", "0"),
            ("directStream", "1"),
            ("directStreamAudio", "1"),
            ("subtitles", "burn"),
            ("subtitleSize", "\(SubtitleSize.current.rawValue)"),
            ("audioBoost", "100"),
            ("location", isLocal ? "lan" : "wan"),
            ("session", session),
            ("X-Plex-Session-Identifier", session),
            ("X-Plex-Client-Identifier", PlexIdentity.clientIdentifier),
            ("X-Plex-Product", PlexIdentity.product),
            ("X-Plex-Version", PlexIdentity.version),
            ("X-Plex-Platform", PlexIdentity.streamingPlatform),
            ("X-Plex-Device", "Mac"),
        ]
        if let bitrate = quality.maxBitrate {
            query += [
                ("maxVideoBitrate", "\(bitrate)"),
                ("videoBitrate", "\(bitrate)"),
                ("videoResolution", quality.resolution),
                ("videoQuality", "100"),
            ]
        }
        return query
    }

    /// Headers AVPlayer sends with every playlist and segment request.
    func streamHeaders(session: String) -> [String: String] {
        var headers = PlexIdentity.headers
        headers["X-Plex-Token"] = token
        headers["X-Plex-Session-Identifier"] = session
        headers["X-Plex-Platform"] = PlexIdentity.streamingPlatform
        headers.removeValue(forKey: "Accept")
        return headers
    }
}

// MARK: - Picking the best address for a server

enum PlexConnector {
    static func connect(_ resource: PlexResource, userToken: String, preferredURI: String?) async throws -> PlexServer {
        let token = resource.accessToken ?? userToken
        var candidates = resource.connections.filter { !$0.ipv6 && !$0.uri.isEmpty }
        if candidates.isEmpty { candidates = resource.connections.filter { !$0.uri.isEmpty } }
        guard !candidates.isEmpty else {
            throw PlexError.message("\(resource.name) didn't publish any addresses to connect to.")
        }

        func makeServer(_ connection: PlexConnection) throws -> PlexServer {
            guard let url = URL(string: connection.uri) else { throw PlexError.message("Bad server address.") }
            return PlexServer(
                name: resource.name, machineID: resource.clientIdentifier,
                baseURL: url, token: token, isLocal: connection.local && !connection.relay, isOwned: resource.owned
            )
        }

        // The address that worked last time is usually still right, so try it alone first.
        if let preferredURI, let last = candidates.first(where: { $0.uri == preferredURI }),
           await reachable(last.uri, token: token, timeout: 4)
        {
            return try makeServer(last)
        }

        // Otherwise try every address at once and keep the best one that answers. A local
        // address wins immediately; remote and relay addresses wait for the rest.
        let best: PlexConnection? = await withTaskGroup(of: PlexConnection?.self) { group in
            for candidate in candidates {
                group.addTask { await reachable(candidate.uri, token: token, timeout: 8) ? candidate : nil }
            }
            var winner: PlexConnection?
            for await result in group {
                guard let result else { continue }
                if winner == nil || result.rank < winner!.rank { winner = result }
                if result.rank <= 1 {
                    group.cancelAll()
                    break
                }
            }
            return winner
        }

        guard let best else {
            throw PlexError.message("None of \(resource.name)'s addresses answered. Check that the server is running and reachable.")
        }
        return try makeServer(best)
    }

    private static func reachable(_ uri: String, token: String, timeout: TimeInterval) async -> Bool {
        guard let url = URL(string: uri + "/identity") else { return false }
        do {
            try await HTTP.data(url, token: token, timeout: timeout)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Keychain

/// The Plex sign-in, kept in the login keychain.
///
/// macOS lets only the app that saved a Keychain item read it back (judged by code signature).
/// Builds signed with the fixed "Pillowcast Local Signing" identity all count as the same app, so
/// they save under `service`. Older builds were signed ad hoc, and an item one of them saved may be
/// unreadable to a newer build, or impossible to overwrite. So older places are only read, and only
/// to move a sign-in across.
enum Keychain {
    private static let service = "Pillowcast.Plex.v2"
    /// Ad-hoc signed builds, and the app's old name.
    private static let legacyServices = ["Pillowcast.Plex", "Nightcap.Plex"]

    static func read(_ account: String) -> String? {
        if let value = read(account, service: service) { return value }
        for legacy in legacyServices {
            guard let value = read(account, service: legacy) else { continue }
            authLog.info("Moved the saved \(account, privacy: .public) from \(legacy, privacy: .public)")
            save(value, account: account)
            remove(account, service: legacy)
            return value
        }
        return nil
    }

    static func save(_ value: String, account: String) {
        remove(account, service: service)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        var status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            // The old item couldn't be removed: overwrite its contents instead.
            let match: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: Data(value.utf8)] as CFDictionary)
        }
        if status == errSecSuccess {
            authLog.info("Saved \(account, privacy: .public) to the keychain")
        } else {
            authLog.error("Couldn't save \(account, privacy: .public) to the keychain: OSStatus \(status)")
        }
    }

    /// Forgets the value everywhere it might be saved (signing out).
    static func delete(_ account: String) {
        remove(account, service: service)
        for legacy in legacyServices { remove(account, service: legacy) }
    }

    private static func read(_ account: String, service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status != errSecItemNotFound {
                authLog.error("Couldn't read \(account, privacy: .public) from \(service, privacy: .public): OSStatus \(status)")
            }
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func remove(_ account: String, service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Formatting

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, secs)
        : String(format: "%d:%02d", minutes, secs)
}

func formatDuration(ms: Int) -> String {
    let minutes = max(1, Int((Double(ms) / 60_000).rounded()))
    let hours = minutes / 60, rest = minutes % 60
    if hours == 0 { return "\(rest) min" }
    return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
}
