import SwiftUI

// Looking after a server you own, as Plex's own app does: its settings, who's watching, and renaming,
// refreshing or deleting what's in its libraries.

// MARK: - Models

/// One of a Plex Media Server's own settings.
struct PlexSetting: Decodable, Identifiable, Hashable, Sendable {
    struct Option: Hashable, Sendable {
        let value: String
        let title: String
    }

    let id: String
    let label: String
    let summary: String
    /// "bool", "int", "double" or "text".
    let type: String
    let group: String
    let isHidden: Bool
    let isAdvanced: Bool
    var value: String
    let options: [Option]

    enum CodingKeys: String, CodingKey { case id, label, summary, type, group, hidden, advanced, value, enumValues }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.string(.id) ?? ""
        label = c.string(.label) ?? ""
        summary = c.string(.summary) ?? ""
        type = c.string(.type) ?? "text"
        group = c.string(.group) ?? ""
        isHidden = c.bool(.hidden) ?? false
        isAdvanced = c.bool(.advanced) ?? false
        value = c.string(.value) ?? c.bool(.value).map { $0 ? "true" : "false" } ?? ""
        options = Self.parseOptions(c.string(.enumValues) ?? "")
    }

    /// Plex writes choices as "0:Never|1:Always", or just "a|b".
    static func parseOptions(_ text: String) -> [Option] {
        guard !text.isEmpty else { return [] }
        return text.split(separator: "|").map { part in
            guard let colon = part.firstIndex(of: ":") else { return Option(value: String(part), title: String(part)) }
            let title = String(part[part.index(after: colon)...])
            let value = String(part[..<colon])
            return Option(value: value, title: title.isEmpty ? value : title)
        }
    }

    var title: String { label.isEmpty ? id : label }
    var isOn: Bool { value == "1" || value.lowercased() == "true" }

    /// Whether the text typed for a number setting is a number.
    func accepts(_ text: String) -> Bool {
        switch type {
        case "int": Int(text) != nil
        case "double": Double(text) != nil
        default: true
        }
    }
}

/// Something playing on the server right now, on any device.
struct PlexSession: Decodable, Identifiable, Hashable, Sendable {
    let key: String
    /// What stopping it needs; nil when the server doesn't say.
    let sessionID: String?
    let title: String
    let user: String
    let player: String
    let state: String

    var id: String { key }

    private struct Person: Decodable {
        let title: String?
    }

    private struct Device: Decodable {
        let title: String?
        let product: String?
        let state: String?
    }

    private struct Session: Decodable {
        let id: String?
    }

    enum CodingKeys: String, CodingKey {
        case sessionKey, title, grandparentTitle
        case user = "User", player = "Player", session = "Session"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let device = try? c.decodeIfPresent(Device.self, forKey: .player)
        let session = try? c.decodeIfPresent(Session.self, forKey: .session)
        let person = try? c.decodeIfPresent(Person.self, forKey: .user)
        key = c.string(.sessionKey) ?? UUID().uuidString
        sessionID = session?.id
        title = [c.string(.grandparentTitle), c.string(.title)].compactMap { $0 }.joined(separator: " · ")
        user = person?.title ?? "Someone"
        player = device?.title ?? device?.product ?? "a player"
        state = device?.state ?? "playing"
    }
}

private struct SettingsReply: Decodable {
    struct Container: Decodable {
        let settings: [PlexSetting]
        enum CodingKeys: String, CodingKey { case settings = "Setting" }
        init(from decoder: Decoder) throws {
            settings = try decoder.container(keyedBy: CodingKeys.self).list(.settings)
        }
    }

    let container: Container
    enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
}

private struct SessionsReply: Decodable {
    struct Container: Decodable {
        let sessions: [PlexSession]
        enum CodingKeys: String, CodingKey { case sessions = "Metadata" }
        init(from decoder: Decoder) throws {
            sessions = try decoder.container(keyedBy: CodingKeys.self).list(.sessions)
        }
    }

    let container: Container
    enum CodingKeys: String, CodingKey { case container = "MediaContainer" }
}

extension PlexItem {
    /// Plex's number for this kind of item, which editing needs.
    var editType: Int? {
        switch type {
        case "movie": 1
        case "show": 2
        case "season": 3
        case "episode": 4
        case "collection": 18
        default: nil
        }
    }

    var canBeManaged: Bool { isPlaylist || editType != nil }

    /// What deleting this really does, for the confirmation.
    var deleteWarning: String {
        switch type {
        case "playlist": return "This deletes the playlist. The videos in it stay in your library."
        case "collection": return "This deletes the collection. The videos in it stay in your library."
        case "show", "season":
            let count = leafCount ?? 0
            let what = count == 0 ? "every episode file" : (count == 1 ? "its 1 episode file" : "all \(count) episode files")
            return "This deletes \(what) from the server's disk. You can't undo it."
        default:
            let files = media.flatMap(\.parts).compactMap(\.file)
            let what = files.count > 1 ? "all \(files.count) of its files" : "the video file"
            return (["This deletes \(what) from the server's disk. You can't undo it."] + files.prefix(3)).joined(separator: "\n\n")
        }
    }
}

