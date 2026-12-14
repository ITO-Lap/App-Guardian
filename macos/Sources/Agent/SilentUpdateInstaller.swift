import Foundation
import GuardianInstaller
import GuardianInventory
import GuardianShared

typealias InstallPhase = UpdateInstallPhase

/// Installs an update for one app. Prefers the root LaunchDaemon helper (can update any app in
/// /Applications, including admin-owned ones); if it isn't installed, falls back to doing the same
/// verified in-place update as the logged-in user for apps that user can write.
enum SilentUpdateInstaller {
    static func rollback(app: DiscoveredApplication) async throws -> String {
        if await PrivilegedHelperClient.isAvailable() {
            return try await PrivilegedHelperClient.rollback(bundleID: app.bundleID, installPath: app.installPath)
        }
        return try UpdateInstallEngine.rollback(bundleID: app.bundleID, installPath: app.installPath, restrictToSystemApplications: false)
    }

    static func install(
        app: DiscoveredApplication,
        info: LatestVersionInfo,
        progress: @escaping @MainActor (InstallPhase) -> Void
    ) async throws -> String {
        guard let downloadURL = info.downloadURL else {
            throw UpdateInstallError("This app updates through the App Store and can't be updated silently.")
        }
        let request = UpdateInstallRequest(
            bundleID: app.bundleID, installPath: app.installPath,
            downloadURL: downloadURL.absoluteString, edSignature: info.edSignature, expectedLength: info.expectedLength, sha256: info.sha256
        )
        let report: @Sendable (UpdateInstallPhase) -> Void = { phase in Task { @MainActor in progress(phase) } }
        if await PrivilegedHelperClient.isAvailable() {
            return try await PrivilegedHelperClient.install(request, progress: report)
        }
        return try await UpdateInstallEngine.install(request, restrictToSystemApplications: false, progress: report)
    }
}

// MARK: - XPC client

final class HelperProgressReceiver: NSObject, GuardianProgressReceiver, @unchecked Sendable {
    private let handler: @Sendable (UpdateInstallPhase) -> Void
    init(handler: @escaping @Sendable (UpdateInstallPhase) -> Void) { self.handler = handler }

    func installProgress(requestID: NSString, phase: NSString, fraction: Double) {
        switch phase as String {
        case "downloading": handler(.downloading(fraction))
        case "verifying": handler(.verifying)
        case "installing": handler(.installing)
        default: break   // completion/failure arrive through the reply
        }
    }
}

private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }

    func resume(_ result: Result<T, Error>) {
        lock.lock(); let c = continuation; continuation = nil; lock.unlock()
        c?.resume(with: result)
    }
}

enum PrivilegedHelperClient {
    private static func makeConnection(receiver: GuardianProgressReceiver?) -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: guardianHelperMachServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: GuardianXPCProtocol.self)
        connection.setCodeSigningRequirement(guardianPeerRequirement(identifier: guardianHelperMachServiceName))
        if let receiver {
            connection.exportedInterface = NSXPCInterface(with: GuardianProgressReceiver.self)
            connection.exportedObject = receiver
        }
        connection.resume()
        return connection
    }

    /// True when the root helper answers a ping within 2 seconds.
    static func isAvailable() async -> Bool {
        let connection = makeConnection(receiver: nil)
        defer { connection.invalidate() }
        do {
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
                let once = ResumeOnce(continuation)
                connection.invalidationHandler = { once.resume(.success(false)) }
                connection.interruptionHandler = { once.resume(.success(false)) }
                let proxy = connection.remoteObjectProxyWithErrorHandler { _ in once.resume(.success(false)) } as? GuardianXPCProtocol
                proxy?.ping { _ in once.resume(.success(true)) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { once.resume(.success(false)) }
            }
        } catch { return false }
    }

    static func rollback(bundleID: String, installPath: String) async throws -> String {
        let connection = makeConnection(receiver: nil)
        defer { connection.invalidate() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let once = ResumeOnce(continuation)
            let lost = UpdateInstallError("Lost connection to the App Guardian background helper.")
            connection.invalidationHandler = { once.resume(.failure(lost)) }
            connection.interruptionHandler = { once.resume(.failure(lost)) }
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ once.resume(.failure($0)) }) as? GuardianXPCProtocol else {
                once.resume(.failure(lost)); return
            }
            proxy.rollbackUpdate(bundleID: bundleID as NSString, installPath: installPath as NSString) { version, error in
                if let version { once.resume(.success(version as String)) }
                else { once.resume(.failure(UpdateInstallError((error as String?) ?? "Restoring the earlier version failed."))) }
            }
        }
    }

    static func install(_ request: UpdateInstallRequest, progress: @escaping @Sendable (UpdateInstallPhase) -> Void) async throws -> String {
        let receiver = HelperProgressReceiver(handler: progress)
        let connection = makeConnection(receiver: receiver)
        defer { connection.invalidate() }
        let data = try JSONEncoder().encode(request)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            let once = ResumeOnce(continuation)
            let lost = UpdateInstallError("Lost connection to the App Guardian background helper.")
            connection.invalidationHandler = { once.resume(.failure(lost)) }
            connection.interruptionHandler = { once.resume(.failure(lost)) }
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ once.resume(.failure($0)) }) as? GuardianXPCProtocol else {
                once.resume(.failure(lost)); return
            }
            proxy.installUpdate(requestJSON: data as NSData, requestID: UUID().uuidString as NSString) { version, error in
                if let version { once.resume(.success(version as String)) }
                else { once.resume(.failure(UpdateInstallError((error as String?) ?? "The update failed."))) }
            }
        }
    }
}
