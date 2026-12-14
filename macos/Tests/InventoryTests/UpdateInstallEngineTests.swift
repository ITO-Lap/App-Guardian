import XCTest
import GuardianInstaller

final class UpdateInstallEngineTests: XCTestCase {
    func testHelperRejectsPathsOutsideApplications() {
        for path in ["/tmp/Evil.app", "/Users/me/Applications/X.app", "/Applications/../tmp/X.app",
                     "/Applications/A/B/X.app", "/Applications/NotAnApp", "/System/Applications/Mail.app"] {
            XCTAssertThrowsError(try UpdateInstallEngine.validatedInstallURL(path, restrictToSystemApplications: true), path)
        }
    }

    func testAcceptsPlainAppBundle() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = dir.appendingPathComponent("Demo.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // temp dirs may be symlinked (/var -> /private/var), so validate the resolved path
        let url = try UpdateInstallEngine.validatedInstallURL(app.resolvingSymlinksInPath().path, restrictToSystemApplications: false)
        XCTAssertEqual(url.lastPathComponent, "Demo.app")
    }

    func testRejectsMismatchedBundleID() async {
        let request = UpdateInstallRequest(bundleID: "com.not.safari", installPath: "/System/Volumes/Preboot/none.app",
                                           downloadURL: "https://example.com/x.zip", edSignature: nil, expectedLength: nil)
        do { _ = try await UpdateInstallEngine.install(request, restrictToSystemApplications: true) { _ in }; XCTFail("expected failure") }
        catch {}
    }

    func testRejectsHTTPDownloadAndPackages() async throws {
        guard FileManager.default.fileExists(atPath: "/Applications/Safari.app") else { throw XCTSkip("no Safari") }
        for url in ["http://example.com/x.zip", "https://example.com/x.pkg"] {
            let request = UpdateInstallRequest(bundleID: "com.apple.Safari", installPath: "/Applications/Safari.app",
                                               downloadURL: url, edSignature: nil, expectedLength: nil)
            do { _ = try await UpdateInstallEngine.install(request, restrictToSystemApplications: true) { _ in }; XCTFail(url) }
            catch {}
        }
    }
}
