import Foundation

/// Device-identity credential for the `Device`-role API calls in `api/openapi.yaml`. This is
/// provisioned onto the Mac by the deployment tooling (see `deployment/endpoint-central/`) as a
/// confidential-client Entra app registration scoped to this fleet — it is never fabricated,
/// derived from a user's interactive sign-in, or committed to this repository.
public struct DeviceCredentialConfiguration: Codable, Equatable, Sendable {
    public let tenantId: String
    public let clientId: String
    public let clientSecret: String
    public let apiAudience: String
    public let apiBaseURL: URL

    public init(tenantId: String, clientId: String, clientSecret: String, apiAudience: String, apiBaseURL: URL) {
        self.tenantId = tenantId
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.apiAudience = apiAudience
        self.apiBaseURL = apiBaseURL
    }
}

public enum DeviceCredentialStore {
    public static let defaultLocation = URL(fileURLWithPath: "/Library/Application Support/AppGuardian/device-credential.json")

    /// Returns nil (not an error) when the device has not been enrolled yet, so callers can
    /// present "not enrolled" rather than treat an absent file as a transport failure.
    public static func load(from url: URL = defaultLocation, fileManager: FileManager = .default) throws -> DeviceCredentialConfiguration? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(DeviceCredentialConfiguration.self, from: data)
    }
}
