import AppKit
import Foundation
import GuardianInstaller
import GuardianInventory
import GuardianShared

/// Per-app update status shown across the dashboard.
enum AppUpdateStatus: Equatable {
    case checking
    case upToDate(latest: String)
    case updateAvailable(latest: String, source: LatestVersionInfo.Source)
    case unknown
}

/// Looks up the latest published version of each installed app (App Store / vendor appcast) and
/// hands "Update" off to the App Store or the app's own updater. It never installs anything itself.
@MainActor
final class LatestVersionController: ObservableObject {
    static let shared = LatestVersionController()

    /// First time each (bundle ID, version) update was seen; drives the auto-install countdown.
    private static let firstSeenKey = "UpdateFirstSeen"
    private var firstSeen: [String: Date] = {
        (UserDefaults.standard.dictionary(forKey: firstSeenKey) as? [String: Date]) ?? [:]
    }()
    /// Bundle IDs whose catalog download turned out to be a different app; never offered again.
    private static let mismatchKey = "CatalogMismatchBundleIDs"
    private var mismatched: Set<String> = Set(UserDefaults.standard.stringArray(forKey: mismatchKey) ?? [])
    @Published private(set) var results: [String: LatestVersionInfo] = [:]   // keyed by app.id
    @Published private(set) var checked: Set<String> = []
    @Published private(set) var isChecking = false
    @Published private(set) var lastChecked: Date?

    func status(for app: DiscoveredApplication) -> AppUpdateStatus {
        if let info = results[app.id] {
            let installed = info.isBuildNumber ? app.bundleVersion : app.shortVersion
            var newer = LatestVersionLookup.isNewer(info.version, than: installed)
            // Catalog versions sometimes use the vendor's marketing scheme, not the bundle's. Only
            // call it newer if it also beats the build number, to avoid false "update available".
            if newer, info.source == .homebrewCask, LatestVersionLookup.numericParts(app.bundleVersion) != nil {
                newer = LatestVersionLookup.isNewer(info.version, than: app.bundleVersion)
            }
            return newer
                ? .updateAvailable(latest: info.version, source: info.source)
                : .upToDate(latest: info.version)
        }
        return checked.contains(app.id) || !isChecking ? .unknown : .checking
    }

    func info(for app: DiscoveredApplication) -> LatestVersionInfo? { results[app.id] }

    func availableUpdates(in apps: [DiscoveredApplication]) -> [DiscoveredApplication] {
        apps.filter { if case .updateAvailable = status(for: $0) { true } else { false } }
    }

