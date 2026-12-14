import AppKit
import GuardianInventory
import GuardianShared
import SwiftUI

/// Floating "Updates available" window shown by the background agent so the user sees which apps
/// have updates without opening the dashboard.
@MainActor
final class UpdatePopupController {
    static let shared = UpdatePopupController()
    private var panel: NSPanel?

    func show() {
        if let panel { panel.orderFrontRegardless(); return }
        let host = NSHostingView(rootView: UpdatesPanelView(style: .popup(onClose: { [weak self] in self?.close() })))
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 470),
                            styleMask: [.titled, .closable, .fullSizeContentView, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "App Guardian"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: frame.maxX - 440, y: frame.maxY - 490))
        }
        self.panel = panel
        panel.orderFrontRegardless()
    }

    func close() {
        panel?.close()
        panel = nil
    }
}

enum UpdatesPanelStyle {
    case popup(onClose: () -> Void)
    case menu
}

/// Brings the dashboard window to the front, un-hiding it if the background agent had hidden it.
@MainActor
func openGuardianDashboard() {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    let windows = NSApp.guardianDashboardWindows
    if let window = windows.first {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}

extension NSApplication {
    /// The dashboard's own window(s). A hidden window reports `canBecomeMain == false`, so select by
    /// being a real titled window rather than by that flag; status-bar items and panels are excluded.
    @MainActor var guardianDashboardWindows: [NSWindow] {
        windows.filter { $0.styleMask.contains(.titled) && !($0 is NSPanel) && $0.title == "App Guardian" }
    }
}

/// One design for both the menu-bar panel and the login pop-up: status header, a list of apps
/// with updates (each with Update / App Store / Website), and clear actions.
struct UpdatesPanelView: View {
    let style: UpdatesPanelStyle
    @ObservedObject private var latest = LatestVersionController.shared
    @ObservedObject private var engine = AutoUpdateEngine.shared
    @EnvironmentObject private var ddmController: GuardianReminderController

    private var isMenu: Bool { if case .menu = style { true } else { false } }

    private var apps: [DiscoveredApplication] {
        (engine.inventory?.applications ?? []).filter { app in
            if case .updateAvailable = latest.status(for: app) { return true }
            return latest.installPhase(for: app).map { if case .done = $0 { false } else { true } } ?? false
        }
    }

    private var installable: [DiscoveredApplication] {
        apps.filter { latest.canInstallSilently($0) && latest.installPhase(for: $0)?.isActive != true }
    }

    private var appStoreApps: [DiscoveredApplication] { apps.filter { latest.results[$0.id]?.source == .appStore } }
    private var appStoreCount: Int { appStoreApps.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if apps.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: engine.isRunning || latest.isChecking ? "arrow.triangle.2.circlepath" : "checkmark.seal.fill")
                        .font(.system(size: 30)).foregroundStyle(engine.isRunning || latest.isChecking ? .blue : Color.green)
                    Text(engine.inventory == nil ? "Scanning this Mac…" : latest.isChecking ? "Checking for updates…" : "Every app we can check is up to date")
                        .font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                ScrollView {
                    VStack(spacing: 6) { ForEach(apps) { row($0) } }
                }
                .frame(maxHeight: isMenu ? 250 : .infinity)
            }
            if isMenu, let reminder = ddmController.reminder {
                Label("macOS \(reminder.requiredVersion) · \(reminder.remainingTime())", systemImage: "desktopcomputer")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.orange)
            }
            actions
        }
        .padding(16)
        .frame(width: isMenu ? 360 : 420, height: isMenu ? nil : 470)
        .background(GuardianPalette.canvas)
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: apps.isEmpty ? "checkmark.shield.fill" : "arrow.down.circle.fill")
                .font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(apps.isEmpty ? GuardianPalette.pineHighlight : Color.orange, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(apps.isEmpty ? "You're up to date" : "\(apps.count) update\(apps.count == 1 ? "" : "s") available")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            if engine.isRunning || latest.isChecking { ProgressView().controlSize(.small) }
        }
    }

    private var subtitle: String {
        let checked = engine.lastRun.map { "Checked \($0.formatted(.relative(presentation: .named)))" } ?? "Not checked yet"
        let total = engine.inventory.map { "\($0.applications.count) apps" } ?? ""
        let auto = AutoUpdatePolicy.enabled ? "auto-installs after \(Int(AutoUpdatePolicy.graceHours)) h" : "auto-install off"
        return [checked, total, auto].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var actions: some View {
        VStack(spacing: 8) {
            if !installable.isEmpty || appStoreCount > 0 {
                Button { latest.installAll(installable + appStoreApps) { Task { await engine.runCycle() } } } label: {
                    Label("Update all (\(installable.count + appStoreCount))", systemImage: "arrow.down.circle.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).tint(GuardianPalette.pineHighlight).controlSize(.large)
            }
            Button { openGuardianDashboard(); if case .popup(let close) = style { close() } } label: {
                Label("Open App Guardian", systemImage: "macwindow").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).tint(installable.isEmpty && appStoreCount == 0 ? GuardianPalette.pineHighlight : Color.gray.opacity(0.55))
            .controlSize(.large)
            Button { Task { await engine.runCycle() } } label: {
                Label(engine.isRunning ? "Scanning…" : "Scan now", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
            }
            .disabled(engine.isRunning)
            if case .popup(let close) = style {
                Button("Remind me later", action: close).buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                HStack {
                    Toggle("Include user Applications folders", isOn: Binding(
                        get: { UserDefaults.standard.bool(forKey: "IncludeUserApplications") },
                        set: { UserDefaults.standard.set($0, forKey: "IncludeUserApplications") }))
                        .font(.system(size: 9)).toggleStyle(.checkbox)
                    Spacer()
                    Text("Runs in the background").font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ app: DiscoveredApplication) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.installPath)).resizable().frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                if case .updateAvailable(let version, let source) = latest.status(for: app) {
                    Text("\(app.shortVersion) → \(version)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    Text(source.label).font(.system(size: 8)).foregroundStyle(.tertiary)
                }
                if let due = latest.autoInstallDate(for: app) {
                    Text(due <= Date() ? "Installs automatically at the next check" : "Auto-installs \(due.formatted(.relative(presentation: .named)))")
                        .font(.system(size: 8, weight: .medium)).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 6)
            control(app)
        }
        .padding(10)
        .background(Color.white.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(GuardianPalette.ink.opacity(0.07), lineWidth: 1))
    }

    @ViewBuilder
    private func control(_ app: DiscoveredApplication) -> some View {
        switch latest.installPhase(for: app) {
        case .downloading(let f)?:
            progress("Downloading \(Int(f * 100))%", value: f)
        case .verifying?: progress("Verifying…", value: nil)
        case .installing?: progress("Installing…", value: nil)
        case .done(let v)?: Label(v, systemImage: "checkmark.circle.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(.green)
        case .failed(let message)?:
            Button("Retry") { latest.install(app) { Task { await engine.runCycle() } } }.tint(.red).help(message)
        case nil:
            if latest.canInstallSilently(app) {
                Button("Update") { latest.install(app) { Task { await engine.runCycle() } } }
                    .buttonStyle(.borderedProminent).tint(GuardianPalette.pineHighlight)
            } else if let label = latest.externalUpdateLabel(app) {
                Button { latest.openExternalUpdate(app) } label: {
                    Label(label, systemImage: label == "App Store" ? "bag" : "safari")
                }
            }
        }
    }

    private func progress(_ label: String, value: Double?) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(label).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            if let value { ProgressView(value: value).frame(width: 84) } else { ProgressView().progressViewStyle(.linear).frame(width: 84) }
        }
    }
}
