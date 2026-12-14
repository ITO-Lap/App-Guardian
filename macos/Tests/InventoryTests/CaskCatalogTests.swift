import XCTest
@testable import GuardianShared

final class CaskCatalogTests: XCTestCase {
    func testIndexesByAppNameAndPrefersStableCask() {
        let casks: [[String: Any]] = [
            ["token": "firefox@beta", "version": "200.0b1", "url": "https://x.test/ff-beta.dmg", "sha256": "aa",
             "artifacts": [["app": ["Firefox.app"]]]],
            ["token": "firefox", "version": "199.0,abc", "url": "https://x.test/ff.dmg", "sha256": "no_check",
             "artifacts": [["app": ["Firefox.app"]]]],
            ["token": "latestapp", "version": "latest", "url": "https://x.test/l.zip", "artifacts": [["app": ["L.app"]]]],
            ["token": "insecure", "version": "1.0", "url": "http://x.test/i.zip", "artifacts": [["app": ["I.app"]]]],
        ]
        let index = CaskCatalog.build(from: casks)
        XCTAssertEqual(index["firefox.app"]?.token, "firefox")
        XCTAssertEqual(index["firefox.app"]?.version, "199.0")
        XCTAssertNil(index["firefox.app"]?.sha256)
        XCTAssertNil(index["l.app"])
        XCTAssertNil(index["i.app"])
    }
}
