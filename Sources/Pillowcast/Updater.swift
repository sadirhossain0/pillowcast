import AppKit
import CryptoKit
import Foundation
import Observation
import Security

/// Keeps Pillowcast up to date from the project's GitHub releases.
///
/// It checks shortly after launch and then every few hours, downloads a newer version in the
/// background, and installs it when Pillowcast quits (or straight away with "Restart to Update").
/// Before installing, it checks the download against the checksum GitHub lists for it, and checks
/// that the new app is signed with the same certificate as this one.
@MainActor @Observable
final class Updater {
    static let shared = Updater()

    enum Phase: Equatable {
        case idle
        case checking
        case downloading(version: String)
        case ready(version: String)
        case upToDate
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// What's new in the update that is downloading or ready: the release's notes from GitHub (Markdown).
    private(set) var releaseNotes: String?
    @ObservationIgnored private var stagedApp: URL?
    @ObservationIgnored private var stagingDir: URL?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var installing = false

    static let repository = "sadirhossain0/pillowcast"
    /// Each kind of Mac gets its own build.
    #if arch(arm64)
    static let assetName = "Pillowcast-mac-apple-silicon.dmg"
    #else
    static let assetName = "Pillowcast-mac-intel.dmg"
    #endif
    private static let checkInterval: TimeInterval = 6 * 60 * 60

