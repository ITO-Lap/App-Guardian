import Foundation
import GuardianInstaller
import GuardianShared

let helperVersion = "0.2.0"

/// Serializes installs per bundle so a repeated click or an auto-install can't race itself.
actor InstallGate {
    private var active = Set<String>()
    func begin(_ bundleID: String) -> Bool { active.insert(bundleID).inserted }
    func end(_ bundleID: String) { active.remove(bundleID) }
}

final class ProgressSink: @unchecked Sendable {
    private let proxy: GuardianProgressReceiver?
    private let requestID: String
    private let lock = NSLock()
    private var lastSent = Date.distantPast

    init(proxy: GuardianProgressReceiver?, requestID: String) {
        self.proxy = proxy
        self.requestID = requestID
    }

    func send(_ phase: UpdateInstallPhase) {
        let (name, fraction): (String, Double) = switch phase {
        case .downloading(let value): ("downloading", value)
        case .verifying: ("verifying", 0)
        case .installing: ("installing", 0)
        case .done: ("done", 1)
        case .failed: ("failed", 0)
        }
        lock.lock(); defer { lock.unlock() }
        // Throttle the chatty download phase; always deliver phase changes.
        if name == "downloading", fraction < 1, Date().timeIntervalSince(lastSent) < 0.2 { return }
        lastSent = Date()
        proxy?.installProgress(requestID: requestID as NSString, phase: name as NSString, fraction: fraction)
    }
}

final class GuardianHelper: NSObject, GuardianXPCProtocol {
    private static let gate = InstallGate()
    private let connection: NSXPCConnection

    init(connection: NSXPCConnection) { self.connection = connection }

    func ping(reply: @escaping (NSString) -> Void) { reply(helperVersion as NSString) }

    func installUpdate(requestJSON: NSData, requestID: NSString, reply: @escaping (NSString?, NSString?) -> Void) {
        guard let request = try? JSONDecoder().decode(UpdateInstallRequest.self, from: requestJSON as Data) else {
            reply(nil, "The update request was malformed." as NSString); return
        }
        let sink = ProgressSink(proxy: connection.remoteObjectProxy as? GuardianProgressReceiver, requestID: requestID as String)
        let replyBox = UncheckedBox(reply)
        Task {
            guard await Self.gate.begin(request.bundleID) else {
                replyBox.value(nil, "An update for this app is already running." as NSString); return
            }
            do {
                let version = try await UpdateInstallEngine.install(request, restrictToSystemApplications: true) { sink.send($0) }
                await Self.gate.end(request.bundleID)
                NSLog("AppGuardianHelper: updated %@ to %@", request.bundleID, version)
                replyBox.value(version as NSString, nil)
            } catch {
                await Self.gate.end(request.bundleID)
                NSLog("AppGuardianHelper: update of %@ failed: %@", request.bundleID, error.localizedDescription)
                replyBox.value(nil, error.localizedDescription as NSString)
            }
        }
    }

    func rollbackUpdate(bundleID: NSString, installPath: NSString, reply: @escaping (NSString?, NSString?) -> Void) {
        let replyBox = UncheckedBox(reply)
        let bundle = bundleID as String, path = installPath as String
        Task {
            guard await Self.gate.begin(bundle) else { replyBox.value(nil, "An update for this app is already running." as NSString); return }
            defer { Task { await Self.gate.end(bundle) } }
            do {
                let version = try UpdateInstallEngine.rollback(bundleID: bundle, installPath: path, restrictToSystemApplications: true)
                NSLog("AppGuardianHelper: restored %@ to %@", bundle, version)
                replyBox.value(version as NSString, nil)
            } catch { replyBox.value(nil, error.localizedDescription as NSString) }
        }
    }

    // Reserved for the policy-driven pipeline; intentionally unavailable.
    func requestInventoryScan(includeUserApplications: Bool, reply: @escaping (NSData?, NSError?) -> Void) { reply(nil, Self.unsupported) }
    func requestApprovedUpdate(updateID: NSUUID, reply: @escaping (NSUUID?, NSError?) -> Void) { reply(nil, Self.unsupported) }
    func cancelUpdate(executionID: NSUUID, reply: @escaping (NSError?) -> Void) { reply(Self.unsupported) }

    private static let unsupported = NSError(domain: "com.example.appguardian.helper", code: 1,
                                             userInfo: [NSLocalizedDescriptionKey: "Operation is not enabled in this build."])
}

final class UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Only the App Guardian agent may talk to this root process (checked by the kernel-verified
        // code signature of the peer, not by anything the peer says).
        connection.setCodeSigningRequirement(guardianPeerRequirement(identifier: guardianAgentIdentifier))
        connection.exportedInterface = NSXPCInterface(with: GuardianXPCProtocol.self)
        connection.exportedObject = GuardianHelper(connection: connection)
        connection.remoteObjectInterface = NSXPCInterface(with: GuardianProgressReceiver.self)
        connection.resume()
        return true
    }
}

let delegate = ListenerDelegate()
let listener = NSXPCListener(machServiceName: guardianHelperMachServiceName)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
