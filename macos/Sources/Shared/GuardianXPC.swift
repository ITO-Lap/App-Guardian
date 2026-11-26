import Foundation

@objc public protocol GuardianXPCProtocol {
    func requestInventoryScan(includeUserApplications: Bool, reply: @escaping (NSData?, NSError?) -> Void)
    func requestApprovedUpdate(updateID: NSUUID, reply: @escaping (NSUUID?, NSError?) -> Void)
    func cancelUpdate(executionID: NSUUID, reply: @escaping (NSError?) -> Void)
}

public enum GuardianXPCError: Error {
    case unauthorizedClient
    case policyDenied
    case unsupportedOperation
}