// MARK: - Requests

extension PlexServer {
    func settings() async throws -> [PlexSetting] {
        try await HTTP.json(SettingsReply.self, url("/:/prefs"), token: token).container.settings
            .filter { !$0.id.isEmpty && !$0.isHidden }
    }

    func changeSetting(_ id: String, to value: String) async throws {
        try await send("/:/prefs", [(id, value)], method: "PUT")
    }

    func sessions() async throws -> [PlexSession] {
        try await HTTP.json(SessionsReply.self, url("/status/sessions"), token: token).container.sessions
    }

    /// Plex shows `reason` on the other device.
    func stopSession(_ id: String, reason: String) async throws {
        try await send("/status/sessions/terminate", [("sessionId", id), ("reason", reason)])
    }

    /// Changes the title and summary shown in the library, and locks them so a refresh keeps them.
    /// The file on disk keeps its name.
    func edit(_ item: PlexItem, title: String, summary: String) async throws {
        if item.isPlaylist {
            try await send("/playlists/\(item.ratingKey)", [("title", title), ("summary", summary)], method: "PUT")
            return
        }
        // Items in lists don't always say which library they're in.
        var section = item.librarySectionID
        if section == nil { section = try await metadata(item.ratingKey).librarySectionID }
        guard let section, let type = item.editType else {
            throw PlexError.message("This can't be edited.")
        }
        try await send("/library/sections/\(section)/all", [
            ("type", "\(type)"), ("id", item.ratingKey),
            ("title.value", title), ("title.locked", "1"),
            ("summary.value", summary), ("summary.locked", "1"),
        ], method: "PUT")
    }

    /// Deletes a video, season or show with its files, or a playlist or collection without them.
    func delete(_ item: PlexItem) async throws {
        let path = item.isPlaylist ? "/playlists/" : (item.type == "collection" ? "/library/collections/" : "/library/metadata/")
        do {
            try await send(path + item.ratingKey, method: "DELETE")
        } catch PlexError.http(let code) where (400..<500).contains(code) && code != 401 && code != 404 {
            throw PlexError.message(
                "\(name) didn't allow it (HTTP \(code)). Deleting has to be allowed on the server: Settings → Server → Library → “Allow media deletion”."
            )
        }
    }

    func refreshMetadata(_ ratingKey: String) async throws {
        try await send("/library/metadata/\(ratingKey)/refresh", method: "PUT")
    }

    func analyze(_ ratingKey: String) async throws {
        try await send("/library/metadata/\(ratingKey)/analyze", method: "PUT")
    }

    /// Looks for new, moved and removed files. With `everything`, also downloads all the details again.
    func scan(section: String, everything: Bool = false) async throws {
        try await send("/library/sections/\(section)/refresh", everything ? [("force", "1")] : [])
    }

    /// Forgets items whose files have gone.
    func emptyTrash(section: String) async throws {
        try await send("/library/sections/\(section)/emptyTrash", method: "PUT")
    }
}

// MARK: - Actions

extension AppModel {
    /// Servers this account owns, and so can manage.
    var ownedServers: [PlexServer] { connectedServers.filter(\.isOwned) }

    func canManage(_ item: PlexItem) -> Bool {
        item.canBeManaged && server(for: item)?.isOwned == true
    }

    /// Runs a change on a server, then says how it went.
    func manage(_ success: String? = nil, _ work: @MainActor () async throws -> Void) async {
        do {
            try await work()
            if let success { notice = success }
        } catch {
            notice = error.localizedDescription
        }
    }

    func delete(_ item: PlexItem) async {
        guard let server = server(for: item) else { return }
        await manage {
            try await server.delete(item)
            deletedIDs.insert(item.id)
            libraryChanged()
        }
    }

    /// Lists that keep their place on an ordinary refresh load again too.
    func libraryChanged() {
        libraryVersion += 1
        refresh()
    }
}

// MARK: - Menus

/// Edit, refresh and delete, for items on a server you own.
struct ManageItemButtons: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app

    var body: some View {
        if let server = app.server(for: item) {
            Button("Edit Title and Summary…") { app.editing = item }
            if !item.isPlaylist, item.type != "collection" {
                Button("Refresh Metadata") {
                    Task {
                        await app.manage("Plex is getting fresh details and artwork for “\(item.title)”. Refresh in a moment to see them.") {
                            try await server.refreshMetadata(item.ratingKey)
                        }
                    }
                }
                Button("Analyze") {
                    Task {
                        await app.manage("Plex is analyzing “\(item.title)”.") { try await server.analyze(item.ratingKey) }
                    }
                }
            }
            Divider()
            Button("Delete…", role: .destructive) { app.deleting = item }
        }
    }
}

