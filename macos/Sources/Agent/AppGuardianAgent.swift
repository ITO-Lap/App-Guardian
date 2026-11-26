import SwiftUI
import GuardianInventory

@main
struct AppGuardianAgent: App {
    var body: some Scene {
        WindowGroup("App Guardian", id: "dashboard") {
            GuardianDashboardWindow()
        }
        .defaultSize(width: 1220, height: 790)
        .defaultPosition(.center)

        MenuBarExtra("App Guardian", systemImage: "checkmark.shield.fill") {
            AgentMenuView()
        }
        .menuBarExtraStyle(.window)
    }
}

struct AgentMenuView: View {
    @Environment(\.openWindow) private var openWindow
    @State private var inventory: InventorySnapshot?
    @State private var isScanning = false
    @State private var includeUserApplications = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(GuardianPalette.pineHighlight, in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 2) {
                    Text("App Guardian").font(.system(size: 14, weight: .bold))
                    Text("MAC APPLICATIONS").font(.system(size: 8, weight: .bold)).tracking(0.8).foregroundStyle(.secondary)
                }
                Spacer()
                Circle().fill(isScanning ? .orange : .green).frame(width: 8, height: 8)
            }
            Button {
                openWindow(id: "dashboard")
            } label: {
                Label("Open dashboard", systemImage: "rectangle.on.rectangle")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .keyboardShortcut("o", modifiers: .command)

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Inventory").font(.system(size: 12, weight: .bold))
                    Spacer()
                    Text(inventory == nil ? "NOT SCANNED" : "LOCAL SNAPSHOT")
                        .font(.system(size: 8, weight: .bold)).tracking(0.5).foregroundStyle(GuardianPalette.pineHighlight)
                }
                if let inventory {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(inventory.applications.count)").font(.system(size: 28, weight: .bold, design: .rounded)).foregroundStyle(GuardianPalette.ink)
                        Text("apps discovered").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Text("\(inventory.device.hostname) · \(inventory.device.currentUserName)")
                        .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                    if !inventory.packageReceiptIdentifiers.isEmpty {
                        Label("\(inventory.packageReceiptIdentifiers.count) package receipts", systemImage: "shippingbox")
                            .font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                    if !inventory.warnings.isEmpty {
                        Label("Some sources could not be read", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 9)).foregroundStyle(.orange)
                            .help(inventory.warnings.joined(separator: "\n"))
                    }
                } else {
                    Text("Run a local scan to build this Mac’s inventory.")
                        .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.8), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.08), lineWidth: 1))

            Toggle("Include user Applications folders", isOn: $includeUserApplications)
                .font(.system(size: 10))
                .help("When enabled, scans /Users/*/Applications for installed app bundles. This can include applications installed in other users' home folders.")

            Button {
                isScanning = true
                let shouldIncludeUserApplications = includeUserApplications
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = InventoryScanner().scan(includeUserApplications: shouldIncludeUserApplications)
                    DispatchQueue.main.async { inventory = result; isScanning = false }
                }
            } label: {
                Label(isScanning ? "Scanning…" : "Scan this Mac", systemImage: isScanning ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(GuardianPalette.pineHighlight)
            .disabled(isScanning)
            .keyboardShortcut("r", modifiers: .command)

            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "lock.shield.fill").foregroundStyle(GuardianPalette.pineHighlight)
                Text("Read-only inventory. Updates remain controlled by your organization’s policy.")
                    .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)

            Button("Quit App Guardian") { NSApp.terminate(nil) }
                .font(.system(size: 9)).buttonStyle(.plain).foregroundStyle(.secondary)
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(15)
        .frame(width: 310)
        .background(GuardianPalette.canvas)
    }
}