    /// Tests point this at a local server (PILLOWCAST_UPDATE_API) and make it install at once
    /// (PILLOWCAST_UPDATE_NOW=1).
    private static let environment = ProcessInfo.processInfo.environment
    private static var latestReleaseURL: URL {
        if let custom = environment["PILLOWCAST_UPDATE_API"], let url = URL(string: custom) { return url }
        return URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }
    private static var installImmediately: Bool { environment["PILLOWCAST_UPDATE_NOW"] == "1" }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Prefs.autoUpdate) }

    var readyVersion: String? {
        if case .ready(let version) = phase { return version }
        return nil
    }

    // MARK: Schedule

    func start() {
        guard timer == nil else { return }
        let firstDelay: TimeInterval = Self.installImmediately ? 1 : 20
        DispatchQueue.main.asyncAfter(deadline: .now() + firstDelay) { [weak self] in
            Task { await self?.backgroundCheck() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.backgroundCheck() }
        }
    }

    private func backgroundCheck() async {
        guard isEnabled || Self.installImmediately else { return }
        switch phase {
        case .checking, .downloading, .ready: return
        default: break
        }
        await check(userInitiated: false)
        if Self.installImmediately, readyVersion != nil { installAndRelaunch() }
    }

    // MARK: Check and download

    /// "Check for Updates…": the same check, but it reports what it found.
    func checkFromMenu() {
        Task {
            if readyVersion == nil { await check(userInitiated: true) }
            switch phase {
            case .ready(let version):
                askToRestart(version: version)
            case .upToDate:
                alert("Pillowcast is up to date", "You have the newest version, \(Self.currentVersion).")
            case .failed(let message):
                alert("Couldn't check for updates", message)
            default:
                break
            }
        }
    }

    private func check(userInitiated: Bool) async {
        if let problem = Self.installLocationProblem {
            phase = .failed(problem)
            return
        }
        phase = .checking
        do {
            let release = try await Self.fetchLatestRelease()
            guard Self.compare(release.version, Self.currentVersion) > 0 else {
                phase = .upToDate
                return
            }
            releaseNotes = release.notes
            phase = .downloading(version: release.version)
            let (dir, app) = try await Self.download(release)
            stagingDir.map { try? FileManager.default.removeItem(at: $0) }
            stagingDir = dir
            stagedApp = app
            phase = .ready(version: release.version)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    struct Release: Sendable {
        let version: String
        let download: URL
        let sha256: String?
        let notes: String?
    }

    enum UpdateError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let text): text }
        }
    }

    private static func fetchLatestRelease() async throws -> Release {
        var request = URLRequest(url: latestReleaseURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Pillowcast/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw UpdateError.message("GitHub didn't answer the update check. Try again later.")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]],
              let asset = assets.first(where: { $0["name"] as? String == assetName }),
              let link = asset["browser_download_url"] as? String,
              let download = URL(string: link)
        else { throw UpdateError.message("The newest release has no Mac app.") }
        let digest = (asset["digest"] as? String).flatMap { value -> String? in
            value.hasPrefix("sha256:") ? String(value.dropFirst("sha256:".count)).lowercased() : nil
        }
        let body = (json["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Release(version: normalized(tag), download: download, sha256: digest, notes: body?.isEmpty == false ? body : nil)
    }

    /// Downloads the release's disk image, copies the app out of it, and checks it before it can be installed.
    /// Returns the folder it was unpacked into and the new Pillowcast.app inside it.
    private static func download(_ release: Release) async throws -> (URL, URL) {
        var request = URLRequest(url: release.download)
        request.setValue("Pillowcast/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 120
        let (file, response) = try await URLSession.shared.download(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw UpdateError.message("The update couldn't be downloaded.")
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "app.pillowcast.player"
        let ownRequirement = ownDesignatedRequirement()
        let imageName = assetName
        return try await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let caches = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let dir = caches.appendingPathComponent("\(bundleID)/Update-\(release.version)-\(UUID().uuidString)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            do {
                let image = dir.appendingPathComponent(imageName)
                try fm.moveItem(at: file, to: image)

                if let expected = release.sha256 {
                    let actual = SHA256.hash(data: try Data(contentsOf: image)).map { String(format: "%02x", $0) }.joined()
                    guard actual == expected else {
                        throw UpdateError.message("The update didn't match GitHub's checksum, so it wasn't installed.")
                    }
                }

                // Mount the disk image out of sight, copy the app out, and let the image go.
                let mount = dir.appendingPathComponent("Mounted")
                let attached = run("/usr/bin/hdiutil", [
                    "attach", image.path, "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path,
                ])
                let app = dir.appendingPathComponent("Pillowcast.app")
                let copied = attached && run("/usr/bin/ditto", [mount.appendingPathComponent("Pillowcast.app").path, app.path])
                if attached { _ = run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }
                try? fm.removeItem(at: image)
                guard copied, let bundle = Bundle(url: app) else {
                    throw UpdateError.message("The update couldn't be unpacked.")
                }
                guard bundle.bundleIdentifier == bundleID,
                      let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String,
                      compare(version, release.version) == 0
                else { throw UpdateError.message("The download wasn't the expected Pillowcast version.") }
                try verifySignature(of: app, requirement: ownRequirement)
                return (dir, app)
            } catch {
                try? fm.removeItem(at: dir)
                throw error
            }
        }.value
    }

    /// Runs a command line tool and waits for it. True when it succeeded.
    nonisolated private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    // MARK: Code signature

    /// This app's designated requirement when it's signed with a certificate. Ad-hoc signed
    /// builds have none worth keeping: their requirement names only that exact build.
    private static func ownDesignatedRequirement() -> SecRequirement? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode
        else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [Any],
              !certificates.isEmpty
        else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, SecCSFlags(), &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    /// The new app must have an intact signature, and when this app is signed with a certificate,
    /// the new one must meet the same requirement: signed by the same certificate, with the same ID.
    nonisolated private static func verifySignature(of app: URL, requirement: SecRequirement?) throws {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else {
            throw UpdateError.message("The update's signature couldn't be read.")
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess else {
            throw UpdateError.message("The update isn't signed by Pillowcast, so it wasn't installed.")
        }
    }

    // MARK: Install

    /// Why Pillowcast can't replace itself where it is, if it can't.
    static var installLocationProblem: String? {
        let path = Bundle.main.bundlePath
        if path.contains("/AppTranslocation/") {
            return "To get updates, move Pillowcast to your Applications folder and open it from there."
        }
        let parent = (path as NSString).deletingLastPathComponent
        if !FileManager.default.isWritableFile(atPath: parent) || !FileManager.default.isWritableFile(atPath: path) {
            return "Pillowcast can't update itself in \(parent). Move it to your Applications folder."
        }
        return nil
    }

    func askToRestart(version: String) {
        let alert = NSAlert()
        alert.messageText = "Pillowcast \(version) is ready"
        alert.informativeText = "Restart now to start using it, or keep watching: it installs when you quit Pillowcast."
        if let notes = releaseNotes {
            let plain = (try? AttributedString(markdown: notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
                .map { String($0.characters) } ?? notes
            alert.informativeText += "\n\nWhat's new:\n" + (plain.count > 900 ? plain.prefix(900) + "…" : plain)
        }
        alert.addButton(withTitle: "Restart Now")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn { installAndRelaunch() }
    }

    func installAndRelaunch() {
        guard launchInstaller(relaunch: true) else { return }
        NSApp.terminate(nil)
    }

    /// Called as Pillowcast quits: a downloaded update replaces the app once it has closed.
    func installOnQuit() {
        _ = launchInstaller(relaunch: false)
    }

    /// Starts a small script that waits for Pillowcast to quit, swaps in the new app (putting
    /// the old one back if that fails), and optionally opens it.
    private func launchInstaller(relaunch: Bool) -> Bool {
        guard !installing, let stagedApp, let stagingDir else { return false }
        let script = Self.installScript(
            pid: ProcessInfo.processInfo.processIdentifier,
            app: Bundle.main.bundlePath,
            newApp: stagedApp.path,
            stagingDir: stagingDir.path,
            relaunch: relaunch
        )
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        do {
            try process.run()
        } catch {
            phase = .failed("The update couldn't be installed: \(error.localizedDescription)")
            return false
        }
        installing = true
        return true
    }

    nonisolated static func installScript(pid: Int32, app: String, newApp: String, stagingDir: String, relaunch: Bool) -> String {
        func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return """
        PID=\(pid); APP=\(quote(app)); NEW=\(quote(newApp)); STAGING=\(quote(stagingDir))
        i=0; while kill -0 "$PID" 2>/dev/null && [ $i -lt 600 ]; do sleep 0.1; i=$((i+1)); done
        # Pillowcast didn't quit after all: leave it alone.
        if kill -0 "$PID" 2>/dev/null; then exit 0; fi
        OLD="$APP.old-$$"
        if mv "$APP" "$OLD"; then
            if ditto "$NEW" "$APP"; then rm -rf "$OLD"; else rm -rf "$APP"; mv "$OLD" "$APP"; fi
        fi
        xattr -dr com.apple.quarantine "$APP" 2>/dev/null
        rm -rf "$STAGING"
        \(relaunch ? "open \"$APP\"" : ":")
        """
    }

    // MARK: Versions

    /// "v1.2.0" → "1.2.0".
    nonisolated static func normalized(_ tag: String) -> String {
        tag.hasPrefix("v") || tag.hasPrefix("V") ? String(tag.dropFirst()) : tag
    }

    /// Compares dotted version numbers: 1.10 is newer than 1.9, and 1.0 is the same as 1.0.0.
    nonisolated static func compare(_ a: String, _ b: String) -> Int {
        func parts(_ v: String) -> [Int] {
            normalized(v).split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    private func alert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