/// Scan, refresh and empty the trash, for a library on a server you own.
struct ManageLibraryButtons: View {
    let library: PlexLibrary
    @Environment(AppModel.self) private var app

    var body: some View {
        if let server = app.server(id: library.serverID), server.isOwned {
            Button("Scan Library Files") {
                Task {
                    await app.manage("Plex is looking for new files in \(library.title). Refresh in a moment to see them.") {
                        try await server.scan(section: library.key)
                    }
                }
            }
            Button("Refresh All Metadata") {
                Task {
                    await app.manage("Plex is getting fresh details for everything in \(library.title). A big library can take a while.") {
                        try await server.scan(section: library.key, everything: true)
                    }
                }
            }
            Button("Empty Trash…") { app.emptyingTrash = library }
        }
    }
}

/// The sheets and confirmations the menus above open. Menus can't show their own.
struct ManageDialogs: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { app.editing }, set: { app.editing = $0 })) { EditItemSheet(item: $0) }
            .alert(
                "Delete “\(app.deleting?.cardTitle ?? "")”?",
                isPresented: Binding(get: { app.deleting != nil }, set: { if !$0 { app.deleting = nil } }),
                presenting: app.deleting
            ) { item in
                Button("Delete", role: .destructive) { Task { await app.delete(item) } }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text(item.deleteWarning)
            }
            .alert(
                "Empty the trash in \(app.emptyingTrash?.title ?? "")?",
                isPresented: Binding(get: { app.emptyingTrash != nil }, set: { if !$0 { app.emptyingTrash = nil } }),
                presenting: app.emptyingTrash
            ) { library in
                Button("Empty Trash", role: .destructive) {
                    Task {
                        await app.manage {
                            try await app.server(id: library.serverID)?.emptyTrash(section: library.key)
                            app.libraryChanged()
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Plex forgets items whose files are missing. If a drive is only unplugged, connect it first.")
            }
    }
}

private struct EditItemSheet: View {
    let item: PlexItem
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @ViewState private var title: String
    @ViewState private var summary: String
    @ViewState private var saving = false
    @ViewState private var error: String?

    init(item: PlexItem) {
        self.item = item
        _title = ViewState(initialValue: item.title)
        _summary = ViewState(initialValue: item.summary ?? "")
    }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit “\(item.title)”").font(.title3.weight(.semibold))
            TextField("Title", text: $title)
                .textFieldStyle(.roundedBorder)
            Text("Summary").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $summary)
                .font(.body)
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(item.isPlaylist
                ? "Everyone who can see this playlist sees the change."
                : "This changes what Plex shows, for everyone who uses the server. The file on disk keeps its name.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || trimmedTitle.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 460)
    }

    private func save() {
        guard let server = app.server(for: item) else { return }
        saving = true
        error = nil
        Task {
            do {
                try await server.edit(item, title: trimmedTitle, summary: summary)
                app.libraryChanged()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}

// MARK: - Server settings

private struct SettingGroup: Identifiable {
    let id: String
    let settings: [PlexSetting]

    var title: String {
        switch id {
        case "": "Other"
        case "butler": "Scheduled Tasks"
        case "dlna": "DLNA"
        default: id.prefix(1).uppercased() + id.dropFirst()
        }
    }
}

/// Settings → Server: what's playing on a server you own, and all of the server's own settings.
struct ServerSettings: View {
    @Environment(AppModel.self) private var app
    @ViewState private var chosenID: String?
    @ViewState private var settings: [PlexSetting] = []
    @ViewState private var sessions: [PlexSession] = []
    @ViewState private var loading = true
    @ViewState private var error: String?
    @ViewState private var search = ""
    @ViewState private var showAdvanced = false

    private var server: PlexServer? {
        app.ownedServers.first { $0.machineID == chosenID } ?? app.ownedServers.first
    }

    private var groups: [SettingGroup] {
        let words = search.trimmingCharacters(in: .whitespaces)
        let shown = settings.filter { setting in
            guard showAdvanced || !setting.isAdvanced || !words.isEmpty else { return false }
            guard !words.isEmpty else { return true }
            return setting.title.localizedCaseInsensitiveContains(words) || setting.summary.localizedCaseInsensitiveContains(words)
                || setting.id.localizedCaseInsensitiveContains(words)
        }
        var order: [String] = []
        for setting in shown where !order.contains(setting.group) { order.append(setting.group) }
        return order.map { group in SettingGroup(id: group, settings: shown.filter { $0.group == group }) }
    }

    var body: some View {
        Group {
            if let server {
                form(server)
            } else {
                ContentUnavailableView(
                    "No Server to Manage", systemImage: "server.rack",
                    description: Text("Only a server's owner can change its settings. Yours shows up here once it's connected.")
                )
            }
        }
        .frame(height: 600)
        .task(id: server?.machineID) { await load() }
    }

    private func form(_ server: PlexServer) -> some View {
        Form {
            Section {
                if app.ownedServers.count > 1 {
                    Picker("Server", selection: Binding(get: { server.machineID }, set: { chosenID = $0 })) {
                        ForEach(app.ownedServers, id: \.machineID) { Text($0.name).tag($0.machineID) }
                    }
                } else {
                    LabeledContent("Server", value: server.name)
                }
                TextField("Find a setting", text: $search)
                Toggle("Show advanced settings", isOn: $showAdvanced)
            } footer: {
                Text("These belong to the Plex server itself, so a change affects everyone who uses it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if search.isEmpty {
                Section("Playing Now") {
                    if sessions.isEmpty {
                        Text("Nothing is playing on this server.").foregroundStyle(.secondary)
                    }
                    ForEach(sessions) { session in
                        SessionRow(session: session) { await stop(session, on: server) }
                    }
                }
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { Task { await load() } }
                }
            } else if loading {
                Section { ProgressView().frame(maxWidth: .infinity) }
            } else if groups.isEmpty {
                Section { Text("No settings match.").foregroundStyle(.secondary) }
            }
            ForEach(groups) { group in
                Section(group.title) {
                    ForEach(group.settings) { setting in
                        // A new identity when the value changes, so what was typed gives way to what was saved.
                        SettingRow(setting: setting) { await change(setting, to: $0, on: server) }
                            .id(setting.id + "=" + setting.value)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func load() async {
        guard let server else { return }
        loading = true
        error = nil
        settings = []
        sessions = []
        do {
            let found = try await server.settings()
            guard !Task.isCancelled else { return }
            settings = found
        } catch {
            guard !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        loading = false
        // Kept up to date while the page is open.
        while !Task.isCancelled {
            if let found = try? await server.sessions(), !Task.isCancelled { sessions = found }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    /// Saves one setting. Returns the reason when the server turns it down.
    private func change(_ setting: PlexSetting, to value: String, on server: PlexServer) async -> String? {
        do {
            try await server.changeSetting(setting.id, to: value)
            if let index = settings.firstIndex(where: { $0.id == setting.id }), self.server?.machineID == server.machineID {
                settings[index].value = value
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func stop(_ session: PlexSession, on server: PlexServer) async -> String? {
        guard let id = session.sessionID else { return "This player can't be stopped from here." }
        do {
            try await server.stopSession(id, reason: "Stopped by the server's owner.")
            sessions.removeAll { $0.id == session.id }
            return nil
        } catch {
            return "Couldn't stop it. Stopping other players needs Plex Pass."
        }
    }
}

private struct SessionRow: View {
    let session: PlexSession
    let stop: () async -> String?
    @ViewState private var problem: String?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title).lineLimit(1)
                Text("\(session.user) on \(session.player)\(session.state == "paused" ? ", paused" : "")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            }
            Spacer()
            Button("Stop") { Task { problem = await stop() } }
        }
    }
}

private struct SettingRow: View {
    let setting: PlexSetting
    let save: (String) async -> String?
    @ViewState private var draft: String
    @ViewState private var saving = false
    @ViewState private var problem: String?

    init(setting: PlexSetting, save: @escaping (String) async -> String?) {
        self.setting = setting
        self.save = save
        _draft = ViewState(initialValue: setting.value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            control.disabled(saving)
            if !setting.summary.isEmpty {
                Text(setting.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
        }
    }

    @ViewBuilder
    private var control: some View {
        if setting.type == "bool" {
            Toggle(setting.title, isOn: Binding(get: { setting.isOn }, set: { submit($0 ? "true" : "false") }))
        } else if !setting.options.isEmpty {
            Picker(setting.title, selection: Binding(get: { setting.value }, set: { submit($0) })) {
                if !setting.options.contains(where: { $0.value == setting.value }) {
                    Text(setting.value.isEmpty ? "Not set" : setting.value).tag(setting.value)
                }
                ForEach(setting.options, id: \.value) { Text($0.title).tag($0.value) }
            }
        } else {
            LabeledContent(setting.title) {
                HStack {
                    TextField("", text: $draft)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: setting.type == "text" ? 180 : 90)
                        .onSubmit { submit(draft) }
                    if draft != setting.value {
                        Button("Save") { submit(draft) }
                    }
                }
            }
        }
    }

    private func submit(_ value: String) {
        guard value != setting.value else { return }
        guard setting.accepts(value) else {
            problem = "This has to be a number."
            return
        }
        saving = true
        problem = nil
        Task {
            problem = await save(value)
            saving = false
        }
    }
}
