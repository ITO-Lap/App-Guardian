import Foundation

/// An update the console offers from Endpoint Central. The console fetches the installer with its own
/// credentials and serves it over a short-lived signed link, so no Endpoint Central secret reaches the Mac.
public struct EndpointCentralUpdate: Codable, Equatable, Sendable {
    public let bundleId: String
    public let version: String
    public let patchId: String
    public let downloadURL: String
}

public struct EndpointCentralUpdateList: Codable, Sendable { public let items: [EndpointCentralUpdate] }

public extension LatestVersionInfo {
    /// Fails closed: HTTPS only, the link must point at the same host as the console API, the file must
    /// be a zip/dmg/pkg, and the version must actually be newer. The install engine still verifies the
    /// developer team, signature and notarization before anything is replaced.
    static func endpointCentral(_ update: EndpointCentralUpdate, installedVersion: String, apiHost: String?) -> LatestVersionInfo? {
        guard let url = URL(string: update.downloadURL), url.scheme == "https",
              let host = url.host, host == apiHost,
              ["zip", "dmg", "pkg"].contains(url.pathExtension.lowercased()),
              LatestVersionLookup.isNewer(update.version, than: installedVersion) else { return nil }
        return LatestVersionInfo(version: update.version, source: .endpointCentral, isBuildNumber: false,
                                 storeURL: nil, downloadURL: url, edSignature: nil, expectedLength: nil)
    }
}
