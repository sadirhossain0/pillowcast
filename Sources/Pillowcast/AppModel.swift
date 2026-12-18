import AppKit
import Observation
import SwiftUI

/// Sign-in, server choice and library list: everything the browsing window needs.
@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case starting
        case signedOut
        case awaitingApproval(URL)
        case loading(String)
        case choosingServer
        case ready
        case failed(String)
    }

    var phase: Phase = .starting
    private(set) var user: PlexUser?
    private(set) var servers: [PlexResource] = []
    private(set) var server: PlexServer?
    private(set) var libraries: [PlexLibrary] = []
    /// Plex Home profiles on this account (empty or one when the account has no Plex Home).
    private(set) var profiles: [PlexHomeUser] = []
    private(set) var activeProfileUUID: String?
    /// Views reload when this changes (after a refresh, a watched toggle, or closing the player).
    var refreshID = UUID()

    /// The token everything uses: the active profile's, or the signed-in account's.
    @ObservationIgnored private var token: String?
    /// The token from signing in. Only used to list and switch Plex Home profiles.
    @ObservationIgnored private var accountToken: String?
    @ObservationIgnored private var pinTask: Task<Void, Never>?
    @ObservationIgnored private var didBootstrap = false

    private static let tokenAccount = "plex-user-token"
    private static let lastServerIDKey = "lastServerID"
    private static let lastServerURIKey = "lastServerURI"
    private static let profileTokenAccount = "plex-profile-token"
    private static let activeProfileKey = "activeProfileUUID"

    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        accountToken = Keychain.read(Self.tokenAccount)
        token = Keychain.read(Self.profileTokenAccount) ?? accountToken
        activeProfileUUID = UserDefaults.standard.string(forKey: Self.activeProfileKey)
        if token == nil {
            phase = .signedOut
        } else {
            await loadServers(autoConnect: true)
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
                    let status = try await PlexTV.checkPin(pin.id)
                    if let newToken = status.authToken, !newToken.isEmpty {
                        token = newToken
                        accountToken = newToken
                        Keychain.save(newToken, account: Self.tokenAccount)
                        clearProfile()
                        NSApp.activate()
                        await loadServers(autoConnect: true)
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
        pinTask?.cancel()
        Keychain.delete(Self.tokenAccount)
        clearProfile()
        UserDefaults.standard.removeObject(forKey: Self.lastServerIDKey)
        UserDefaults.standard.removeObject(forKey: Self.lastServerURIKey)
        token = nil
        accountToken = nil
        profiles = []
        user = nil
        servers = []
        server = nil
        libraries = []
        phase = .signedOut
    }

    // MARK: Servers

    func loadServers(autoConnect: Bool) async {
        guard let token else {
            phase = .signedOut
            return
        }
        phase = .loading("Finding your Plex servers…")
        do {
            async let account = PlexTV.user(token: token)
            let found = try await PlexTV.resources(token: token).filter(\.isServer)
            user = try? await account
            Task { await loadProfiles() }
            servers = found.sorted { ($0.owned ? 0 : 1, $0.name) < ($1.owned ? 0 : 1, $1.name) }

            guard !servers.isEmpty else {
                phase = .failed("No Plex Media Servers are linked to this account.")
                return
            }
            let lastID = UserDefaults.standard.string(forKey: Self.lastServerIDKey)
            let pick = servers.first { $0.clientIdentifier == lastID } ?? (servers.count == 1 ? servers.first : nil)
            if autoConnect, let pick {
                await connect(to: pick)
            } else {
                phase = .choosingServer
            }
        } catch PlexError.http(let code) where code == 401 || code == 422 {
            if activeProfileUUID != nil, accountToken != nil {
                // The profile's token stopped working (for example, its PIN changed): go back to the account.
                clearProfile()
                self.token = accountToken
                await loadServers(autoConnect: autoConnect)
            } else {
                signOut()
            }
        } catch {
            phase = .failed("Couldn't reach plex.tv. \(error.localizedDescription)")
        }
    }

    func chooseServer() {
        phase = servers.isEmpty ? .signedOut : .choosingServer
    }

    func connect(to resource: PlexResource) async {
        guard let token else { return }
        phase = .loading("Connecting to \(resource.name)…")
        do {
            let preferred = UserDefaults.standard.string(forKey: Self.lastServerURIKey)
            let connected = try await PlexConnector.connect(resource, userToken: token, preferredURI: preferred)
            let sections = try await connected.libraries()
            server = connected
            libraries = sections.filter { $0.type == "movie" || $0.type == "show" }
            UserDefaults.standard.set(resource.clientIdentifier, forKey: Self.lastServerIDKey)
            UserDefaults.standard.set(connected.baseURL.absoluteString, forKey: Self.lastServerURIKey)
            refreshID = UUID()
            phase = .ready
        } catch {
            phase = .failed("Couldn't connect to \(resource.name). \(error.localizedDescription)")
        }
    }

    // MARK: Plex Home profiles

    func loadProfiles() async {
        guard let accountToken else { return }
        profiles = (try? await PlexTV.homeUsers(token: accountToken)) ?? []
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
        server = nil
        libraries = []
        UserDefaults.standard.removeObject(forKey: Self.lastServerURIKey)
        await loadServers(autoConnect: true)
    }

    private func clearProfile() {
        Keychain.delete(Self.profileTokenAccount)
        UserDefaults.standard.removeObject(forKey: Self.activeProfileKey)
        activeProfileUUID = nil
    }

    func retry() async {
        await loadServers(autoConnect: true)
    }

    // MARK: Library actions

    func refresh() {
        refreshID = UUID()
    }

    func setWatched(_ item: PlexItem, _ watched: Bool) async {
        guard let server else { return }
        try? await server.setWatched(item.ratingKey, watched)
        refresh()
    }

    /// For a show or season, the episode "Play" should start: the one in progress, else the first unwatched.
    func episodeToPlay(in item: PlexItem) async -> PlexItem? {
        guard let server else { return nil }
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
