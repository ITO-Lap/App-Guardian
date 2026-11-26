import Foundation
import XCTest
@testable import GuardianInventory

final class UpdateCandidateAssessorTests: XCTestCase {
    private func makeApp(bundleID: String, version: String, path: String) -> DiscoveredApplication {
        DiscoveredApplication(
            name: bundleID,
            bundleID: bundleID,
            shortVersion: version,
            bundleVersion: version,
            installPath: path,
            installSource: .applications,
            teamID: "ABCDE12345",
            modifiedAt: nil
        )
    }

    private func makeCandidate(
        bundleID: String = "com.vendor.app",
        installedVersion: String = "1.0.0",
        targetVersion: String = "2.0.0",
        digestRequired: Bool = false,
        maintenanceWindowCount: Int = 0,
        minimumBatteryPercent: Int = 50,
        minimumFreeBytes: Int64 = 0
    ) -> RemoteUpdateCandidate {
        RemoteUpdateCandidate(
            applicationId: "app-1",
            availableUpdateId: "update-1",
            bundleId: bundleID,
            installedVersion: installedVersion,
            targetVersion: targetVersion,
            source: .vendorAPI,
            sourcePolicyApproved: true,
            appPolicyApproved: true,
            silentInstallAllowed: true,
            allowGracefulQuit: true,
            minimumBatteryPercent: minimumBatteryPercent,
            minimumFreeBytes: minimumFreeBytes,
            maintenanceWindowCount: maintenanceWindowCount,
            expectedTeamIds: ["ABCDE12345"],
            digestRequired: digestRequired,
            artifactDigestSha256: digestRequired ? "deadbeef" : nil
        )
    }

    func testFullyValidatedCandidateWithNoDigestRequirementIsEligible() {
        let app = makeApp(bundleID: "com.vendor.app", version: "1.0.0", path: "/Applications/Vendor.app")
        let candidate = makeCandidate()
        let readiness = DeviceReadiness(onACPower: true, batteryPercent: 100, freeBytes: 10_000_000_000)

        let results = UpdateCandidateAssessor.assess(
            candidates: [candidate],
            installedApplications: [app],
            readiness: readiness,
            isApplicationActive: { _ in false },
            signatureVerifier: { _, _ in DeveloperSignatureAssessment(signatureValid: true, teamIDAllowed: true, notarizationValid: true) }
        )

        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].eligibility.eligible, "expected eligible, got reasons: \(results[0].eligibility.blockedReasons)")
    }

    func testDigestRequiredCandidateFailsClosedBecauseNoArtifactHasBeenStaged() {
        let app = makeApp(bundleID: "com.vendor.app", version: "1.0.0", path: "/Applications/Vendor.app")
        let candidate = makeCandidate(digestRequired: true)
        let readiness = DeviceReadiness(onACPower: true, batteryPercent: 100, freeBytes: 10_000_000_000)

        let results = UpdateCandidateAssessor.assess(
            candidates: [candidate],
            installedApplications: [app],
            readiness: readiness,
            isApplicationActive: { _ in false },
            signatureVerifier: { _, _ in DeveloperSignatureAssessment(signatureValid: true, teamIDAllowed: true, notarizationValid: true) }
        )

        XCTAssertFalse(results[0].eligibility.eligible)
        XCTAssertTrue(results[0].eligibility.blockedReasons.contains("Trusted-source SHA-256 validation failed"))
    }

    func testUnconfiguredMaintenanceWindowFailsClosedRatherThanGuessingItIsOpen() {
        let app = makeApp(bundleID: "com.vendor.app", version: "1.0.0", path: "/Applications/Vendor.app")
        let candidate = makeCandidate(maintenanceWindowCount: 2)
        let readiness = DeviceReadiness(onACPower: true, batteryPercent: 100, freeBytes: 10_000_000_000)

        let results = UpdateCandidateAssessor.assess(
            candidates: [candidate],
            installedApplications: [app],
            readiness: readiness,
            isApplicationActive: { _ in false },
            signatureVerifier: { _, _ in DeveloperSignatureAssessment(signatureValid: true, teamIDAllowed: true, notarizationValid: true) }
        )

        XCTAssertFalse(results[0].eligibility.eligible)
        XCTAssertTrue(results[0].eligibility.blockedReasons.contains("Maintenance window is closed"))
    }

    func testCandidateNoLongerInLocalInventoryIsReportedIneligibleRatherThanCrashing() {
        let candidate = makeCandidate(bundleID: "com.vendor.uninstalled")
        let readiness = DeviceReadiness(onACPower: true, batteryPercent: 100, freeBytes: 10_000_000_000)

        let results = UpdateCandidateAssessor.assess(
            candidates: [candidate],
            installedApplications: [],
            readiness: readiness,
            isApplicationActive: { _ in false },
            signatureVerifier: { _, _ in DeveloperSignatureAssessment(signatureValid: true, teamIDAllowed: true, notarizationValid: true) }
        )

        XCTAssertFalse(results[0].eligibility.eligible)
        XCTAssertEqual(results[0].eligibility.blockedReasons, ["Application is no longer present in the local inventory"])
    }

    func testActiveApplicationWithoutGracefulQuitBlocksEligibility() {
        let app = makeApp(bundleID: "com.vendor.app", version: "1.0.0", path: "/Applications/Vendor.app")
        var candidate = makeCandidate()
        candidate = RemoteUpdateCandidate(
            applicationId: candidate.applicationId, availableUpdateId: candidate.availableUpdateId, bundleId: candidate.bundleId,
            installedVersion: candidate.installedVersion, targetVersion: candidate.targetVersion, source: candidate.source,
            sourcePolicyApproved: candidate.sourcePolicyApproved, appPolicyApproved: candidate.appPolicyApproved,
            silentInstallAllowed: candidate.silentInstallAllowed, allowGracefulQuit: false,
            minimumBatteryPercent: candidate.minimumBatteryPercent, minimumFreeBytes: candidate.minimumFreeBytes,
            maintenanceWindowCount: candidate.maintenanceWindowCount, expectedTeamIds: candidate.expectedTeamIds,
            digestRequired: candidate.digestRequired, artifactDigestSha256: candidate.artifactDigestSha256
        )
        let readiness = DeviceReadiness(onACPower: true, batteryPercent: 100, freeBytes: 10_000_000_000)

        let results = UpdateCandidateAssessor.assess(
            candidates: [candidate],
            installedApplications: [app],
            readiness: readiness,
            isApplicationActive: { _ in true },
            signatureVerifier: { _, _ in DeveloperSignatureAssessment(signatureValid: true, teamIDAllowed: true, notarizationValid: true) }
        )

        XCTAssertFalse(results[0].eligibility.eligible)
        XCTAssertTrue(results[0].eligibility.blockedReasons.contains("Application is active and graceful quit is not permitted"))
    }
}
