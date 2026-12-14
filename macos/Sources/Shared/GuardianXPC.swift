import Security
import Foundation

public let guardianHelperMachServiceName = "com.example.appguardian.helper"
public let guardianAgentIdentifier = "com.example.appguardian.agent"

@objc public protocol GuardianXPCProtocol {
    func requestInventoryScan(includeUserApplications: Bool, reply: @escaping (NSData?, NSError?) -> Void)
    func requestApprovedUpdate(updateID: NSUUID, reply: @escaping (NSUUID?, NSError?) -> Void)
    func cancelUpdate(executionID: NSUUID, reply: @escaping (NSError?) -> Void)

    /// Liveness probe; replies with the helper's version string.
    func ping(reply: @escaping (NSString) -> Void)
    /// `requestJSON` is a JSON-encoded `UpdateInstallRequest`. Progress is pushed through the
    /// connection's exported `GuardianProgressReceiver`. Replies (newVersion, errorMessage).
    /// Restores the version saved before the last update. Replies (restoredVersion, errorMessage).
    func rollbackUpdate(bundleID: NSString, installPath: NSString, reply: @escaping (NSString?, NSString?) -> Void)
    func installUpdate(requestJSON: NSData, requestID: NSString, reply: @escaping (NSString?, NSString?) -> Void)
}

/// Implemented by the agent; the root helper calls it to report install progress.
@objc public protocol GuardianProgressReceiver {
    func installProgress(requestID: NSString, phase: NSString, fraction: Double)
}

public enum GuardianXPCError: Error {
    case unauthorizedClient
    case policyDenied
    case unsupportedOperation
}

/// Code-signing requirement for the other end of the XPC connection. If this process is Developer
/// ID signed, the peer must be signed by the same team; otherwise (local ad-hoc development
/// builds) only the signing identifier is enforced.
public func guardianPeerRequirement(identifier: String) -> String {
    var code: SecCode?
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    if SecCodeCopySelf([], &code) == errSecSuccess, let code,
       SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
       SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
       let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
        return "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
    }
    return "identifier \"\(identifier)\""
}