    func check(_ apps: [DiscoveredApplication]) async {
        guard !isChecking else { return }
        isChecking = true
        checked = []
        defer { isChecking = false; lastChecked = Date(); recordFirstSeen(apps) }

        let ecUpdates = UpdateSyncController.shared.endpointCentralUpdates
        let inputs = apps.map { (id: $0.id, bundleID: $0.bundleID, path: $0.installPath) }
        let next_bundle = Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0.bundleID) })
        let next_path = Dictionary(uniqueKeysWithValues: inputs.map { ($0.id, $0.path) })
        var iterator = inputs.makeIterator()
        await withTaskGroup(of: (String, LatestVersionInfo?).self) { group in
            func addNext() -> Bool {
                guard let next = iterator.next() else { return false }
                group.addTask {
                    // Endpoint Central (approved by the console) wins over public channels when it has an update.
                if let ec = ecUpdates[next.bundleID] { return (next.id, ec) }
                return (next.id, await LatestVersionLookup.lookup(bundleID: next.bundleID, bundlePath: next.path))
                }
                return true
            }
            for _ in 0..<6 { if !addNext() { break } }   // bounded concurrency
            for await (id, info) in group {
                checked.insert(id)
                if var info, !(info.source == .homebrewCask && mismatched.contains(next_bundle[id] ?? "")) {
                    // Apps without a Developer ID signature can't have updates verified; don't
                    // offer a silent install that is certain to be refused.
                    if info.downloadURL != nil, UpdateInstallEngine.teamIdentifier(of: URL(fileURLWithPath: next_path[id] ?? "")) == nil {
                        info = LatestVersionInfo(version: info.version, source: info.source, isBuildNumber: info.isBuildNumber,
                                                 storeURL: info.storeURL, downloadURL: nil, edSignature: nil, expectedLength: nil,
                                                 sha256: nil, webURL: info.webURL)
                    }
                    results[id] = info
                }
                _ = addNext()
            }
        }
    }

    private func recordFirstSeen(_ apps: [DiscoveredApplication]) {
        var newlyDetected: [DiscoveredApplication] = []
        for app in apps {
            guard case .updateAvailable(let version, _) = status(for: app) else { continue }
            let key = "\(app.bundleID)|\(version)"
            if firstSeen[key] == nil {
                firstSeen[key] = Date(); newlyDetected.append(app)
                UpdateHistory.shared.record("detected", app: app.name, bundleID: app.bundleID, detail: "\(app.shortVersion) → \(version)")
            }
        }
        UserDefaults.standard.set(firstSeen, forKey: Self.firstSeenKey)
        if !newlyDetected.isEmpty {
            let names = newlyDetected.prefix(3).map(\.name).joined(separator: ", ")
            let grace = AutoUpdatePolicy.enabled ? " They install automatically in \(Int(AutoUpdatePolicy.graceHours)) h unless you update first." : ""
            GuardianNotifier.post(title: "\(newlyDetected.count) app update\(newlyDetected.count == 1 ? "" : "s") available", body: names + "." + grace)
        }
    }

    /// When this app's pending update will install by itself; nil when auto-update doesn't apply.
    func autoInstallDate(for app: DiscoveredApplication) -> Date? {
        guard AutoUpdatePolicy.enabled, !AutoUpdatePolicy.isExcluded(app.bundleID), canInstallSilently(app),
              !MDMPatchDeferral.defersAutoInstall(bundleID: app.bundleID),   // Intune / Endpoint Central patches this app
              ConsolePolicyStore.shared.allowsAutoInstall(app.bundleID),
              case .updateAvailable(let version, _) = status(for: app),
              let seen = firstSeen["\(app.bundleID)|\(version)"] else { return nil }
        let store = ConsolePolicyStore.shared
        var due = seen.addingTimeInterval(store.graceHours(for: app.bundleID, localHours: AutoUpdatePolicy.graceHours) * 3600)
        if let deadline = store.deadline(for: app.bundleID) { due = min(due, deadline) }   // admin deadline only shortens the wait
        return due
    }

    /// Installs, one at a time, every update whose grace period has elapsed. Apps that are running
    /// prompt the user first.
    func processAutoInstalls(_ apps: [DiscoveredApplication]) async {
        guard AutoUpdatePolicy.autoInstallAllowedNow else { return }   // maintenance window / on a call
        for app in apps {
            guard let due = autoInstallDate(for: app), due <= Date(), installs[app.id]?.isActive != true else { continue }
            if case .updateAvailable(let version, _) = status(for: app),
               !AutoUpdatePolicy.inRollout(bundleID: app.bundleID, version: version) { continue }
            if app.isRunningNow, !askToQuitAndUpdate(app) { continue }
            _ = await performInstall(app, event: "auto-install")
        }
    }

    @Published private(set) var installs: [String: InstallPhase] = [:]   // keyed by app.id

    /// Apps whose update can be installed silently (feed provides a zip/dmg archive).
    func canInstallSilently(_ app: DiscoveredApplication) -> Bool {
        !ConsolePolicyStore.shared.isUnapproved(app.bundleID) && results[app.id]?.downloadURL != nil
    }

    func installPhase(for app: DiscoveredApplication) -> InstallPhase? { installs[app.id] }

    /// Downloads, verifies and installs the update in place. Reports progress only; nothing is
    /// opened or launched. `onInstalled` runs after success so the caller can rescan.
    func install(_ app: DiscoveredApplication, onInstalled: @escaping @MainActor () -> Void) {
        guard results[app.id] != nil, installs[app.id]?.isActive != true else { return }
        Task { if await performInstall(app, event: "manual-install") { onInstalled() } }
    }

    /// Installs every silently installable update. All rows switch to "queued" immediately, then run
    /// one after another. Apps from the Mac App Store open the App Store's Updates page once.
    func installAll(_ apps: [DiscoveredApplication], onInstalled: @escaping @MainActor () -> Void) {
        let targets = apps.filter { canInstallSilently($0) && installs[$0.id]?.isActive != true }
        for app in targets { installs[app.id] = .downloading(0) }
        if apps.contains(where: { results[$0.id]?.source == .appStore }),
           let url = URL(string: "macappstore://showUpdatesPage") { NSWorkspace.shared.open(url) }
        guard !targets.isEmpty else { return }
        Task {
            var any = false
            for app in targets where await performInstall(app, event: "manual-install") { any = true }
            if any { onInstalled() }
        }
    }

    @discardableResult
    func performInstall(_ app: DiscoveredApplication, event: String) async -> Bool {
        guard let info = results[app.id] else { return false }
        guard !ConsolePolicyStore.shared.isUnapproved(app.bundleID) else {
            installs[app.id] = .failed("This app isn't approved by your organization.")
            return false
        }
        installs[app.id] = .downloading(0)
        await Self.closeIfRunning(app)
        let id = app.id
        do {
            let version = try await SilentUpdateInstaller.install(app: app, info: info) { [weak self] phase in
                self?.installs[id] = phase
            }
            installs[id] = .done(version: version)
            setPreviousVersion(app.shortVersion, for: app.bundleID)
            UpdateHistory.shared.record(event, app: app.name, bundleID: app.bundleID, detail: "\(app.shortVersion) → \(info.version)")
            if event == "auto-install" {
                GuardianNotifier.post(title: "\(app.name) was updated", body: "Installed version \(info.version) automatically.")
            }
            return true
        } catch {
            let message = error.localizedDescription
            if message.contains("archive doesn't contain this application"), info.source == .homebrewCask {
                // The catalog entry is a different product (e.g. another Figma channel): stop offering it.
                mismatched.insert(app.bundleID)
                UserDefaults.standard.set(Array(mismatched), forKey: Self.mismatchKey)
                results[id] = nil
                installs[id] = nil
                UpdateHistory.shared.record("skipped", app: app.name, bundleID: app.bundleID,
                                            detail: "The catalog's download is a different app, so no update is offered.")
                return false
            }
            installs[id] = .failed(message)
            if !message.contains("is running") && !message.contains("was opened") {
                UpdateHistory.shared.record("failed", app: app.name, bundleID: app.bundleID, detail: message)
            }
            return false
        }
    }

    private static let previousKey = "PreviousVersions"

    /// Version saved before the last update of this app, when a rollback is possible.
    func previousVersion(for app: DiscoveredApplication) -> String? {
        (UserDefaults.standard.dictionary(forKey: Self.previousKey) as? [String: String])?[app.bundleID]
    }

    private func setPreviousVersion(_ version: String?, for bundleID: String) {
        var map = (UserDefaults.standard.dictionary(forKey: Self.previousKey) as? [String: String]) ?? [:]
        map[bundleID] = version
        UserDefaults.standard.set(map, forKey: Self.previousKey)
    }

    /// Restores the version that was installed before the last update.
    func rollback(_ app: DiscoveredApplication, onDone: @escaping @MainActor () -> Void) {
        Task {
            await Self.closeIfRunning(app)
            do {
                let version = try await SilentUpdateInstaller.rollback(app: app)
                setPreviousVersion(nil, for: app.bundleID)
                installs[app.id] = nil
                UpdateHistory.shared.record("rollback", app: app.name, bundleID: app.bundleID, detail: "Restored version \(version)")
                onDone()
            } catch {
                installs[app.id] = .failed(error.localizedDescription)
                UpdateHistory.shared.record("failed", app: app.name, bundleID: app.bundleID, detail: "Rollback: \(error.localizedDescription)")
            }
        }
    }

    private static let snoozeKey = "UpdateSnoozeUntil"

    /// Auto-install never closes an app silently: the user chooses "Update now" or "Later" (4 h).
    private func askToQuitAndUpdate(_ app: DiscoveredApplication) -> Bool {
        var snoozed = (UserDefaults.standard.dictionary(forKey: Self.snoozeKey) as? [String: Date]) ?? [:]
        if let until = snoozed[app.bundleID], until > Date() { return false }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Update \(app.name)?"
        alert.informativeText = "A new version is ready. \(app.name) will be closed to install it. Save your work first."
        alert.addButton(withTitle: "Quit and update now")
        alert.addButton(withTitle: "Remind me in 4 hours")
        if alert.runModal() == .alertFirstButtonReturn { return true }
        snoozed[app.bundleID] = Date().addingTimeInterval(4 * 3600)
        UserDefaults.standard.set(snoozed, forKey: Self.snoozeKey)
        return false
    }

    /// Quits the app so it can be replaced: a normal quit request first (lets it save), then a force
    /// quit if it is still running after 10 seconds.
    private static func closeIfRunning(_ app: DiscoveredApplication) async {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID)
        guard !running.isEmpty else { return }
        running.forEach { $0.terminate() }
        let url = URL(fileURLWithPath: app.installPath)
        for _ in 0..<20 where !running.allSatisfy(\.isTerminated) { try? await Task.sleep(nanoseconds: 500_000_000) }
        running.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        for _ in 0..<10 where UpdateInstallEngine.isBundleRunning(at: url) { try? await Task.sleep(nanoseconds: 500_000_000) }
    }

    func openInAppStore(_ app: DiscoveredApplication) {
        if let url = results[app.id]?.storeURL { NSWorkspace.shared.open(url) }
    }

    /// For updates that can't be installed silently: the App Store page, else the vendor's site.
    func openExternalUpdate(_ app: DiscoveredApplication) {
        if let url = results[app.id].flatMap({ $0.storeURL ?? $0.webURL }) { NSWorkspace.shared.open(url) }
    }

    func externalUpdateLabel(_ app: DiscoveredApplication) -> String? {
        guard let info = results[app.id], info.downloadURL == nil else { return nil }
        return info.storeURL != nil ? "App Store" : info.webURL != nil ? "Website" : nil
    }
}

extension DiscoveredApplication {
    var isRunningNow: Bool { NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID } }
}
