import Foundation
import OSLog

/// Reads the local macOS DDM persistence state used by the operating system.
/// This is an internal implementation detail of macOS, kept isolated for testability and
/// compatibility review across macOS releases.
///
/// Derived from DDM Update Companion (MIT), Copyright (c) 2026 Brooks Person.
public enum GuardianOperatingSystemFetchResult: Sendable {
    case success(GuardianOperatingSystemReminder?)
    case failure(String)
    case missingStateFile
}

public struct GuardianOperatingSystemReminder: Identifiable, Equatable, Sendable {
    public var id: String { identifier }
    public let identifier: String
    public let requiredVersion: String
    public let requiredBuild: String?
    public let deadline: Date

    public init(identifier: String? = nil, requiredVersion: String, requiredBuild: String?, deadline: Date) {
        self.identifier = identifier ?? "guardian-os:\(requiredVersion):\(requiredBuild ?? ""):\(deadline.timeIntervalSinceReferenceDate)"
        self.requiredVersion = requiredVersion
        self.requiredBuild = requiredBuild
        self.deadline = deadline
    }

    public func remainingTime(at date: Date = .now) -> String {
        let seconds = deadline.timeIntervalSince(date)
        guard seconds > 0 else { return "Deadline reached" }
        if seconds >= 86400 {
            let days = Int(ceil(seconds / 86400))
            return "\(days) day\(days == 1 ? "" : "s") remaining"
        }
        if seconds >= 3600 {
            let hours = Int(ceil(seconds / 3600))
            return "\(hours) hour\(hours == 1 ? "" : "s") remaining"
        }
        let minutes = max(1, Int(ceil(seconds / 60)))
        return "\(minutes) minute\(minutes == 1 ? "" : "s") remaining"
    }
}

public enum GuardianOperatingSystemUpdateParser {
    public struct Target: Sendable, Equatable {
        public let version: String
        public let build: String?
        public let deadline: Date

        public init(version: String, build: String?, deadline: Date) {
            self.version = version
            self.build = build
            self.deadline = deadline
        }
    }

    public static func target(
        in data: Data,
        currentVersion: String,
        currentBuild: String? = nil,
        now: Date = .now,
        timeZone: TimeZone = .current
    ) throws -> Target? {
        let root = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard root is [String: Any] || root is [Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }

        var candidates: [Target] = []
        collect(root, timeZone: timeZone, into: &candidates)
        candidates = candidates.filter { target in
            let comparison = normalizedVersion(target.version).compare(normalizedVersion(currentVersion), options: .numeric)
            if comparison == .orderedDescending { return true }
            guard comparison == .orderedSame, let build = target.build, let currentBuild else { return false }
            return build.compare(currentBuild, options: .numeric) == .orderedDescending
        }

        let upcoming = candidates.filter { $0.deadline >= now }
        if !upcoming.isEmpty {
            return upcoming.sorted(by: precedes).first
        }
        return candidates.sorted(by: precedes).last
    }

    private static func precedes(_ lhs: Target, _ rhs: Target) -> Bool {
        if lhs.deadline != rhs.deadline { return lhs.deadline < rhs.deadline }
        if lhs.version != rhs.version {
            return lhs.version.compare(rhs.version, options: .numeric) == .orderedAscending
        }
        return (lhs.build ?? "") < (rhs.build ?? "")
    }

    private static func collect(_ object: Any, timeZone: TimeZone, into targets: inout [Target]) {
        if let dictionary = object as? [String: Any] {
            if let version = dictionary["TargetOSVersion"] as? String,
               validVersion(version),
               let rawDate = dictionary["TargetLocalDateTime"] as? String,
               let date = deadline(rawDate, timeZone: timeZone) {
                let build = (dictionary["TargetBuildVersion"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                targets.append(Target(
                    version: version,
                    build: build?.isEmpty == false ? build : nil,
                    deadline: date
                ))
            }
            for key in dictionary.keys.sorted() where key != "invalidDeclarations" {
                if let value = dictionary[key] { collect(value, timeZone: timeZone, into: &targets) }
            }
        } else if let array = object as? [Any] {
            for value in array { collect(value, timeZone: timeZone, into: &targets) }
        }
    }

    private static func normalizedVersion(_ version: String) -> String {
        var parts = version.split(separator: ".").map { Int($0) ?? 0 }
        while parts.count < 3 { parts.append(0) }
        return parts.map(String.init).joined(separator: ".")
    }

    private static func validVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return (2...3).contains(parts.count) && parts.allSatisfy {
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } && Int($0) != nil
        }
    }

    private static func deadline(_ value: String, timeZone: TimeZone) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.isLenient = false
        if let date = formatter.date(from: value), formatter.string(from: date) == value { return date }

        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: value) { return date }
        iso.formatOptions.insert(.withFractionalSeconds)
        return iso.date(from: value)
    }
}

public struct GuardianOperatingSystemUpdateProvider: Sendable {
    public static let stateURL = URL(fileURLWithPath: "/var/db/softwareupdate/SoftwareUpdateDDMStatePersistence.plist")
    private let fileURL: URL

    public init(fileURL: URL = GuardianOperatingSystemUpdateProvider.stateURL) {
        self.fileURL = fileURL
    }

    public func fetchUpdate() async -> GuardianOperatingSystemFetchResult {
        let fileURL = fileURL
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let currentVersion = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"

        let result: Result<GuardianOperatingSystemUpdateParser.Target?, Error> = await Task.detached(priority: .utility) {
            do {
                let data = try Data(contentsOf: fileURL)
                let systemData = try? Data(contentsOf: URL(fileURLWithPath: "/System/Library/CoreServices/SystemVersion.plist"))
                let system = systemData.flatMap {
                    try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any]
                }
                return .success(try GuardianOperatingSystemUpdateParser.target(
                    in: data,
                    currentVersion: currentVersion,
                    currentBuild: system?["ProductBuildVersion"] as? String
                ))
            } catch {
                let logger = Logger(subsystem: "com.appguardian.DDM", category: "state")
                let cocoaError = error as NSError
                if cocoaError.domain != NSCocoaErrorDomain || cocoaError.code != NSFileReadNoSuchFileError {
                    logger.error("Unable to read DDM state: \(error.localizedDescription, privacy: .public)")
                }
                return .failure(error)
            }
        }.value

        switch result {
        case .success(let target):
            guard let target else { return .success(nil) }
            return .success(GuardianOperatingSystemReminder(
                requiredVersion: "macOS \(target.version)",
                requiredBuild: target.build,
                deadline: target.deadline
            ))
        case .failure(let error):
            let cocoaError = error as NSError
            if cocoaError.domain == NSCocoaErrorDomain && cocoaError.code == NSFileReadNoSuchFileError {
                return .missingStateFile
            }
            return .failure(error.localizedDescription)
        }
    }
}
