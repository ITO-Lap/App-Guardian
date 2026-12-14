import CryptoKit
import Darwin
import Foundation
import GuardianInventory
import GuardianShared
import Security

public enum UpdateInstallPhase: Equatable, Sendable {
    case downloading(Double)
    case verifying
    case installing
    case done(version: String)
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .downloading, .verifying, .installing: true
        case .done, .failed: false
        }
    }
}

public struct UpdateInstallError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// What a caller may ask for. Deliberately small: everything that decides trust (installed team ID,
/// installed version, signing key) is read from the app on disk by the engine, never from the caller.
public struct UpdateInstallRequest: Codable, Equatable, Sendable {
    public let bundleID: String
    public let installPath: String
    public let downloadURL: String
    public let edSignature: String?
    public let expectedLength: Int64?
    public let sha256: String?

    public init(bundleID: String, installPath: String, downloadURL: String, edSignature: String?, expectedLength: Int64?, sha256: String? = nil) {
        self.sha256 = sha256
        self.bundleID = bundleID
        self.installPath = installPath
        self.downloadURL = downloadURL
        self.edSignature = edSignature
        self.expectedLength = expectedLength
    }
}

/// Download → verify → atomically replace an installed Developer ID app. Runs identically as the
/// logged-in user (apps they can write) or as root inside the LaunchDaemon helper (any app under
/// /Applications). Fails closed at every step; never launches anything.
public enum UpdateInstallEngine {
    public static let maxArchiveBytes: Int64 = 3_000_000_000

