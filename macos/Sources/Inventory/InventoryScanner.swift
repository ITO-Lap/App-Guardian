import Foundation
import IOKit
import Security

public enum InventoryInstallSource: String, Codable, Sendable {
    case applications
    case libraryApplicationSupport
    case userApplications
}

public struct DiscoveredApplication: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(bundleID)|\(installPath)" }
    public let name: String
    public let bundleID: String
    public let shortVersion: String
    public let bundleVersion: String
    public let installPath: String
    public let installSource: InventoryInstallSource
    public let teamID: String?
    public let modifiedAt: Date?
}

public struct DeviceIdentity: Codable, Equatable, Sendable {
    public let serialNumber: String?
    public let hostname: String
    public let currentUserName: String

    public static func current() -> DeviceIdentity {
        DeviceIdentity(
            serialNumber: DeviceIdentity.readSerialNumber(),
            hostname: ProcessInfo.processInfo.hostName,
            currentUserName: NSUserName()
        )
    }

    private static func readSerialNumber() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        guard let property = IORegistryEntryCreateCFProperty(
            service,
            "IOPlatformSerialNumber" as CFString,
            kCFAllocatorDefault,
            0
        ) else { return nil }
        let serialNumber = property.takeRetainedValue() as? String
        return serialNumber?.isEmpty == false ? serialNumber : nil
    }
}

public struct InventoryScanRoot {
    public let url: URL
    public let source: InventoryInstallSource

    public init(url: URL, source: InventoryInstallSource) {
        self.url = url
        self.source = source
    }
}

public struct InventorySnapshot: Codable, Equatable, Sendable {
    public let scannedAt: Date
    public let device: DeviceIdentity
    public let applications: [DiscoveredApplication]
    public let excludedAppleApplicationCount: Int
    public let packageReceiptIdentifiers: [String]
    public let warnings: [String]
}

public struct InventoryScanner {
    private let fileManager: FileManager
    private let roots: [InventoryScanRoot]
    private let receiptIdentifiersProvider: () throws -> [String]
    private let deviceIdentityProvider: () -> DeviceIdentity
    private let applePlatformSignaturePredicate: (URL) -> Bool

    public init(
        fileManager: FileManager = .default,
        roots: [InventoryScanRoot]? = nil,
        receiptIdentifiersProvider: (() throws -> [String])? = nil,
        deviceIdentityProvider: @escaping () -> DeviceIdentity = DeviceIdentity.current,
        applePlatformSignaturePredicate: ((URL) -> Bool)? = nil
    ) {
        self.fileManager = fileManager
        self.roots = roots ?? InventoryScanner.defaultRoots(fileManager: fileManager)
        self.receiptIdentifiersProvider = receiptIdentifiersProvider ?? { try PackageReceiptReader.readIdentifiers() }
        self.deviceIdentityProvider = deviceIdentityProvider
        self.applePlatformSignaturePredicate = applePlatformSignaturePredicate ?? InventoryScanner.isApplePlatformSigned
    }

    public func scan(includeUserApplications: Bool) -> InventorySnapshot {
        let activeRoots = roots.filter { includeUserApplications || $0.source != .userApplications }
        var applicationsByPath: [String: DiscoveredApplication] = [:]
        var excludedAppleApplicationCount = 0
        var warnings: [String] = []

        for root in activeRoots {
            guard fileManager.fileExists(atPath: root.url.path) else { continue }
            guard let enumerator = fileManager.enumerator(
                at: root.url,
                includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                errorHandler: { _, _ in true }
            ) else {
                warnings.append("Could not enumerate \(root.url.path)")
                continue
            }

            while let bundleURL = enumerator.nextObject() as? URL {
                guard bundleURL.pathExtension.lowercased() == "app" else { continue }
                enumerator.skipDescendants()
                guard !applePlatformSignaturePredicate(bundleURL) else {
                    excludedAppleApplicationCount += 1
                    continue
                }
                guard let application = readApplication(at: bundleURL, source: root.source) else { continue }
                applicationsByPath[application.installPath] = application
            }
        }

        let receiptIdentifiers: [String]
        do {
            receiptIdentifiers = try receiptIdentifiersProvider().sorted()
        } catch {
            receiptIdentifiers = []
            warnings.append("Package receipts could not be read: \(error.localizedDescription)")
        }

        let applications = applicationsByPath.values.sorted {
            let nameOrder = $0.name.localizedCaseInsensitiveCompare($1.name)
            if nameOrder != .orderedSame { return nameOrder == .orderedAscending }
            return $0.installPath.localizedCaseInsensitiveCompare($1.installPath) == .orderedAscending
        }

        return InventorySnapshot(
            scannedAt: Date(),
            device: deviceIdentityProvider(),
            applications: applications,
            excludedAppleApplicationCount: excludedAppleApplicationCount,
            packageReceiptIdentifiers: receiptIdentifiers,
            warnings: warnings
        )
    }

    private func readApplication(at url: URL, source: InventoryInstallSource) -> DiscoveredApplication? {
        guard let bundle = Bundle(url: url),
              let bundleID = bundle.bundleIdentifier,
              let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String else { return nil }

        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return DiscoveredApplication(
            name: name,
            bundleID: bundleID,
            shortVersion: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            bundleVersion: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            installPath: url.standardizedFileURL.path,
            installSource: source,
            teamID: signingTeamID(at: url),
            modifiedAt: values?.contentModificationDate
        )
    }

    private func signingTeamID(at url: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let values = information as? [String: Any] else { return nil }
        return values[kSecCodeInfoTeamIdentifier as String] as? String
    }

    public static func isApplePlatformSigned(at url: URL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode else { return false }

        var signingInformation: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInformation) == errSecSuccess,
              let information = signingInformation as? [String: Any] else { return false }
        let teamIdentifier = information[kSecCodeInfoTeamIdentifier as String] as? String
        guard shouldExcludeApplePlatformSignature(teamIdentifier: teamIdentifier, hasAppleAnchor: true) else { return false }

        var requirement: SecRequirement?
        guard SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }

        return SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess
    }

    public static func shouldExcludeApplePlatformSignature(teamIdentifier: String?, hasAppleAnchor: Bool) -> Bool {
        hasAppleAnchor && (teamIdentifier == nil || teamIdentifier?.isEmpty == true)
    }

    private static func defaultRoots(fileManager: FileManager) -> [InventoryScanRoot] {
        var roots = [
            InventoryScanRoot(url: URL(fileURLWithPath: "/Applications", isDirectory: true), source: .applications),
            InventoryScanRoot(url: URL(fileURLWithPath: "/Library/Application Support", isDirectory: true), source: .libraryApplicationSupport),
        ]

        let usersURL = URL(fileURLWithPath: "/Users", isDirectory: true)
        guard let users = try? fileManager.contentsOfDirectory(at: usersURL, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return roots
        }
        roots.append(contentsOf: users.map {
            InventoryScanRoot(url: $0.appendingPathComponent("Applications", isDirectory: true), source: .userApplications)
        })
        return roots
    }
}

enum PackageReceiptReader {
    static func readIdentifiers() throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        process.arguments = ["--pkgs"]

        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw PackageReceiptError.commandFailed(process.terminationStatus)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw PackageReceiptError.invalidOutput
        }

        return text.split(whereSeparator: \.isNewline).map(String.init)
    }
}

enum PackageReceiptError: LocalizedError {
    case commandFailed(Int32)
    case invalidOutput

    var errorDescription: String? {
        switch self {
        case .commandFailed(let code): "pkgutil exited with status \(code)"
        case .invalidOutput: "pkgutil output was not valid UTF-8"
        }
    }
}