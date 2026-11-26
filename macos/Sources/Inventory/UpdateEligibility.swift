import Foundation

public enum ApprovedUpdateSource: String, Codable, Sendable {
    case vendorAPI
    case signedVendorPackage
    case sparkle
    case microsoftAutoUpdate
    case policyEnabledHomebrewCask
}

public struct UpdateCandidateEvidence: Codable, Equatable, Sendable {
    public let bundleID: String
    public let installedVersion: String
    public let targetVersion: String
    public let source: ApprovedUpdateSource
    public let sourcePolicyApproved: Bool
    public let appPolicyApproved: Bool
    public let silentInstallAllowed: Bool
    public let bundleIDMatches: Bool
    public let developerSignatureValid: Bool
    public let teamIDAllowed: Bool
    public let notarizationValid: Bool
    public let digestRequired: Bool
    public let digestValid: Bool
    public let packageSignatureValid: Bool
    public let maintenanceWindowOpen: Bool
    public let onACPower: Bool
    public let batteryPercent: Int
    public let minimumBatteryPercent: Int
    public let freeBytes: Int64
    public let requiredFreeBytes: Int64
    public let appIsActive: Bool
    public let gracefulQuitAllowed: Bool

    public init(
        bundleID: String,
        installedVersion: String,
        targetVersion: String,
        source: ApprovedUpdateSource,
        sourcePolicyApproved: Bool,
        appPolicyApproved: Bool,
        silentInstallAllowed: Bool,
        bundleIDMatches: Bool,
        developerSignatureValid: Bool,
        teamIDAllowed: Bool,
        notarizationValid: Bool,
        digestRequired: Bool,
        digestValid: Bool,
        packageSignatureValid: Bool,
        maintenanceWindowOpen: Bool,
        onACPower: Bool,
        batteryPercent: Int,
        minimumBatteryPercent: Int,
        freeBytes: Int64,
        requiredFreeBytes: Int64,
        appIsActive: Bool,
        gracefulQuitAllowed: Bool
    ) {
        self.bundleID = bundleID
        self.installedVersion = installedVersion
        self.targetVersion = targetVersion
        self.source = source
        self.sourcePolicyApproved = sourcePolicyApproved
        self.appPolicyApproved = appPolicyApproved
        self.silentInstallAllowed = silentInstallAllowed
        self.bundleIDMatches = bundleIDMatches
        self.developerSignatureValid = developerSignatureValid
        self.teamIDAllowed = teamIDAllowed
        self.notarizationValid = notarizationValid
        self.digestRequired = digestRequired
        self.digestValid = digestValid
        self.packageSignatureValid = packageSignatureValid
        self.maintenanceWindowOpen = maintenanceWindowOpen
        self.onACPower = onACPower
        self.batteryPercent = batteryPercent
        self.minimumBatteryPercent = minimumBatteryPercent
        self.freeBytes = freeBytes
        self.requiredFreeBytes = requiredFreeBytes
        self.appIsActive = appIsActive
        self.gracefulQuitAllowed = gracefulQuitAllowed
    }
}

public struct UpdateEligibility: Codable, Equatable, Sendable {
    public let eligible: Bool
    public let blockedReasons: [String]
}

public enum UpdateEligibilityEvaluator {
    public static func evaluate(_ evidence: UpdateCandidateEvidence) -> UpdateEligibility {
        var reasons: [String] = []

        if evidence.bundleID.isEmpty || !evidence.bundleIDMatches { reasons.append("Expected bundle ID was not verified") }
        if !evidence.appPolicyApproved { reasons.append("Application is not approved by policy") }
        if !evidence.sourcePolicyApproved { reasons.append("Update source is not approved by policy") }
        if !evidence.silentInstallAllowed { reasons.append("Policy does not permit silent installation") }
        if !isNewer(evidence.targetVersion, than: evidence.installedVersion) { reasons.append("Target version is not verified as newer") }
        if !evidence.developerSignatureValid { reasons.append("Developer signature validation failed") }
        if !evidence.teamIDAllowed { reasons.append("Signing Team ID is not allowlisted") }
        if !evidence.notarizationValid { reasons.append("Notarization validation failed") }
        if evidence.digestRequired && !evidence.digestValid { reasons.append("Trusted-source SHA-256 validation failed") }
        if evidence.source == .signedVendorPackage && !evidence.packageSignatureValid { reasons.append("Package signature validation failed") }
        if !evidence.maintenanceWindowOpen { reasons.append("Maintenance window is closed") }
        if !evidence.onACPower && evidence.batteryPercent < evidence.minimumBatteryPercent { reasons.append("Battery level is below policy minimum") }
        if evidence.freeBytes < evidence.requiredFreeBytes { reasons.append("Free disk space is below policy minimum") }
        if evidence.appIsActive && !evidence.gracefulQuitAllowed { reasons.append("Application is active and graceful quit is not permitted") }

        return UpdateEligibility(eligible: reasons.isEmpty, blockedReasons: reasons)
    }

    private static func isNewer(_ target: String, than installed: String) -> Bool {
        guard let targetParts = numericVersionParts(target),
              let installedParts = numericVersionParts(installed) else { return false }
        let count = max(targetParts.count, installedParts.count)
        for index in 0..<count {
            let targetPart = index < targetParts.count ? targetParts[index] : 0
            let installedPart = index < installedParts.count ? installedParts[index] : 0
            if targetPart != installedPart { return targetPart > installedPart }
        }
        return false
    }

    private static func numericVersionParts(_ version: String) -> [UInt64]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var numbers: [UInt64] = []
        for part in parts {
            guard !part.isEmpty,
                  part.allSatisfy(\.isNumber),
                  let number = UInt64(part) else { return nil }
            numbers.append(number)
        }
        return numbers
    }
}