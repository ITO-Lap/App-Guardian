import SwiftUI
import GuardianInventory



/// With `--background` (the LaunchAgent) the app starts as a menu-bar-only agent with no window;
/// the auto-update engine keeps running and the dashboard opens on demand.
final class AgentAppDelegate: NSObject, NSApplicationDelegate {
    private var keepRunning: NSObjectProtocol?

    /// Closing the dashboard (or any window) must never end the agent.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The agent is a long-running background service: opt out of macOS automatic/sudden
        // termination and App Nap so scans and auto-installs keep running while idle.
        ProcessInfo.processInfo.disableAutomaticTermination("App Guardian background agent")
        ProcessInfo.processInfo.disableSuddenTermination()
        keepRunning = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .automaticTerminationDisabled],
            reason: "Scheduled update checks and installs")
        guard CommandLine.arguments.contains("--background") else { return }
        NSApp.setActivationPolicy(.accessory)
        // Hide (don't close) the dashboard so it can be shown again later.
        for delay in [0.0, 1.0] {   // SwiftUI may create its window a moment after launch
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard NSApp.activationPolicy() == .accessory else { return }   // the user already opened it
                NSApp.guardianDashboardWindows.forEach { $0.orderOut(nil) }
            }
        }
        // Once the user closes the dashboard, drop back to a Dock-less background agent.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if !NSApp.guardianDashboardWindows.contains(where: { $0.isVisible }) {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    /// Clicking the app in Finder/Dock/Launchpad while the agent runs must show the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openGuardianDashboard() }
        return !flag ? false : true
    }
}

/// Makes the dashboard's close button (and Cmd-W) hide the window instead of destroying it, so it
/// can always be shown again from the Dock, Finder or the menu-bar panel. SwiftUI otherwise
/// releases a closed window and nothing would recreate it while the agent keeps running.
private final class HideOnCloseDelegate: NSObject, NSWindowDelegate {
    weak var original: NSWindowDelegate?

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }
    override func forwardingTarget(for aSelector: Selector!) -> Any? { original?.responds(to: aSelector) == true ? original : nil }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        if CommandLine.arguments.contains("--background") { NSApp.setActivationPolicy(.accessory) }
        return false
    }
}

private struct HideOnCloseInstaller: NSViewRepresentable {
    final class Holder { var delegate: HideOnCloseDelegate? }
    let holder = Holder()

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window, !(window.delegate is HideOnCloseDelegate) else { return }
            let proxy = HideOnCloseDelegate()
            proxy.original = window.delegate
            holder.delegate = proxy   // keep alive: NSWindow.delegate is weak
            window.delegate = proxy
            objc_setAssociatedObject(window, "AppGuardianHideOnClose", proxy, .OBJC_ASSOCIATION_RETAIN)
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@main
struct AppGuardianAgent: App {
    @NSApplicationDelegateAdaptor(AgentAppDelegate.self) private var appDelegate
    @StateObject private var ddmController = GuardianReminderController()

    init() {
        ddmController.start()
        Task { @MainActor in AutoUpdateEngine.shared.start() }
    }

    var body: some Scene {
        WindowGroup("App Guardian", id: "dashboard") {
            GuardianDashboardWindow()
                .environmentObject(ddmController)
                .background(HideOnCloseInstaller())
        }
        .defaultSize(width: 1220, height: 790)
        .defaultPosition(.center)

        MenuBarExtra("App Guardian", systemImage: "checkmark.shield.fill") {
            AgentMenuView()
                .environmentObject(ddmController)
        }
        .menuBarExtraStyle(.window)
    }
}

struct AgentMenuView: View {
    var body: some View { UpdatesPanelView(style: .menu) }
}
