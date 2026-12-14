import XCTest
@testable import GuardianShared

final class EndpointCentralUpdatesTests: XCTestCase {
    private func update(_ url: String, version: String = "2.0") -> EndpointCentralUpdate {
        EndpointCentralUpdate(bundleId: "com.a.b", version: version, patchId: "9", downloadURL: url)
    }

    func testAcceptsSignedLinkOnApiHost() {
        let info = LatestVersionInfo.endpointCentral(update("https://api.corp.test/api/v1/endpoint-central/packages/9/package.pkg?sig=x"), installedVersion: "1.0", apiHost: "api.corp.test")
        XCTAssertEqual(info?.source, .endpointCentral)
        XCTAssertEqual(info?.version, "2.0")
        XCTAssertNotNil(info?.downloadURL)
    }
    func testRejectsOtherHostHttpBadExtensionAndNotNewer() {
        XCTAssertNil(LatestVersionInfo.endpointCentral(update("https://evil.test/package.pkg"), installedVersion: "1.0", apiHost: "api.corp.test"))
        XCTAssertNil(LatestVersionInfo.endpointCentral(update("http://api.corp.test/package.pkg"), installedVersion: "1.0", apiHost: "api.corp.test"))
        XCTAssertNil(LatestVersionInfo.endpointCentral(update("https://api.corp.test/package.exe"), installedVersion: "1.0", apiHost: "api.corp.test"))
        XCTAssertNil(LatestVersionInfo.endpointCentral(update("https://api.corp.test/package.pkg", version: "1.0"), installedVersion: "1.0", apiHost: "api.corp.test"))
    }
}
