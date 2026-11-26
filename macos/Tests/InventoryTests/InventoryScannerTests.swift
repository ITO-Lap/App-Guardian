import Foundation
import XCTest
@testable import GuardianInventory

final class InventoryScannerTests: XCTestCase {
    func testDiscoversNestedBundlesAndPreservesInventoryMetadata() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: temporaryRoot) }

        let applicationsRoot = temporaryRoot.appendingPathComponent("Applications", isDirectory: true)
        let nestedBundle = applicationsRoot.appendingPathComponent("Vendor/Example.app", isDirectory: true)
        try createApplicationBundle(at: nestedBundle, name: "Example", bundleID: "com.example.product", version: "2.4.1")

        let expectedDevice = DeviceIdentity(serialNumber: "C02EXAMPLE", hostname: "mac-01.example.test", currentUserName: "alex")
        let scanner = InventoryScanner(
            fileManager: fileManager,
            roots: [InventoryScanRoot(url: applicationsRoot, source: .applications)],
            receiptIdentifiersProvider: { ["com.example.receipt"] },
            deviceIdentityProvider: { expectedDevice }
        )

        let snapshot = scanner.scan(includeUserApplications: false)

        XCTAssertEqual(snapshot.device, expectedDevice)
        XCTAssertEqual(snapshot.packageReceiptIdentifiers, ["com.example.receipt"])
        XCTAssertTrue(snapshot.warnings.isEmpty)
        XCTAssertEqual(snapshot.applications.count, 1)
        XCTAssertEqual(snapshot.applications.first?.name, "Example")
        XCTAssertEqual(snapshot.applications.first?.bundleID, "com.example.product")
        XCTAssertEqual(snapshot.applications.first?.shortVersion, "2.4.1")
        XCTAssertEqual(snapshot.applications.first?.bundleVersion, "20401")
        XCTAssertEqual(snapshot.applications.first?.installSource, .applications)
        XCTAssertEqual(snapshot.applications.first?.installPath, nestedBundle.standardizedFileURL.path)
        XCTAssertEqual(snapshot.excludedAppleApplicationCount, 0)
    }

    func testAppleOwnedApplicationIsExcludedBeforeInventory() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: temporaryRoot) }

        let appleBundle = temporaryRoot.appendingPathComponent("AppleDefault.app")
        let vendorBundle = temporaryRoot.appendingPathComponent("Vendor.app")
        try createApplicationBundle(at: appleBundle, name: "Apple Default", bundleID: "com.apple.default", version: "1.0")
        try createApplicationBundle(at: vendorBundle, name: "Vendor App", bundleID: "com.vendor.app", version: "2.0")

        let scanner = InventoryScanner(
            fileManager: fileManager,
            roots: [InventoryScanRoot(url: temporaryRoot, source: .applications)],
            receiptIdentifiersProvider: { [] },
            deviceIdentityProvider: { DeviceIdentity(serialNumber: nil, hostname: "test-host", currentUserName: "test-user") },
            applePlatformSignaturePredicate: { $0.lastPathComponent == "AppleDefault.app" }
        )

        let snapshot = scanner.scan(includeUserApplications: false)
        XCTAssertEqual(snapshot.applications.map(\.bundleID), ["com.vendor.app"])
        XCTAssertEqual(snapshot.excludedAppleApplicationCount, 1)
    }

    func testAppleSignatureFilterDoesNotExcludeDeveloperIDAppsAnchoredByApple() {
        XCTAssertTrue(InventoryScanner.shouldExcludeApplePlatformSignature(teamIdentifier: nil, hasAppleAnchor: true))
        XCTAssertFalse(InventoryScanner.shouldExcludeApplePlatformSignature(teamIdentifier: "EQHXZ8M8AV", hasAppleAnchor: true))
        XCTAssertFalse(InventoryScanner.shouldExcludeApplePlatformSignature(teamIdentifier: nil, hasAppleAnchor: false))
    }

    func testUserApplicationRootsRequireExplicitOptIn() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: temporaryRoot) }

        let systemRoot = temporaryRoot.appendingPathComponent("SystemApplications", isDirectory: true)
        let userRoot = temporaryRoot.appendingPathComponent("Users/alex/Applications", isDirectory: true)
        try createApplicationBundle(at: systemRoot.appendingPathComponent("System.app"), name: "System App", bundleID: "com.example.system", version: "1.0")
        try createApplicationBundle(at: userRoot.appendingPathComponent("Personal.app"), name: "Personal App", bundleID: "com.example.personal", version: "1.0")

        let scanner = InventoryScanner(
            fileManager: fileManager,
            roots: [
                InventoryScanRoot(url: systemRoot, source: .applications),
                InventoryScanRoot(url: userRoot, source: .userApplications),
            ],
            receiptIdentifiersProvider: { [] },
            deviceIdentityProvider: { DeviceIdentity(serialNumber: nil, hostname: "test-host", currentUserName: "test-user") }
        )

        XCTAssertEqual(scanner.scan(includeUserApplications: false).applications.map(\.bundleID), ["com.example.system"])
        XCTAssertEqual(scanner.scan(includeUserApplications: true).applications.map(\.bundleID), ["com.example.personal", "com.example.system"])
    }

    func testReceiptReadFailureBecomesWarningWithoutDiscardingApplications() throws {
        let fileManager = FileManager.default
        let temporaryRoot = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fileManager.removeItem(at: temporaryRoot) }
        try createApplicationBundle(at: temporaryRoot.appendingPathComponent("Available.app"), name: "Available", bundleID: "com.example.available", version: "1.0")

        let scanner = InventoryScanner(
            fileManager: fileManager,
            roots: [InventoryScanRoot(url: temporaryRoot, source: .applications)],
            receiptIdentifiersProvider: { throw TestError.receiptAccessDenied },
            deviceIdentityProvider: { DeviceIdentity(serialNumber: nil, hostname: "test-host", currentUserName: "test-user") }
        )

        let snapshot = scanner.scan(includeUserApplications: false)
        XCTAssertEqual(snapshot.applications.count, 1)
        XCTAssertTrue(snapshot.packageReceiptIdentifiers.isEmpty)
        XCTAssertEqual(snapshot.warnings.count, 1)
        XCTAssertTrue(snapshot.warnings[0].contains("Package receipts could not be read"))
    }

    func testUpdateEligibilityRequiresAllValidationAndDeviceGates() {
        let evidence = candidateEvidence()
        XCTAssertEqual(UpdateEligibilityEvaluator.evaluate(evidence), UpdateEligibility(eligible: true, blockedReasons: []))
    }

    func testUpdateEligibilityFailsClosedForUnapprovedOrUnvalidatedCandidate() {
        let evidence = candidateEvidence(
            appPolicyApproved: false,
            sourcePolicyApproved: false,
            developerSignatureValid: false,
            teamIDAllowed: false,
            notarizationValid: false,
            digestValid: false,
            maintenanceWindowOpen: false,
            onACPower: false,
            batteryPercent: 15,
            freeBytes: 100,
            appIsActive: true,
            gracefulQuitAllowed: false
        )

        let decision = UpdateEligibilityEvaluator.evaluate(evidence)
        XCTAssertFalse(decision.eligible)
        XCTAssertGreaterThanOrEqual(decision.blockedReasons.count, 9)
    }

    func testUpdateEligibilityRejectsEqualOlderAndUnparseableVersions() {
        XCTAssertFalse(UpdateEligibilityEvaluator.evaluate(candidateEvidence(targetVersion: "4.7.9")).eligible)
        XCTAssertFalse(UpdateEligibilityEvaluator.evaluate(candidateEvidence(targetVersion: "4.8.0")).eligible)
        XCTAssertFalse(UpdateEligibilityEvaluator.evaluate(candidateEvidence(targetVersion: "latest")).eligible)
    }

    private func candidateEvidence(
        targetVersion: String = "4.8.1",
        appPolicyApproved: Bool = true,
        sourcePolicyApproved: Bool = true,
        developerSignatureValid: Bool = true,
        teamIDAllowed: Bool = true,
        notarizationValid: Bool = true,
        digestValid: Bool = true,
        maintenanceWindowOpen: Bool = true,
        onACPower: Bool = true,
        batteryPercent: Int = 80,
        freeBytes: Int64 = 10_000,
        appIsActive: Bool = false,
        gracefulQuitAllowed: Bool = false
    ) -> UpdateCandidateEvidence {
        UpdateCandidateEvidence(
            bundleID: "com.example.app",
            installedVersion: "4.8.0",
            targetVersion: targetVersion,
            source: .signedVendorPackage,
            sourcePolicyApproved: sourcePolicyApproved,
            appPolicyApproved: appPolicyApproved,
            silentInstallAllowed: true,
            bundleIDMatches: true,
            developerSignatureValid: developerSignatureValid,
            teamIDAllowed: teamIDAllowed,
            notarizationValid: notarizationValid,
            digestRequired: true,
            digestValid: digestValid,
            packageSignatureValid: true,
            maintenanceWindowOpen: maintenanceWindowOpen,
            onACPower: onACPower,
            batteryPercent: batteryPercent,
            minimumBatteryPercent: 50,
            freeBytes: freeBytes,
            requiredFreeBytes: 1_000,
            appIsActive: appIsActive,
            gracefulQuitAllowed: gracefulQuitAllowed
        )
    }

    private func createApplicationBundle(at url: URL, name: String, bundleID: String, version: String) throws {
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info: [String: String] = [
            "CFBundleName": name,
            "CFBundleIdentifier": bundleID,
            "CFBundleShortVersionString": version,
            "CFBundleVersion": "20401",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
    }

    private enum TestError: Error {
        case receiptAccessDenied
    }
}