import AppKit
import Observation
import SwiftUI

/// One of the account's servers, and how connecting to it went.
struct ServerState: Identifiable, Sendable {
    let resource: PlexResource
    var connection: PlexServer?
    var libraries: [PlexLibrary] = []
    var isConnecting = true
    var error: String?

    var id: String { resource.clientIdentifier }
    var name: String { resource.name }
    var isOnline: Bool { connection != nil }
}

/// Sign-in, servers and libraries: everything the browsing window needs.
/// Like Plex's own apps, it connects to every server on the account at once.
@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case starting
        case signedOut
        case awaitingApproval(URL)
        case loading(String)
        case ready
        case failed(String)
    }

    var phase: Phase = .starting
    private(set) var user: PlexUser?
    /// Every server on the account, yours first, each with its libraries once connected.
    private(set) var servers: [ServerState] = []
    /// Plex Home profiles on this account (empty or one when the account has no Plex Home).
    private(set) var profiles: [PlexHomeUser] = []
    private(set) var activeProfileUUID: String?
    /// Views reload when this changes (after a refresh, a watched toggle, or closing the player).
    var refreshID = UUID()
    /// A message for an alert, such as a Shortcuts link that couldn't be carried out.
    var notice: String?
    /// The item being edited or about to be deleted, and the library whose trash is about to be emptied.
    var editing: PlexItem?
    var deleting: PlexItem?
    var emptyingTrash: PlexLibrary?
    /// Items deleted since the app opened: a page showing one closes.
    var deletedIDs: Set<String> = []
    /// Changes when a library's contents were changed from here.
    var libraryVersion = 0

    /// The token everything uses: the active profile's, or the signed-in account's.
    @ObservationIgnored private var token: String?
    /// The token from signing in. Only used to list and switch Plex Home profiles.
    @ObservationIgnored private var accountToken: String?
    @ObservationIgnored private var pinTask: Task<Void, Never>?
    @ObservationIgnored private var didBootstrap = false

    private static let tokenAccount = "plex-user-token"
    private static let profileTokenAccount = "plex-profile-token"
    private static let activeProfileKey = "activeProfileUUID"
    /// The address that worked last time for each server, by machine identifier.
    private static let serverURIsKey = "serverURIs"
    private static let legacyServerIDKey = "lastServerID"
    private static let legacyServerURIKey = "lastServerURI"

    // MARK: Servers in use

    var connectedServers: [PlexServer] { servers.compactMap(\.connection) }
    /// Servers that didn't answer (not those still connecting).
    var offlineServers: [ServerState] { servers.filter { !$0.isOnline && !$0.isConnecting } }
    /// The first server that answered (yours, when it's online).
    var server: PlexServer? { connectedServers.first }
    var libraries: [PlexLibrary] { servers.flatMap(\.libraries) }
    var hasSeveralServers: Bool { servers.count > 1 }
    /// Changes whenever a server comes online or goes away, so views that combine servers reload.
    var serversKey: String { connectedServers.map(\.machineID).joined(separator: ",") }

    /// The server an item or library belongs to (empty id: the first server).
    func server(id: String?) -> PlexServer? {
        guard let id, !id.isEmpty else { return server }
        return connectedServers.first { $0.machineID == id }
    }

    func server(for item: PlexItem) -> PlexServer? { server(id: item.serverID) }

    func serverName(_ id: String) -> String? { servers.first { $0.id == id }?.name }

    // MARK: Start-up

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            onMain {
                guard let self else { return }
                Task { await self.wokeFromSleep() }
            }
        }
        accountToken = Keychain.read(Self.tokenAccount)
        token = Keychain.read(Self.profileTokenAccount) ?? accountToken
        activeProfileUUID = UserDefaults.standard.string(forKey: Self.activeProfileKey)
        if token == nil {
            authLog.info("No saved Plex sign-in: showing the sign-in screen")
            phase = .signedOut
        } else {
            await loadServers()
        }
    }

    // MARK: Sign-in (Plex's PIN flow: the person approves the app on plex.tv in their browser)

    func signIn() {
        pinTask?.cancel()
        pinTask = Task {
            do {
                let pin = try await PlexTV.createPin()
                let url = PlexTV.authURL(code: pin.code)
                phase = .awaitingApproval(url)
                NSWorkspace.shared.open(url)

                // Poll for up to ten minutes while they sign in.
                for _ in 0..<300 {
                    try await Task.sleep(for: .seconds(2))
                    // One check that doesn't get through isn't the end of it: the next one may.
                    let status = try? await PlexTV.checkPin(pin.id)
                    try Task.checkCancellation()
                    if let newToken = status?.authToken, !newToken.isEmpty {
                        token = newToken
                        accountToken = newToken
                        Keychain.save(newToken, account: Self.tokenAccount)
                        clearProfile()
                        NSApp.activate()
                        await loadServers()
                        return
                    }
                }
                phase = .failed("Sign-in timed out. Please try again.")
            } catch is CancellationError {
                // Cancelled by the person; phase already updated.
            } catch {
                phase = .failed("Couldn't start signing in: \(error.localizedDescription)")
            }
        }
    }

    func cancelSignIn() {
        pinTask?.cancel()
        pinTask = nil
        phase = .signedOut
    }

    func signOut() {
        authLog.info("Signed out")
        pinTask?.cancel()
        session += 1
        Keychain.delete(Self.tokenAccount)
        clearProfile()
        for key in [Self.serverURIsKey, Self.legacyServerIDKey, Self.legacyServerURIKey] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        token = nil
        accountToken = nil
        profiles = []
        user = nil
        servers = []
        phase = .signedOut
    }

    // MARK: Servers

    /// Counts sign-ins and profile switches: what was still being looked up for an earlier one is left alone.
    @ObservationIgnored private var session = 0

    /// Finds the account's servers and connects to all of them at once. The app opens as soon as
    /// the first one answers; slower servers join in when they're ready.
    func loadServers() async {
        guard let token else {
            phase = .signedOut
            return
        }
        session += 1
        let now = session
        phase = .loading("Finding your Plex servers…")
        let resources: [PlexResource]
        do {
            async let account = PlexTV.user(token: token)
            resources = try await PlexTV.resources(token: token).filter(\.isServer)
            let someone = try? await account
            guard now == session else { return }
            user = someone
        } catch PlexError.http(let code) where code == 401 || code == 422 {
            guard now == session else { return }
            if activeProfileUUID != nil, accountToken != nil {
                authLog.notice("plex.tv turned down the profile's sign-in (HTTP \(code)): going back to the account")
                clearProfile()
                self.token = accountToken
                await loadServers()
            } else {
                authLog.error("plex.tv turned down the saved sign-in (HTTP \(code)): signing out")
                signOut()
            }
            return
        } catch {
            guard now == session else { return }
            phase = .failed("Couldn't reach plex.tv. \(error.localizedDescription)")
            return
        }
        Task { await loadProfiles() }

        let sorted = resources.sorted { ($0.owned ? 0 : 1, $0.name) < ($1.owned ? 0 : 1, $1.name) }
        guard !sorted.isEmpty else {
            phase = .failed("No Plex Media Servers are linked to this account.")
            return
        }
        servers = sorted.map { ServerState(resource: $0) }
        phase = .loading(sorted.count == 1 ? "Connecting to \(sorted[0].name)…" : "Connecting to your \(sorted.count) servers…")

        var saved = UserDefaults.standard.dictionary(forKey: Self.serverURIsKey) as? [String: String] ?? [:]
        if saved.isEmpty, let id = UserDefaults.standard.string(forKey: Self.legacyServerIDKey),
           let uri = UserDefaults.standard.string(forKey: Self.legacyServerURIKey)
        {
            saved[id] = uri
        }

        await withTaskGroup(of: ServerState.self) { group in
            for state in servers {
                let preferred = saved[state.id]
                let resource = state.resource
                group.addTask { await Self.connect(resource, token: token, preferredURI: preferred) }
            }
            for await result in group {
                guard now == session else { return }
                guard let index = servers.firstIndex(where: { $0.id == result.id }) else { continue }
                withAnimation(.snappy) { servers[index] = result }
                if let connection = result.connection {
                    saved[result.id] = connection.baseURL.absoluteString
                    if phase != .ready {
                        refreshID = UUID()
                        phase = .ready
                    }
                }
            }
        }
        guard now == session else { return }
        UserDefaults.standard.set(saved, forKey: Self.serverURIsKey)

        if connectedServers.isEmpty {
            let names = servers.map(\.name).joined(separator: " and ")
            phase = .failed("Couldn't reach \(names). \(servers.first?.error ?? "")")
        }
    }

    /// The server, if it answers now. Looks for it again when it doesn't: its address can have changed.
    func freshServer(_ id: String) async -> PlexServer? {
        if let known = server(id: id),
           (try? await HTTP.data(known.url("/identity"), token: known.token, timeout: 5)) != nil { return known }
        await reconnect(id)
        return server(id: id)
    }

    /// The network takes a moment to come back after sleep.
    private func wokeFromSleep() async {
        for wait in [3, 5, 10, 20] {
            try? await Task.sleep(for: .seconds(wait))
            var missing = false
            for state in servers {
                let before = state.connection?.baseURL
                let found = await freshServer(state.id)
                if found == nil { missing = true } else if found?.baseURL != before { refresh() }
            }
            if !missing { return }
        }
    }

    /// Tries a server that didn't answer again.
    func reconnect(_ id: String) async {
        guard let token, let index = servers.firstIndex(where: { $0.id == id }) else { return }
        servers[index].isConnecting = true
        servers[index].error = nil
        let result = await Self.connect(servers[index].resource, token: token, preferredURI: nil)
        guard token == self.token, let index = servers.firstIndex(where: { $0.id == id }) else { return }
        withAnimation(.snappy) { servers[index] = result }
    }

    nonisolated private static func connect(_ resource: PlexResource, token: String, preferredURI: String?) async -> ServerState {
        var state = ServerState(resource: resource)
        do {
            let connection = try await PlexConnector.connect(resource, userToken: token, preferredURI: preferredURI)
            let sections = try await connection.libraries()
            state.connection = connection
            state.libraries = sections.filter { $0.type == "movie" || $0.type == "show" }
        } catch {
            state.error = error.localizedDescription
        }
        state.isConnecting = false
        return state
    }

    func retry() async {
        await loadServers()
    }

    // MARK: Plex Home profiles

    func loadProfiles() async {
        guard let accountToken else { return }
        let found = (try? await PlexTV.homeUsers(token: accountToken)) ?? []
        // Signed out, or in as someone else, meanwhile.
        if accountToken == self.accountToken { profiles = found }
    }

    /// The profile in use: the one switched to, else the account's own (admin) profile.
    var activeProfile: PlexHomeUser? {
        profiles.first { $0.uuid == activeProfileUUID } ?? profiles.first(where: \.isAdmin)
    }

    /// Switches to another profile. `pin` is the PIN the person typed, for protected profiles.
    /// Throws with a readable message when the PIN is missing or wrong.
    func switchProfile(to profile: PlexHomeUser, pin: String?) async throws {
        guard let accountToken else { return }
        let profileToken = try await PlexTV.switchHomeUser(profile, pin: pin, token: accountToken)
        if profile.isAdmin {
            clearProfile()
            activeProfileUUID = profile.uuid
        } else {
            Keychain.save(profileToken, account: Self.profileTokenAccount)
            UserDefaults.standard.set(profile.uuid, forKey: Self.activeProfileKey)
            activeProfileUUID = profile.uuid
        }
        token = profile.isAdmin ? accountToken : profileToken
        servers = []
        await loadServers()
    }

    private func clearProfile() {
        Keychain.delete(Self.profileTokenAccount)
        UserDefaults.standard.removeObject(forKey: Self.activeProfileKey)
        activeProfileUUID = nil
    }

    // MARK: Library actions

    func refresh() {
        refreshID = UUID()
    }

    func setWatched(_ item: PlexItem, _ watched: Bool) async {
        guard let server = server(for: item) else { return }
        try? await server.setWatched(item.ratingKey, watched)
        refresh()
    }

    /// For a show or season, the episode "Play" should start: the one in progress, else the first unwatched.
    func episodeToPlay(in item: PlexItem) async -> PlexItem? {
        guard let server = server(for: item) else { return nil }
        let episodes: [PlexItem]
        if item.type == "season" {
            episodes = (try? await server.children(item.ratingKey)) ?? []
        } else {
            episodes = (try? await server.allLeaves(item.ratingKey)) ?? []
        }
        return episodes.first { $0.progress != nil } ?? episodes.first { !$0.isWatched } ?? episodes.first
    }

    /// Called when a player window closes. Waits a moment so the server has saved the final position.
    func playbackDidEnd() {
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            refresh()
        }
    }
}
