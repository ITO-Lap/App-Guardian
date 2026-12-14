import XCTest
@testable import GuardianShared

final class MDMPatchDeferralTests: XCTestCase {
    func testOffByDefault() {
        XCTAssertFalse(MDMPatchDeferral.defersAutoInstall(bundleID: "com.a.b", deferToMDM: false, mdmPatchedBundleIDs: []))
    }
    func testEmptyListDefersEveryApp() {
        XCTAssertTrue(MDMPatchDeferral.defersAutoInstall(bundleID: "com.a.b", deferToMDM: true, mdmPatchedBundleIDs: []))
    }
    func testListLimitsDeferral() {
        let ids: Set<String> = ["com.google.Chrome"]
        XCTAssertTrue(MDMPatchDeferral.defersAutoInstall(bundleID: "com.google.Chrome", deferToMDM: true, mdmPatchedBundleIDs: ids))
        XCTAssertFalse(MDMPatchDeferral.defersAutoInstall(bundleID: "org.mozilla.firefox", deferToMDM: true, mdmPatchedBundleIDs: ids))
    }
}
