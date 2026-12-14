import CoreAudio
import Foundation
@preconcurrency import UserNotifications

/// Auto-update policy. Values come from UserDefaults, so an MDM configuration profile (managed
/// preferences for the app's bundle ID domain) overrides local choices; `isForced` reports that.
enum AutoUpdatePolicy {
    static let enabledKey = "AutoUpdateEnabled"
    static let graceHoursKey = "AutoUpdateGraceHours"
    static let intervalHoursKey = "CheckIntervalHours"
    static let excludedKey = "ExcludedBundleIDs"

    private static var defaults: UserDefaults { .standard }

    static var enabled: Bool { defaults.object(forKey: enabledKey) as? Bool ?? true }
    /// Hours a newly detected update waits for the user to click Update before it installs itself.
    static var graceHours: Double { max(0, defaults.object(forKey: graceHoursKey) as? Double ?? 72) }
    static var intervalHours: Double { min(24, max(1, defaults.object(forKey: intervalHoursKey) as? Double ?? 6)) }
    static var excludedBundleIDs: Set<String> { Set(defaults.stringArray(forKey: excludedKey) ?? []) }

    static let windowEnabledKey = "MaintenanceWindowEnabled"
    static let windowStartKey = "MaintenanceStartHour"
    static let windowEndKey = "MaintenanceEndHour"
    static let skipCallsKey = "SkipInstallsDuringCalls"

    /// Whether an automatic install may start right now: inside the optional maintenance window and
    /// (by default) not while a microphone is in use, which usually means a call or recording.
    static var autoInstallAllowedNow: Bool {
        if defaults.object(forKey: windowEnabledKey) as? Bool ?? false {
            let start = defaults.object(forKey: windowStartKey) as? Int ?? 18
            let end = defaults.object(forKey: windowEndKey) as? Int ?? 8
            let hour = Calendar.current.component(.hour, from: Date())
            let inside = start <= end ? (hour >= start && hour < end) : (hour >= start || hour < end)
            if !inside { return false }
        }
        if defaults.object(forKey: skipCallsKey) as? Bool ?? true, isMicrophoneInUse() { return false }
        return true
    }

    private static func isMicrophoneInUse() -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    /// Staged rollout: an MDM-set percentage (0-100, default 100) of Macs that may auto-install a given
    /// version. Each Mac gets a stable bucket per app version, so raising the number widens the rollout
    /// without reshuffling who is already in it. Manual installs are never held back.
    static let rolloutKey = "RolloutPercent"
    static var rolloutPercent: Int { min(100, max(0, defaults.object(forKey: rolloutKey) as? Int ?? 100)) }

    static func inRollout(bundleID: String, version: String) -> Bool {
        let percent = rolloutPercent
        if percent >= 100 { return true }
        if percent <= 0 { return false }
        let deviceKey = "RolloutDeviceID"
        let device = defaults.string(forKey: deviceKey) ?? { let id = UUID().uuidString; defaults.set(id, forKey: deviceKey); return id }()
        var hash: UInt64 = 5381   // djb2: stable across launches, unlike Swift's seeded hashValue
        for byte in "\(device)|\(bundleID)|\(version)".utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return Int(hash % 100) < percent
    }

    static func isForced(_ key: String) -> Bool { defaults.objectIsForced(forKey: key) }

    static func setExcluded(_ bundleID: String, _ excluded: Bool) {
        guard !isForced(excludedKey) else { return }
        var set = excludedBundleIDs
        if excluded { set.insert(bundleID) } else { set.remove(bundleID) }
        defaults.set(Array(set).sorted(), forKey: excludedKey)
    }

    static func isExcluded(_ bundleID: String) -> Bool { excludedBundleIDs.contains(bundleID) }
}

// MARK: - Local audit/history

struct UpdateHistoryEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    let date: Date
    let event: String        // detected | auto-install | manual-install | installed | failed
    let appName: String
    let bundleID: String
    let detail: String
}

/// Append-only local activity log (JSON lines) so every detection and install is attributable.
@MainActor
final class UpdateHistory: ObservableObject {
    static let shared = UpdateHistory()
    @Published private(set) var entries: [UpdateHistoryEntry] = []

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AppGuardian", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("update-history.jsonl")
    }()

    private init() {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
            entries = text.split(separator: "\n").compactMap { try? decoder.decode(UpdateHistoryEntry.self, from: Data($0.utf8)) }.suffix(500).reversed()
        }
    }

    func record(_ event: String, app: String, bundleID: String, detail: String) {
        let entry = UpdateHistoryEntry(date: Date(), event: event, appName: app, bundleID: bundleID, detail: detail)
        entries.insert(entry, at: 0)
        ConsolePolicyStore.shared.enqueue(ConsoleEvent(event: event, bundleId: bundleID, appName: app, detail: String(detail.prefix(1000)), occurredAt: entry.date))
        Task { await UpdateSyncController.shared.flushEvents() }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        guard var line = try? encoder.encode(entry) else { return }
        line.append(0x0A)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd(); try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: fileURL, options: .atomic)
        }
    }
}

// MARK: - Notifications

enum GuardianNotifier {
    static func post(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title; content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}
