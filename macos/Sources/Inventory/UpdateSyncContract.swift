import Foundation

/// Wire types for `PUT /api/v1/devices/inventory` and `GET /api/v1/devices/{deviceId}/update-candidates`,
/// matching `api/openapi.yaml`. These are pure data types; networking lives in `GuardianAPIClient`
/// (GuardianShared) so this target has no URLSession dependency.
public struct InventoryApplicationPayload: Codable, Equatable, Sendable {
    public let bundleId: String
    public let displayName: String
    public let installedVersion: String
    public let bundleVersion: String?
    public let installPath: String
    public let installSource: InventoryInstallSource
    public let signingTeamId: String?
    public let lastModifiedAt: Date?

    public init(from application: DiscoveredApplication) {
        bundleId = application.bundleID
        displayName = application.name
        installedVersion = application.shortVersion
        bundleVersion = application.bundleVersion == "unknown" ? nil : application.bundleVersion
        installPath = application.installPath
        installSource = application.installSource
        signingTeamId = application.teamID
        lastModifiedAt = application.modifiedAt
    }
}

public struct DeviceInventorySyncPayload: Codable, Equatable, Sendable {
    public let serialNumber: String
    public let hostname: String
    public let currentUserName: String?
    public let osVersion: String?
    public let agentVersion: String?
    public let scannedAt: Date
    public let applications: [InventoryApplicationPayload]

    /// Returns nil when the snapshot has no stable serial number: the tenant-scoped uniqueness
    /// the server relies on to dedupe devices doesn't hold without one, so sync must not proceed.
    public init?(snapshot: InventorySnapshot, agentVersion: String?) {
        guard let serialNumber = snapshot.device.serialNumber, !serialNumber.isEmpty else { return nil }
        self.serialNumber = serialNumber
        hostname = snapshot.device.hostname
        currentUserName = snapshot.device.currentUserName
        osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        self.agentVersion = agentVersion
        scannedAt = snapshot.scannedAt
        applications = snapshot.applications.map(InventoryApplicationPayload.init(from:))
    }
}

public struct DeviceInventorySyncResult: Codable, Equatable, Sendable {
    public struct SyncedApplication: Codable, Equatable, Sendable {
        public let applicationId: String
        public let bundleId: String
        public let classification: String
    }

    public let deviceId: String
    public let applications: [SyncedApplication]
}

public struct RemoteUpdateCandidateList: Codable, Equatable, Sendable {
    public let items: [RemoteUpdateCandidate]
}

public struct RemoteUpdateCandidate: Codable, Equatable, Sendable {
    public let applicationId: String
    public let availableUpdateId: String
    public let bundleId: String
    public let installedVersion: String
    public let targetVersion: String
    public let source: ApprovedUpdateSource
    public let sourcePolicyApproved: Bool
    public let appPolicyApproved: Bool
    public let silentInstallAllowed: Bool
    public let allowGracefulQuit: Bool
    public let minimumBatteryPercent: Int
    public let minimumFreeBytes: Int64
    public let maintenanceWindowCount: Int
    public let expectedTeamIds: [String]
    public let digestRequired: Bool
    public let artifactDigestSha256: String?
}
