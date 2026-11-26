import Foundation
import GuardianShared

// Installation is intentionally unavailable until signed-artifact verification,
// policy authorization, and authenticated XPC peer validation are implemented.
final class GuardianHelper: NSObject, GuardianXPCProtocol {
    func requestInventoryScan(includeUserApplications: Bool, reply: @escaping (NSData?, NSError?) -> Void) {
        reply(nil, GuardianXPCError.unsupportedOperation.asNSError)
    }

    func requestApprovedUpdate(updateID: NSUUID, reply: @escaping (NSUUID?, NSError?) -> Void) {
        reply(nil, GuardianXPCError.unsupportedOperation.asNSError)
    }

    func cancelUpdate(executionID: NSUUID, reply: @escaping (NSError?) -> Void) {
        reply(GuardianXPCError.unsupportedOperation.asNSError)
    }
}

private extension GuardianXPCError {
    var asNSError: NSError {
        NSError(domain: "com.example.appguardian.helper", code: 1, userInfo: [NSLocalizedDescriptionKey: "Operation is not enabled in this build."])
    }
}