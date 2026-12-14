import AppKit
import Foundation
import GuardianInventory

/// Headless background loop: scan this Mac, look up latest versions, notify about new updates and
/// install any update the user hasn't applied within the grace period. It lives at app level so it
/// keeps running with the dashboard closed (the LaunchAgent starts the app at login).
@MainActor
final class AutoUpdateEngine: ObservableObject {
    static let shared = AutoUpdateEngine()

    @Published private(set) var lastRun: Date?
    @Published private(set) var inventory: InventorySnapshot?
    @Published private(set) var nextRun: Date?
    @Published private(set) var isRunning = false
    /// nil until checked. True when the root helper answers, so admin-owned apps can be updated.
    @Published private(set) var helperAvailable: Bool?

    /// Lets the dashboard share its latest scan so the menu bar panel never shows stale/empty data.
    func adopt(_ snapshot: InventorySnapshot) { inventory = snapshot }

    func refreshHelperStatus() {
        Task { helperAvailable = await PrivilegedHelperClient.isAvailable() }
    }
    private var task: Task<Void, Never>?

    func start() {
        guard task == nil else { return }
        // Re-check shortly after the Mac wakes from sleep.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                await self?.runCycle()
            }
        }
        task = Task { [weak self] in
            // At login (background launch) scan almost immediately; otherwise let the dashboard's first scan go first.
            let background = CommandLine.arguments.contains("--background")
            try? await Task.sleep(for: .seconds(background ? 5 : 20))
            while !Task.isCancelled {
                await self?.runCycle()
                let seconds = AutoUpdatePolicy.intervalHours * 3600
                self?.nextRun = Date().addingTimeInterval(seconds)
                try? await Task.sleep(for: .seconds(seconds))
            }
        }
    }

    func runCycle() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        refreshHelperStatus()
        let snapshot = await Task.detached(priority: .utility) { InventoryScanner().scan(includeUserApplications: UserDefaults.standard.bool(forKey: "IncludeUserApplications")) }.value
        inventory = snapshot
        await UpdateSyncController.shared.syncAndCheckForUpdates(inventory: snapshot)   // console policy + queued audit events
        let latest = LatestVersionController.shared
        await latest.check(snapshot.applications)
        lastRun = Date()
        await latest.processAutoInstalls(snapshot.applications)
        showPopupForNewUpdates(snapshot.applications)
    }

    /// Keys ("bundleID|version") already surfaced in a popup during this launch.
    private var announced = Set<String>()

    /// Pops up the update list the first time each pending update is seen after launch (so it
    /// appears right after login) and whenever a new update shows up later.
    private func showPopupForNewUpdates(_ apps: [DiscoveredApplication]) {
        let latest = LatestVersionController.shared
        var fresh = false
        for app in latest.availableUpdates(in: apps) {
            guard case .updateAvailable(let version, _) = latest.status(for: app) else { continue }
            if announced.insert("\(app.bundleID)|\(version)").inserted { fresh = true }
        }
        // No popup needed while the dashboard itself is open and showing the same information.
        let dashboardVisible = NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
        if fresh && !dashboardVisible { UpdatePopupController.shared.show() }
    }
}