    /// - Parameter restrictToSystemApplications: true in the root helper, where the caller is not
    ///   trusted to name arbitrary paths: only `/Applications/X.app` or `/Applications/Folder/X.app`.
    public static func install(
        _ request: UpdateInstallRequest,
        restrictToSystemApplications: Bool,
        progress: @escaping @Sendable (UpdateInstallPhase) -> Void
    ) async throws -> String {
        let installURL = try validatedInstallURL(request.installPath, restrictToSystemApplications: restrictToSystemApplications)
        guard let installedInfo = NSDictionary(contentsOf: installURL.appendingPathComponent("Contents/Info.plist")),
              installedInfo["CFBundleIdentifier"] as? String == request.bundleID,
              let installedVersion = installedInfo["CFBundleShortVersionString"] as? String else {
            throw UpdateInstallError("The installed app doesn't match the requested application.")
        }
        guard let installedTeam = teamIdentifier(of: installURL) else {
            throw UpdateInstallError("The installed app isn't a Developer ID signed app, so its updates can't be verified.")
        }
        guard let downloadURL = URL(string: request.downloadURL), downloadURL.scheme == "https",
              ["zip", "dmg", "pkg"].contains(downloadURL.pathExtension.lowercased()) else {
            throw UpdateInstallError("This update isn't a downloadable zip, dmg or pkg over HTTPS.")
        }
        if downloadURL.pathExtension.lowercased() == "pkg", geteuid() != 0 {
            throw UpdateInstallError("Installer packages need the App Guardian background helper (administrator rights), which isn't installed.")
        }
        if let length = request.expectedLength, length > maxArchiveBytes {
            throw UpdateInstallError("The update download is larger than the allowed size.")
        }
        if isBundleRunning(at: installURL) {
            throw UpdateInstallError("The app is running. Quit it, then retry.")
        }
        if geteuid() != 0, downloadURL.pathExtension.lowercased() != "pkg" {
            guard FileManager.default.isWritableFile(atPath: installURL.deletingLastPathComponent().path),
                  FileManager.default.isDeletableFile(atPath: installURL.path) else {
                throw UpdateInstallError("This app needs administrator rights and the background helper isn't installed.")
            }
        }

        let work = try makeWorkDirectory()
        defer { try? FileManager.default.removeItem(at: work) }

        let ext = downloadURL.pathExtension.lowercased()
        let archive = work.appendingPathComponent("update.\(ext)")
        try await download(downloadURL, to: archive, progress: progress)

        progress(.verifying)
        if let expected = request.sha256?.lowercased(), !expected.isEmpty {
            let digest = SHA256.hash(data: try Data(contentsOf: archive, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
            guard digest == expected else { throw UpdateInstallError("The download's checksum doesn't match the published checksum.") }
        }
        try verifyFeedSignature(archive: archive, signature: request.edSignature, installedInfo: installedInfo)
        if ext == "pkg" {
            return try installPackage(archive, installURL: installURL, request: request, installedTeam: installedTeam,
                                      installedVersion: installedVersion, progress: progress)
        }
        let staged = work.appendingPathComponent("staged", isDirectory: true)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
        try extract(archive: archive, ext: ext, into: staged, work: work)
        let newApp = try locateApp(in: staged, bundleID: request.bundleID)

        let newVersion = Bundle(url: newApp)?.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard LatestVersionLookup.isNewer(newVersion, than: installedVersion) else {
            throw UpdateInstallError("The downloaded app is not newer than the installed version.")
        }
        let assessment = DeveloperSignatureVerifier.assess(bundleAt: newApp, expectedTeamIDs: [installedTeam])
        guard assessment.signatureValid else { throw UpdateInstallError("The downloaded app's code signature is invalid.") }
        guard assessment.teamIDAllowed else { throw UpdateInstallError("The downloaded app is signed by a different developer than the installed one.") }
        guard assessment.notarizationValid || gatekeeperAcceptsNotarized(newApp) else { throw UpdateInstallError("The downloaded app is not notarized by Apple.") }

        progress(.installing)
        if isBundleRunning(at: installURL) { throw UpdateInstallError("The app was opened during the update. Quit it, then retry.") }

        let attributes = try? FileManager.default.attributesOfItem(atPath: installURL.path)
        makeBackup(of: installURL, bundleID: request.bundleID, version: installedVersion)
        _ = try FileManager.default.replaceItemAt(installURL, withItemAt: newApp)
        if geteuid() == 0, let uid = attributes?[.ownerAccountID] as? NSNumber, let gid = attributes?[.groupOwnerAccountID] as? NSNumber {
            // Keep the original owner so the app can still manage itself after a root-run update.
            _ = try? run("/usr/sbin/chown", ["-R", "\(uid):\(gid)", installURL.path])
        }
        progress(.done(version: newVersion))
        return newVersion
    }

    // MARK: - Rollback

    private static func backupRoot() -> URL {
        let base = geteuid() == 0
            ? URL(fileURLWithPath: "/Library/Application Support", isDirectory: true)
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("AppGuardian/Backups", isDirectory: true)
    }

    /// Keeps exactly one copy of the version being replaced so a bad update can be undone.
    private static func makeBackup(of installURL: URL, bundleID: String, version: String) {
        let fm = FileManager.default
        let dir = backupRoot().appendingPathComponent(bundleID, isDirectory: true)
        try? fm.removeItem(at: dir)
        guard (try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil else { return }
        try? fm.copyItem(at: installURL, to: dir.appendingPathComponent(installURL.lastPathComponent))
        try? Data(version.utf8).write(to: dir.appendingPathComponent("version.txt"))
    }

    /// Version available to restore, if a backup exists for the current user context.
    public static func backupVersion(bundleID: String) -> String? {
        try? String(contentsOf: backupRoot().appendingPathComponent(bundleID).appendingPathComponent("version.txt"), encoding: .utf8)
    }

    /// Puts the backed-up version back after verifying it is the same app and same developer.
    public static func rollback(bundleID: String, installPath: String, restrictToSystemApplications: Bool) throws -> String {
        let installURL = try validatedInstallURL(installPath, restrictToSystemApplications: restrictToSystemApplications)
        let dir = backupRoot().appendingPathComponent(bundleID, isDirectory: true)
        guard let version = backupVersion(bundleID: bundleID),
              let saved = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" })
        else { throw UpdateInstallError("There is no earlier version saved for this app.") }
        guard Bundle(url: saved)?.bundleIdentifier == bundleID,
              let team = teamIdentifier(of: saved), teamIdentifier(of: installURL).map({ $0 == team }) ?? true else {
            throw UpdateInstallError("The saved version failed verification and was not restored.")
        }
        if isBundleRunning(at: installURL) { throw UpdateInstallError("The app is running. Quit it, then retry.") }
        let attributes = try? FileManager.default.attributesOfItem(atPath: installURL.path)
        let temp = installURL.deletingLastPathComponent().appendingPathComponent(".AppGuardian-restore-\(UUID().uuidString).app")
        try FileManager.default.copyItem(at: saved, to: temp)
        _ = try FileManager.default.replaceItemAt(installURL, withItemAt: temp)
        if geteuid() == 0, let uid = attributes?[.ownerAccountID] as? NSNumber, let gid = attributes?[.groupOwnerAccountID] as? NSNumber {
            _ = try? run("/usr/sbin/chown", ["-R", "\(uid):\(gid)", installURL.path])
        }
        try? FileManager.default.removeItem(at: dir)
        return version
    }

    // MARK: - Installer packages (root helper only)

    /// A package may only install if it is signed by a Developer ID Installer certificate of the same
    /// team as the installed app and Gatekeeper reports it notarized; the result is then re-verified.
    private static func installPackage(
        _ pkg: URL, installURL: URL, request: UpdateInstallRequest, installedTeam: String,
        installedVersion: String, progress: @escaping @Sendable (UpdateInstallPhase) -> Void
    ) throws -> String {
        let signature = String(data: try run("/usr/sbin/pkgutil", ["--check-signature", pkg.path]), encoding: .utf8) ?? ""
        guard signature.contains("Developer ID Installer"), signature.contains("(\(installedTeam))") else {
            throw UpdateInstallError("The installer package isn't signed by the same developer as the installed app.")
        }
        guard gatekeeperAcceptsPackage(pkg) else { throw UpdateInstallError("The installer package is not notarized by Apple.") }

        progress(.installing)
        if isBundleRunning(at: installURL) { throw UpdateInstallError("The app was opened during the update. Quit it, then retry.") }
        makeBackup(of: installURL, bundleID: request.bundleID, version: installedVersion)
        _ = try run("/usr/sbin/installer", ["-pkg", pkg.path, "-target", "/"])

        guard let info = NSDictionary(contentsOf: installURL.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == request.bundleID,
              let newVersion = info["CFBundleShortVersionString"] as? String,
              LatestVersionLookup.isNewer(newVersion, than: installedVersion),
              teamIdentifier(of: installURL) == installedTeam else {
            throw UpdateInstallError("The installer ran but the app wasn't updated to a newer, correctly signed version.")
        }
        progress(.done(version: newVersion))
        return newVersion
    }

    static func gatekeeperAcceptsPackage(_ pkg: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        process.arguments = ["--assess", "--type", "install", "--verbose=2", pkg.path]
        let pipe = Pipe()
        process.standardError = pipe; process.standardOutput = pipe
        guard (try? process.run()) != nil else { return false }
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        return process.terminationStatus == 0 && output.contains("Notarized Developer ID")
    }

    // MARK: - Validation

    public static func validatedInstallURL(_ path: String, restrictToSystemApplications: Bool) throws -> URL {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard url.pathExtension == "app", url.path == url.resolvingSymlinksInPath().path else {
            throw UpdateInstallError("The application path isn't a plain .app bundle.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw UpdateInstallError("The application is no longer installed.")
        }
        if restrictToSystemApplications {
            let components = url.pathComponents   // ["/", "Applications", ("Folder",) "X.app"]
            guard components.count >= 3, components.count <= 4, components[0] == "/", components[1] == "Applications" else {
                throw UpdateInstallError("Only apps in /Applications can be updated by the background helper.")
            }
        }
        return url
    }

    public static func teamIdentifier(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let team = values[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else { return nil }
        return team
    }

    /// Asks Gatekeeper (which also consults Apple's notarization service online) when the bundle has
    /// no stapled ticket, so the static "notarized" requirement alone can't confirm it.
    static func gatekeeperAcceptsNotarized(_ app: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/spctl")
        process.arguments = ["--assess", "--type", "execute", "--verbose=2", app.path]
        let pipe = Pipe()
        process.standardError = pipe
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { return false }
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        return process.terminationStatus == 0 && output.contains("Notarized Developer ID")
    }

    /// True when any process's executable lives inside the bundle (works for all users when root).
    public static func isBundleRunning(at bundleURL: URL) -> Bool {
        let prefix = bundleURL.path + "/"
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 32)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(Int(max(0, filled))) where pid > 0 {
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            if length > 0, String(cString: buffer).hasPrefix(prefix) { return true }
        }
        return false
    }

    // MARK: - Steps

    private static func makeWorkDirectory() throws -> URL {
        let base: URL
        if geteuid() == 0 {
            base = URL(fileURLWithPath: "/Library/Application Support/AppGuardian/staging", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else {
            base = FileManager.default.temporaryDirectory
        }
        let work = base.appendingPathComponent("AppGuardian-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return work
    }

    private static func download(_ url: URL, to destination: URL, progress: @escaping @Sendable (UpdateInstallPhase) -> Void) async throws {
        let delegate = DownloadProgressDelegate(limit: maxArchiveBytes) { progress(.downloading($0)) }
        let (tmp, response) = try await URLSession.shared.download(from: url, delegate: delegate)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: tmp)
            throw UpdateInstallError("The download server returned an error.")
        }
        if delegate.exceededLimit {
            try? FileManager.default.removeItem(at: tmp)
            throw UpdateInstallError("The update download is larger than the allowed size.")
        }
        try FileManager.default.moveItem(at: tmp, to: destination)
        progress(.downloading(1))
    }

    /// If the installed app publishes a Sparkle Ed25519 key, the feed must supply a valid signature.
    private static func verifyFeedSignature(archive: URL, signature: String?, installedInfo: NSDictionary) throws {
        guard let keyB64 = installedInfo["SUPublicEDKey"] as? String else { return }
        guard let signature else { throw UpdateInstallError("The update feed did not provide the signature this app requires.") }
        guard let keyData = Data(base64Encoded: keyB64), let sigData = Data(base64Encoded: signature),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            throw UpdateInstallError("The update signature could not be read.")
        }
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard key.isValidSignature(sigData, for: data) else { throw UpdateInstallError("The update's signature doesn't match the developer's key.") }
    }

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateInstallError("Unpacking the update failed.") }
        return data
    }

    private static func extract(archive: URL, ext: String, into staged: URL, work: URL) throws {
        if ext == "zip" {
            try run("/usr/bin/ditto", ["-x", "-k", archive.path, staged.path])
            return
        }
        let mount = work.appendingPathComponent("mount", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: false)
        try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noverify", "-noautoopen", "-mountpoint", mount.path, archive.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
        let apps = (try? FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)) ?? []
        for app in apps where app.pathExtension == "app" {
            try run("/usr/bin/ditto", [app.path, staged.appendingPathComponent(app.lastPathComponent).path])
        }
    }

    private static func locateApp(in directory: URL, bundleID: String) throws -> URL {
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "app" else { continue }
            enumerator?.skipDescendants()
            if Bundle(url: url)?.bundleIdentifier == bundleID { return url }
        }
        throw UpdateInstallError("The update archive doesn't contain this application.")
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let limit: Int64
    private let report: @Sendable (Double) -> Void
    private(set) var exceededLimit = false

    init(limit: Int64, report: @escaping @Sendable (Double) -> Void) {
        self.limit = limit
        self.report = report
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit {
            exceededLimit = true
            downloadTask.cancel()
            return
        }
        if totalBytesExpectedToWrite > 0 { report(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
