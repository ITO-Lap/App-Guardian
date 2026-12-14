import AppKit
import Darwin
import GuardianInventory
import GuardianShared
import SwiftUI

private enum GuardianPage: String {
    case overview = "Overview"
    case myApps = "My Apps"
    case updates = "Updates"
    case automation = "Automation"
    case activity = "Activity"
    case systemInfo = "System Info"
    case settings = "Settings"

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2.fill"
        case .myApps: "app.grid"
        case .updates: "arrow.down.circle"
        case .automation: "calendar.badge.clock"
        case .activity: "clock.arrow.circlepath"
        case .systemInfo: "desktopcomputer"
        case .settings: "gearshape"
        }
    }
}

enum GuardianPalette {
    static let pine = Color(red: 0.075, green: 0.16, blue: 0.145)
    static let pineHighlight = Color(red: 0.13, green: 0.31, blue: 0.26)
    static let leaf = Color(red: 0.39, green: 0.72, blue: 0.48)
    static let canvas = Color(red: 0.955, green: 0.967, blue: 0.953)
    static let ink = Color(red: 0.12, green: 0.19, blue: 0.16)
}

struct GuardianDashboardWindow: View {
    @State private var inventory: InventorySnapshot?
    @State private var scanState: ScanState = .notStarted
    @State private var selectedPage: GuardianPage = .overview
    @State private var searchText = ""
    @State private var includeUserApplications = false
    @State private var selectedApplication: DiscoveredApplication?
    @State private var applicationPendingUninstall: DiscoveredApplication?
    @State private var isShowingUninstallConfirmation = false
    @State private var uninstallError: String?
    @ObservedObject private var syncController = UpdateSyncController.shared
    @ObservedObject private var consolePolicy = ConsolePolicyStore.shared
    @ObservedObject private var latest = LatestVersionController.shared
    @ObservedObject private var history = UpdateHistory.shared
    @ObservedObject private var engine = AutoUpdateEngine.shared
    @AppStorage(AutoUpdatePolicy.enabledKey) private var autoUpdateEnabled = true
    @AppStorage(AutoUpdatePolicy.graceHoursKey) private var graceHours = 72.0
    @AppStorage(AutoUpdatePolicy.windowEnabledKey) private var windowEnabled = false
    @AppStorage(AutoUpdatePolicy.windowStartKey) private var windowStart = 18
    @AppStorage(AutoUpdatePolicy.windowEndKey) private var windowEnd = 8
    @AppStorage(AutoUpdatePolicy.skipCallsKey) private var skipCalls = true
    @AppStorage(AutoUpdatePolicy.intervalHoursKey) private var intervalHours = 6.0
    @State private var appFilter: AppFilter = .all
    @State private var hoveredAppID: String?
    @State private var updateNotice: String?
    @State private var openCard: AutomationCard?
    @State private var hoveredCard: AutomationCard?
    @EnvironmentObject private var ddmController: GuardianReminderController

    private var filteredApplications: [DiscoveredApplication] {
        let search = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = (inventory?.applications ?? []).filter {
            search.isEmpty
                || $0.name.localizedCaseInsensitiveContains(search)
                || $0.bundleID.localizedCaseInsensitiveContains(search)
                || $0.installPath.localizedCaseInsensitiveContains(search)
        }
        let filtered = matches.filter { app in
            if appFilter == .unapproved { return consolePolicy.isUnapproved(app.bundleID) }
            return switch (appFilter, latest.status(for: app)) {
            case (.all, _): true
            case (.updates, .updateAvailable): true
            case (.current, .upToDate): true
            default: false
            }
        }
        // Apps with updates float to the top so they are the first thing seen.
        return filtered.enumerated().sorted { lhs, rhs in
            let l = hasUpdate(lhs.element), r = hasUpdate(rhs.element)
            return l != r ? l : lhs.offset < rhs.offset
        }.map(\.element)
    }

    private func hasUpdate(_ app: DiscoveredApplication) -> Bool {
        if case .updateAvailable = latest.status(for: app) { return true }
        return false
    }

    private var availableUpdates: [DiscoveredApplication] {
        let apps = inventory?.applications ?? []
        // Keep apps that are mid-install (or just failed) visible so progress doesn't vanish.
        return apps.filter { app in
            if case .updateAvailable = latest.status(for: app) { return true }
            return latest.installPhase(for: app).map { if case .done = $0 { false } else { true } } ?? false
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(spacing: 0) {
                topBar
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if selectedPage == .overview {
                            overview
                        } else if selectedPage == .myApps {
                            applicationsPage
                        } else if selectedPage == .updates {
                            updatesPage
                        } else if selectedPage == .activity {
                            activityPage
                        } else if selectedPage == .systemInfo {
                            systemInformationPage
                        } else if selectedPage == .settings {
                            settingsPage
                        } else {
                            automationPage
                        }
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                footer
            }
        }
        .frame(minWidth: 940, minHeight: 650)
        .background(GuardianPalette.canvas)
        .task { syncController.refreshEnrollmentStatus() }
        .task { if inventory == nil && scanState == .notStarted { startScan() } }
        .task {
            // Re-check vendor channels every 6 hours while the window is open.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6 * 3600))
                if let apps = inventory?.applications { await latest.check(apps) }
            }
        }
        .sheet(item: Binding(
            get: {
                ddmController.canShowReminder() ? ddmController.reminder : nil
            },
            set: { _ in }
        )) { reminder in
            GuardianUpdateReminderView(controller: ddmController, reminder: reminder)
        }
        .sheet(item: Binding(
            get: { ddmController.previewReminder },
            set: { _ in ddmController.dismissPreview() }
        )) { reminder in
            GuardianUpdateReminderView(controller: ddmController, reminder: reminder)
        }
        .sheet(item: $selectedApplication) { app in ApplicationDetailSheet(application: app, latest: latest) }
        .confirmationDialog(
            "Move \(applicationPendingUninstall?.name ?? "application") to Trash?",
            isPresented: $isShowingUninstallConfirmation,
            titleVisibility: .visible
        ) {
            Button("Move to Trash", role: .destructive) {
                if let app = applicationPendingUninstall { moveApplicationToTrash(app) }
            }
            Button("Cancel", role: .cancel) { applicationPendingUninstall = nil }
        } message: {
            Text("Only the application bundle is moved. Support files and preferences remain on this Mac.")
        }
        .alert("Could not move application to Trash", isPresented: Binding(
            get: { uninstallError != nil },
            set: { if !$0 { uninstallError = nil } }
        )) {
            Button("OK") { uninstallError = nil }
        } message: {
            Text(uninstallError ?? "The application could not be moved.")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 21, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(GuardianPalette.leaf, in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 2) {
                    Text("App Guardian").font(.system(size: 14, weight: .bold))
                    Text("MAC APPLICATIONS").font(.system(size: 8, weight: .bold)).tracking(1).foregroundStyle(.white.opacity(0.56))
                }.foregroundStyle(.white)
            }
            .padding(.horizontal, 17).padding(.top, 21).padding(.bottom, 25)

            Text("WORKSPACE").font(.system(size: 9, weight: .bold)).tracking(1.2)
                .foregroundStyle(.white.opacity(0.44)).padding(.horizontal, 19).padding(.bottom, 8)

            ForEach([GuardianPage.overview, .myApps, .updates, .automation, .activity, .systemInfo, .settings], id: \.self) { page in
                Button { selectedPage = page } label: {
                    HStack(spacing: 11) {
                        Image(systemName: page.symbol).frame(width: 18)
                        Text(page.rawValue)
                        Spacer()
                        if page == .myApps, let inventory {
                            Text("\(inventory.applications.count)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.68))
                        }
                    }
                    .font(.system(size: 12, weight: selectedPage == page ? .semibold : .medium))
                    .foregroundStyle(selectedPage == page ? .white : .white.opacity(0.68))
                    .padding(.horizontal, 11).frame(height: 38)
                    .background {
                        if selectedPage == page {
                            RoundedRectangle(cornerRadius: 7).fill(GuardianPalette.pineHighlight)
                            RoundedRectangle(cornerRadius: 1).fill(GuardianPalette.leaf)
                                .frame(width: 3).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.horizontal, 9)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityAddTraits(selectedPage == page ? .isSelected : [])
                .guardianPointingCursor()
            }

            Spacer(minLength: 20)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image(systemName: "lock.shield.fill").foregroundStyle(Color.green.opacity(0.9))
                    Text(autoUpdateEnabled ? "AUTO-UPDATE ON" : "AUTO-UPDATE OFF").font(.system(size: 9, weight: .bold)).tracking(0.5)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }.foregroundStyle(.white.opacity(0.9))
                Text(autoUpdateEnabled ? "Pending updates install automatically after \(Int(graceHours)) h." : "Updates install only when you click Update.").font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 11).padding(.bottom, 15)

            Button {
                selectedPage = .settings
            } label: {
                HStack(spacing: 9) {
                    Circle().fill(Color(red: 0.73, green: 0.63, blue: 0.51)).frame(width: 28, height: 28)
                        .overlay(Text(initials(for: NSUserName())).font(.system(size: 9, weight: .bold)).foregroundStyle(.white))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(NSFullUserName()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                        Text("Local session · Settings").font(.system(size: 8)).foregroundStyle(.white.opacity(0.52))
                    }
                    Spacer()
                    Image(systemName: "gearshape").foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 15).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1) }
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .guardianPointingCursor()
        }
        .frame(width: 222)
        .background(GuardianPalette.pine)
    }

    private var topBar: some View {
        HStack(spacing: 13) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search apps, bundle IDs, or paths…", text: $searchText)
                    .textFieldStyle(.plain).font(.system(size: 11)).accessibilityLabel("Search installed applications")
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(Color.white.opacity(0.82), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(GuardianPalette.ink.opacity(0.09), lineWidth: 1))

            HStack(spacing: 6) {
                Circle().fill(scanState == .scanning ? Color.orange : inventory == nil ? Color.gray : Color.green).frame(width: 7, height: 7)
                Text(scanState.label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())

            Button(action: startScan) {
                Label(scanState == .scanning ? "Scanning…" : "Scan now", systemImage: "arrow.clockwise")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderedProminent).tint(GuardianPalette.pineHighlight)
            .disabled(scanState == .scanning).keyboardShortcut("r", modifiers: .command)
            .guardianPointingCursor()
            Image(systemName: "bell").font(.system(size: 13)).foregroundStyle(.secondary)
                .frame(width: 31, height: 31).background(Color(nsColor: .controlBackgroundColor), in: Circle())
                .help("Notifications are not connected")
            Text(initials(for: NSUserName()))
                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                .frame(width: 29, height: 29).background(Color(red: 0.42, green: 0.52, blue: 0.61), in: Circle())
                .help(NSUserName())
        }
        .padding(.horizontal, 20).frame(height: 58)
        .background(GuardianPalette.canvas.opacity(0.96))
        .overlay(alignment: .bottom) { Rectangle().fill(GuardianPalette.ink.opacity(0.09)).frame(height: 1) }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    eyebrow("DEVICE INVENTORY")
                    Text("Mac application overview").font(.system(size: 27, weight: .bold, design: .rounded)).foregroundStyle(GuardianPalette.ink)
                    Text("A clear view of what is installed, what is trusted, and what needs attention.").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(inventory?.scannedAt.formatted(date: .abbreviated, time: .shortened) ?? "Not scanned")
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
            }
            GeometryReader { geometry in
                let usableWidth = max(0, geometry.size.width - 36)
                HStack(spacing: 12) {
                    postureCard.frame(width: usableWidth * 0.40)
                    DashboardMetric(title: "Apps scanned", value: inventory.map { "\($0.applications.count)" } ?? "—", detail: "Local bundle inventory", symbol: "square.grid.2x2.fill", tint: .blue)
                        .frame(width: usableWidth * 0.20)
                    Button { selectedPage = .updates } label: {
                        DashboardMetric(
                            title: "Updates available",
                            value: latest.isChecking && latest.lastChecked == nil ? "…" : inventory == nil ? "—" : "\(availableUpdates.count)",
                            detail: latest.isChecking ? "Checking vendor channels…" : availableUpdates.isEmpty ? "Everything checked is current" : "Click to review and update",
                            symbol: "arrow.down.to.line", tint: availableUpdates.isEmpty ? .green : .orange)
                    }
                    .buttonStyle(.plain).guardianPointingCursor().help("Open Updates")
                    .frame(width: usableWidth * 0.20)
                    DashboardMetric(title: "Critical risks", value: "—", detail: "Risk feed not connected", symbol: "shield.lefthalf.filled", tint: .red)
                        .frame(width: usableWidth * 0.20)
                }
            }
            .frame(height: 126)
            HStack(alignment: .top, spacing: 11) {
                applicationPanel.frame(maxWidth: .infinity)
                advisoryPanel.frame(width: 278)
            }
            recentScanPanel
        }
    }

    private var postureCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                ZStack {
                    Circle().stroke(Color.green.opacity(0.17), lineWidth: 10)
                    Circle().trim(from: 0, to: inventory == nil ? 0.08 : 1)
                        .stroke(Color.green, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: inventory == nil ? "hourglass" : "checkmark")
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(Color.green)
                }
                .frame(width: 66, height: 66)
                VStack(alignment: .leading, spacing: 6) {
                    Text("LOCAL INVENTORY")
                        .font(.system(size: 8, weight: .bold)).tracking(0.8).foregroundStyle(Color.green)
                    Text(inventory.map { "\($0.applications.count) apps discovered" } ?? "Waiting for first scan")
                        .font(.system(size: 15, weight: .bold, design: .rounded)).foregroundStyle(Color(red: 0.10, green: 0.40, blue: 0.27))
                        .lineLimit(1).minimumScaleFactor(0.82)
                    Text("Update eligibility is evaluated after portal sync; installation still requires a deployed privileged helper.")
                        .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.88, green: 0.95, blue: 0.87), Color.white.opacity(0.95)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(GuardianPalette.leaf.opacity(0.24), lineWidth: 1))
    }

    private var applicationPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    eyebrow("APPLICATION INVENTORY")
                    Text(selectedPage == .myApps ? "All discovered apps" : "Discovered apps").font(.system(size: 14, weight: .bold, design: .rounded))
                    Text(latest.isChecking ? "Checking latest versions…" : "Latest versions from the App Store, vendor update feeds and the Homebrew cask catalog · apps in none of them show “Unknown”")
                        .font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button("View all") { selectedPage = .myApps }.buttonStyle(.plain).font(.system(size: 9, weight: .semibold)).foregroundStyle(.blue)
                    .guardianPointingCursor()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)

            HStack(spacing: 6) {
                ForEach(AppFilter.allCases.filter { $0 != .unapproved || consolePolicy.isGoverned }, id: \.self) { option in
                    Button { appFilter = option } label: {
                        Text(option.title + (option == .updates ? " (\(availableUpdates.count))" : option == .unapproved ? " (\(inventory?.applications.filter { consolePolicy.isUnapproved($0.bundleID) }.count ?? 0))" : ""))
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .foregroundStyle(appFilter == option ? Color.white : GuardianPalette.ink.opacity(0.75))
                            .background(appFilter == option ? GuardianPalette.pineHighlight : Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain).guardianPointingCursor()
                }
                Spacer()
                if let updateNotice {
                    Text(updateNotice).font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 8)

            HStack(spacing: 8) {
                Text("APP").font(.system(size: 7, weight: .bold)).tracking(0.5).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    tableHeader("INSTALLED", width: 76)
                    tableHeader("LATEST", width: 72)
                    tableHeader("UPDATE", width: 69)
                    tableHeader("ACTION", width: 96)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 13).frame(height: 29).background(Color.primary.opacity(0.035))

            if scanState == .scanning {
                emptyMessage("Scanning this Mac", detail: "Reading app metadata and package receipts.", symbol: "arrow.triangle.2.circlepath", height: 188)
            } else if filteredApplications.isEmpty {
                emptyMessage(inventory == nil ? "No scan results yet" : "No applications found", detail: inventory == nil ? "Run a local scan to populate this inventory." : searchText.isEmpty ? "No bundles were found in the scanned locations." : "Try a different search term.", symbol: "app.dashed", height: 188)
            } else {
                ForEach(Array(filteredApplications.prefix(selectedPage == .myApps ? filteredApplications.count : 5))) { app in
                    applicationRow(app)
                }
                if selectedPage != .myApps && filteredApplications.count > 5 {
                    Button("Show all \(filteredApplications.count) discovered apps") { selectedPage = .myApps }
                        .font(.system(size: 9, weight: .semibold)).buttonStyle(.plain).foregroundStyle(.blue)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .guardianPointingCursor()
                }
            }
        }
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    private var advisoryPanel: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.blue)
                Text("Update Assistant").font(.system(size: 13, weight: .bold, design: .rounded))
            }
            HStack(spacing: 9) {
                Image(systemName: "info.circle.fill").foregroundStyle(Color.blue)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Recommendations unavailable").font(.system(size: 10, weight: .semibold))
                    Text("No trusted release notes or vulnerability feed is connected.")
                        .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.blue.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            if let apps = inventory?.applications.prefix(3), !apps.isEmpty {
                ForEach(Array(apps)) { app in
                    HStack(spacing: 8) {
                        NativeApplicationIcon(bundlePath: app.installPath, size: 27)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.system(size: 9, weight: .semibold)).lineLimit(1)
                            Text("Vendor release details unavailable").font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.vertical, 5)
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 1) }
                }
            } else {
                advisoryLine("Run a scan to view installed apps.", symbol: "app.dashed")
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 9)).foregroundStyle(GuardianPalette.ink.opacity(0.82))
        .padding(12).frame(height: 235, alignment: .topLeading)
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }

    private var devicePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            eyebrow("DEVICE DETAILS")
            Text("This Mac").font(.system(size: 12, weight: .bold, design: .rounded))
            detailLine("Hostname", inventory?.device.hostname ?? ProcessInfo.processInfo.hostName)
            detailLine("Serial", inventory?.device.serialNumber ?? "Not available")
            detailLine("Signed-in user", inventory?.device.currentUserName ?? NSUserName())
            detailLine("User Applications", includeUserApplications ? "Included" : "Not scanned")
        }
        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }

    private var recentScanPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    eyebrow("LOCAL SCAN EVENTS")
                    Text("Recent Activity").font(.system(size: 14, weight: .bold, design: .rounded))
                }
                Spacer()
                if let inventory {
                    Text(inventory.scannedAt.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 8, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: 0) {
                scanTimelineStep(number: 1, title: "Scan complete", detail: inventory.map { "\($0.applications.count) app bundles found" } ?? "No scan recorded")
                Rectangle().fill(inventory == nil ? Color.gray.opacity(0.22) : Color.blue.opacity(0.72)).frame(height: 2).frame(maxWidth: .infinity).padding(.top, 15)
                scanTimelineStep(number: 2, title: "Bundle metadata", detail: inventory.map { "\($0.applications.count) bundle records" } ?? "Waiting for scan")
                Rectangle().fill(inventory == nil ? Color.gray.opacity(0.22) : Color.blue.opacity(0.72)).frame(height: 2).frame(maxWidth: .infinity).padding(.top, 15)
                scanTimelineStep(number: 3, title: "Receipts enumerated", detail: inventory.map { "\($0.packageReceiptIdentifiers.count) package IDs" } ?? "Waiting for scan")
            }
            if let warning = inventory?.warnings.first {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 8)).foregroundStyle(.orange).lineLimit(1)
            }
        }
        .padding(11).frame(maxWidth: .infinity, minHeight: 105, alignment: .topLeading)
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }

    private var applicationsPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                eyebrow("LOCAL DEVICE INVENTORY")
                Text("My Apps").font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Installed app bundles, approved catalog targets, and local removal options.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            applicationPanel
        }
    }

    private var updatesPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                eyebrow("UPDATE ASSISTANT")
                Text("Updates").font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Newer versions are detected from vendor update feeds. Update downloads, verifies (signature, notarization, same developer) and installs in the background; only progress is shown. App Store apps must be updated in the App Store.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            availableUpdatesPanel
            portalStatusBanner
            updateCandidatesPanel
        }
    }

    private var systemInformationPage: some View {
        let system = AgentSystemInformation.current
        let device = inventory?.device ?? DeviceIdentity.current()

        return VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 5) {
                eyebrow("DEVICE PROFILE")
                Text("System Info").font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Hardware, operating system, storage, and local inventory details for this Mac.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .top), GridItem(.flexible(), alignment: .top)], alignment: .leading, spacing: 12) {
                systemInformationSection("Device", symbol: "desktopcomputer", rows: [
                    ("Model", system.model),
                    ("Serial number", device.serialNumber ?? "Not available"),
                    ("Hostname", device.hostname),
                    ("Signed-in user", device.currentUserName),
                ])
                systemInformationSection("Operating system", symbol: "apple.logo", rows: [
                    ("macOS", ProcessInfo.processInfo.operatingSystemVersionString),
                    ("Kernel", system.kernelVersion),
                    ("Architecture", system.architecture),
                    ("Agent version", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Development build"),
                ])
                systemInformationSection("Hardware", symbol: "cpu", rows: [
                    ("Processor", system.processor),
                    ("Logical processors", "\(ProcessInfo.processInfo.processorCount)"),
                    ("Memory", system.memory),
                    ("Uptime", system.uptime),
                ])
                systemInformationSection("Storage and power", symbol: "internaldrive", rows: [
                    ("Startup volume", system.volumeName),
                    ("Available storage", system.availableStorage),
                    ("Total storage", system.totalStorage),
                    ("Power", system.powerStatus),
                ])
                systemInformationSection("Inventory", symbol: "square.grid.2x2", rows: [
                    ("Applications found", inventory.map { "\($0.applications.count)" } ?? "Not scanned"),
                    ("Package receipts", inventory.map { "\($0.packageReceiptIdentifiers.count)" } ?? "Not scanned"),
                    ("Apple apps excluded", inventory.map { "\($0.excludedAppleApplicationCount)" } ?? "Not scanned"),
                    ("Last scan", inventory?.scannedAt.formatted(date: .abbreviated, time: .shortened) ?? "Not scanned"),
                ])
            }
            if let warnings = inventory?.warnings, !warnings.isEmpty {
                Label("Some inventory information is incomplete: \(warnings.joined(separator: "; "))", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 9)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func systemInformationSection(_ title: String, symbol: String, rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: symbol).font(.system(size: 12, weight: .bold)).foregroundStyle(GuardianPalette.ink)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.0).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Text(row.1).fontWeight(.medium).multilineTextAlignment(.trailing).textSelection(.enabled)
                }
                .font(.system(size: 9))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }

    private var portalStatusBanner: some View {
        let (symbol, tint, title, detail): (String, Color, String, String) = {
            switch syncController.portalStatus {
            case .notEnrolled:
                return ("lock.slash", .orange, "Device not enrolled", "No device credential is provisioned at \(DeviceCredentialStore.defaultLocation.path). Portal sync requires an enrollment credential from the deployment tooling.")
            case .syncing:
                return ("arrow.triangle.2.circlepath", .blue, "Syncing inventory…", "Sending this scan to the App Guardian API.")
            case .failed(let message):
                return ("exclamationmark.triangle.fill", .red, "Portal sync failed", message)
            case .synced(let deviceId, let count):
                return ("checkmark.circle.fill", .green, "Synced to portal", "Device \(deviceId) · \(count) applications recorded")
            }
        }()
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 11, weight: .semibold))
                Text(detail).font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }

    private var updateCandidatesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch syncController.updateCheckStatus {
            case .idle:
                emptyMessage("No update check yet", detail: "Runs automatically after a scan syncs to the portal.", symbol: "arrow.down.circle", height: 160)
            case .checking:
                emptyMessage("Checking for updates", detail: "Fetching server-evaluated candidates for this device.", symbol: "arrow.triangle.2.circlepath", height: 160)
            case .failed(let message):
                emptyMessage("Update check failed", detail: message, symbol: "exclamationmark.triangle.fill", height: 160)
            case .completed(let candidates) where candidates.isEmpty:
                emptyMessage("No update candidates", detail: "Every approved, source-enabled application on this device is already current.", symbol: "checkmark.circle", height: 160)
            case .completed(let candidates):
                ForEach(candidates) { assessed in
                    updateCandidateRow(assessed)
                }
            }
        }
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }

    private func updateCandidateRow(_ assessed: AssessedUpdateCandidate) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(assessed.candidate.bundleId).font(.system(size: 10, weight: .semibold, design: .monospaced))
                    Text("\(assessed.candidate.installedVersion) → \(assessed.candidate.targetVersion)").font(.system(size: 9)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(assessed.eligibility.eligible ? "Eligible" : "Not eligible")
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(assessed.eligibility.eligible ? Color.green : Color.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background((assessed.eligibility.eligible ? Color.green : Color.gray).opacity(0.12), in: Capsule())
            }
            if !assessed.eligibility.blockedReasons.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(assessed.eligibility.blockedReasons, id: \.self) { reason in
                        Text("· \(reason)").font(.system(size: 8)).foregroundStyle(.secondary)
                    }
                }
            } else if assessed.eligibility.eligible {
                Text("Eligible per policy and local device state. Installation still requires a deployed, security-reviewed privileged helper.")
                    .font(.system(size: 8)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 10)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.055)).frame(height: 1) }
    }

    private var activityPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                eyebrow("AUDIT TRAIL")
                Text("Activity").font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Every detected update and every install, automatic or manual, is recorded on this Mac.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 0) {
                if history.entries.isEmpty {
                    emptyMessage("No activity yet", detail: "Detected updates and installs will appear here.", symbol: "clock.arrow.circlepath", height: 160)
                } else {
                    ForEach(history.entries.prefix(200)) { entry in
                        let (symbol, tint): (String, Color) = switch entry.event {
                        case "failed": ("exclamationmark.triangle.fill", .red)
                        case "detected": ("sparkle.magnifyingglass", .orange)
                        case "auto-install": ("clock.badge.checkmark.fill", .green)
                        case "skipped": ("arrow.uturn.right.circle.fill", .gray)
                        case "rollback": ("arrow.uturn.backward.circle.fill", .blue)
                        default: ("checkmark.circle.fill", .green)
                        }
                        activityLine(symbol: symbol, tint: tint,
                                     title: "\(entry.appName) · \(entry.event.replacingOccurrences(of: "-", with: " "))",
                                     detail: "\(entry.detail) · \(entry.date.formatted(date: .abbreviated, time: .shortened))")
                            .padding(.horizontal, 13).padding(.vertical, 6)
                    }
                }
            }
            .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
        }
    }

    private var autoUpdatePanel: some View {
        let managed = AutoUpdatePolicy.isForced(AutoUpdatePolicy.enabledKey) || AutoUpdatePolicy.isForced(AutoUpdatePolicy.graceHoursKey)
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Automatic updates").font(.system(size: 13, weight: .bold, design: .rounded))
                if managed {
                    Label("Managed by your organization", systemImage: "building.2.fill")
                        .font(.system(size: 8, weight: .bold)).foregroundStyle(.blue)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Color.blue.opacity(0.1), in: Capsule())
                }
            }
            Toggle("Install updates automatically if I haven't updated them myself", isOn: $autoUpdateEnabled)
                .font(.system(size: 11)).disabled(AutoUpdatePolicy.isForced(AutoUpdatePolicy.enabledKey)).guardianPointingCursor()
            Stepper(value: $graceHours, in: 0...720, step: 12) {
                Text("Wait \(Int(graceHours)) hours after an update is detected before installing it")
                    .font(.system(size: 11))
            }
            .disabled(!autoUpdateEnabled || AutoUpdatePolicy.isForced(AutoUpdatePolicy.graceHoursKey))
            Toggle("Only install automatically between set hours", isOn: $windowEnabled)
                .font(.system(size: 11)).disabled(!autoUpdateEnabled || AutoUpdatePolicy.isForced(AutoUpdatePolicy.windowEnabledKey))
            if windowEnabled {
                HStack(spacing: 14) {
                    Stepper("From \(windowStart):00", value: $windowStart, in: 0...23).font(.system(size: 11))
                    Stepper("Until \(windowEnd):00", value: $windowEnd, in: 0...23).font(.system(size: 11))
                }
            }
            Toggle("Don't install while my microphone is in use (calls, recordings)", isOn: $skipCalls)
                .font(.system(size: 11)).disabled(!autoUpdateEnabled || AutoUpdatePolicy.isForced(AutoUpdatePolicy.skipCallsKey))
            Stepper(value: $intervalHours, in: 1...24, step: 1) {
                Text("Check for new versions every \(Int(intervalHours)) hours").font(.system(size: 11))
            }
            .disabled(AutoUpdatePolicy.isForced(AutoUpdatePolicy.intervalHoursKey))
            Text("Last background check: \(engine.lastRun?.formatted(date: .abbreviated, time: .shortened) ?? "not yet"). Running apps are closed only after you confirm. Your IT team can lock these values with a configuration profile.")
                .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }

    private var settingsPage: some View {
        VStack(alignment: .leading, spacing: 15) {
            eyebrow("LOCAL CONFIGURATION")
            Text("Settings").font(.system(size: 24, weight: .bold, design: .rounded))
            autoUpdatePanel
            VStack(alignment: .leading, spacing: 12) {
                Text("Inventory scope").font(.system(size: 13, weight: .bold, design: .rounded))
                Toggle("Include user Applications folders", isOn: $includeUserApplications)
                    .font(.system(size: 11))
                    .help("Scans /Users/*/Applications, which can include apps in other users' home directories.")
                    .onChange(of: includeUserApplications) { _ in startScan() }
                    .guardianPointingCursor()
                Text("System app scanning reads /Applications and /Library/Application Support. User folders are excluded unless enabled above.")
                    .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
            devicePanel.frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("App Guardian DDM reminders").font(.system(size: 13, weight: .bold, design: .rounded))
                        Text(ddmStatusDetail).font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Preview reminder") { ddmController.preview() }
                        .buttonStyle(.borderedProminent)
                        .tint(GuardianPalette.pineHighlight)
                        .guardianPointingCursor()
                }
                connectionRow("Managed macOS update", status: ddmStatusLabel, tint: ddmStatusTint, detail: ddmStatusDetail)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
            VStack(alignment: .leading, spacing: 10) {
                Text("Update and portal connections").font(.system(size: 13, weight: .bold, design: .rounded))
                connectionRow("Web portal sync", status: portalStatusLabel, tint: portalStatusTint, detail: portalStatusDetail)
                connectionRow("Trusted update catalog", status: "Server-evaluated", tint: .blue, detail: "Approved sources, Team ID allowlists, and update policy are read from the tenant's App Guardian API, not this device.")
                connectionRow("Automatic installation", status: "Disabled", tint: .orange, detail: "No signed, notarization-verified, peer-authenticated privileged helper is deployed yet — eligible candidates are reported, not installed.")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
        }
    }

    private var automationPage: some View {
        let apps = inventory?.applications ?? []
        let pending = apps.filter { latest.autoInstallDate(for: $0) != nil }
            .sorted { (latest.autoInstallDate(for: $0) ?? .distantFuture) < (latest.autoInstallDate(for: $1) ?? .distantFuture) }
        let excluded = AutoUpdatePolicy.excludedBundleIDs.sorted()
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    eyebrow("HANDS-OFF UPDATES")
                    Text("Automation").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text("App Guardian runs in the background at login, scans this Mac, finds newer app versions, and installs any update you haven't applied yourself once its grace period ends.")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button {
                    Task { await engine.runCycle() }
                } label: {
                    Label(engine.isRunning ? "Running…" : "Run check now", systemImage: "play.fill").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderedProminent).tint(GuardianPalette.pineHighlight)
                .disabled(engine.isRunning).guardianPointingCursor()
            }

            HStack(spacing: 12) {
                automationStat(.autoUpdate, "Auto-update", autoUpdateEnabled ? "On" : "Off", autoUpdateEnabled ? "Installs after \(Int(graceHours)) h · click to change" : "Manual only · click to turn on", autoUpdateEnabled ? .green : .gray, "bolt.fill")
                automationStat(.schedule, "Schedule", "Every \(Int(intervalHours)) h", engine.nextRun.map { "Next \($0.formatted(date: .omitted, time: .shortened)) · click to change" } ?? "Click to change", .blue, "calendar.badge.clock")
                automationStat(.lastCheck, "Last check", engine.lastRun?.formatted(date: .omitted, time: .shortened) ?? "—", engine.isRunning ? "Checking now…" : "Click to check again", .purple, "clock.arrow.circlepath")
                automationStat(.queued, "Queued", "\(pending.count)", pending.isEmpty ? "Nothing waiting" : "Click to update now", .orange, "hourglass")
            }

            VStack(alignment: .leading, spacing: 12) {
                Text("How it runs").font(.system(size: 13, weight: .bold, design: .rounded))
                connectionRow("Background agent", status: "Starts at login", tint: .green,
                              detail: "A LaunchAgent opens App Guardian in the menu bar at every login, so checks and installs continue with the dashboard closed.")
                connectionRow("Privileged helper", status: engine.helperAvailable == nil ? "Checking" : engine.helperAvailable == true ? "Running" : "Not installed",
                              tint: engine.helperAvailable == true ? .green : engine.helperAvailable == nil ? .blue : .orange,
                              detail: engine.helperAvailable == true
                                ? "The root helper can update admin-owned apps in /Applications."
                                : "Without the root helper only apps this user can write to are updated. Install the App Guardian package as root (Self Service or MDM) to enable it.")
                Button { engine.refreshHelperStatus() } label: { Label("Re-check helper", systemImage: "arrow.clockwise").font(.system(size: 9, weight: .semibold)) }
                    .buttonStyle(.bordered).controlSize(.small).guardianPointingCursor()
                connectionRow("Safety checks", status: "Always on", tint: .green,
                              detail: "Every update must be HTTPS, newer, signed by the same developer as the installed app, notarized, and match the developer's update key. A running app is never closed; its update waits until you quit it.")
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))

            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Auto-install queue").font(.system(size: 13, weight: .bold, design: .rounded))
                    Spacer()
                    Button("Settings") { selectedPage = .settings }.buttonStyle(.plain).font(.system(size: 9, weight: .semibold)).foregroundStyle(.blue).guardianPointingCursor()
                }.padding(.horizontal, 14).padding(.vertical, 12)
                if pending.isEmpty {
                    emptyMessage(autoUpdateEnabled ? "No updates queued" : "Auto-update is off",
                                 detail: autoUpdateEnabled ? "When a newer version is found it appears here with a countdown." : "Turn it on in Settings to install pending updates automatically.",
                                 symbol: "checkmark.seal", height: 110)
                } else {
                    ForEach(pending) { app in
                        HStack(spacing: 10) {
                            NativeApplicationIcon(bundlePath: app.installPath, size: 26)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.name).font(.system(size: 10, weight: .semibold))
                                Text(autoInstallLabel(for: app)).font(.system(size: 9)).foregroundStyle(.orange)
                            }
                            Spacer()
                            updateControl(for: app, compact: false)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.055)).frame(height: 1) }
                    }
                }
            }
            .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))

            if !excluded.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Excluded from auto-update").font(.system(size: 11, weight: .bold))
                    ForEach(excluded, id: \.self) { Text($0).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary) }
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
            }
        }
        .task { engine.refreshHelperStatus() }
    }

    private var queuedApps: [DiscoveredApplication] {
        (inventory?.applications ?? []).filter { latest.autoInstallDate(for: $0) != nil }
            .sorted { (latest.autoInstallDate(for: $0) ?? .distantFuture) < (latest.autoInstallDate(for: $1) ?? .distantFuture) }
    }

    private func automationStat(_ card: AutomationCard, _ title: String, _ value: String, _ detail: String, _ tint: Color, _ symbol: String) -> some View {
        Button { openCard = card } label: {
            DashboardMetric(title: title, value: value, detail: detail, symbol: symbol, tint: tint).frame(height: 98)
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(tint.opacity(hoveredCard == card ? 0.55 : 0), lineWidth: 1.5))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "chevron.right.circle.fill").font(.system(size: 12)).foregroundStyle(tint.opacity(0.7)).padding(10)
                }
        }
        .buttonStyle(.plain)
        .onHover { hoveredCard = $0 ? card : (hoveredCard == card ? nil : hoveredCard) }
        .guardianPointingCursor()
        .popover(isPresented: Binding(get: { openCard == card }, set: { if !$0 && openCard == card { openCard = nil } }), arrowEdge: .bottom) {
            automationPopover(card).padding(16).frame(width: 340)
        }
    }

    @ViewBuilder
    private func automationPopover(_ card: AutomationCard) -> some View {
        switch card {
        case .autoUpdate:
            VStack(alignment: .leading, spacing: 12) {
                Text("Automatic updates").font(.system(size: 13, weight: .bold, design: .rounded))
                Toggle("Install updates automatically", isOn: $autoUpdateEnabled)
                    .disabled(AutoUpdatePolicy.isForced(AutoUpdatePolicy.enabledKey))
                Stepper(value: $graceHours, in: 0...720, step: 12) {
                    Text("Wait \(Int(graceHours)) h before installing").font(.system(size: 11))
                }
                .disabled(!autoUpdateEnabled || AutoUpdatePolicy.isForced(AutoUpdatePolicy.graceHoursKey))
                Text(AutoUpdatePolicy.isForced(AutoUpdatePolicy.enabledKey) ? "These values are set by your organization." : "Updates you don't install yourself are applied once the wait ends. 0 installs on the next check.")
                    .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        case .schedule:
            VStack(alignment: .leading, spacing: 12) {
                Text("Check schedule").font(.system(size: 13, weight: .bold, design: .rounded))
                Stepper(value: $intervalHours, in: 1...24, step: 1) {
                    Text("Check every \(Int(intervalHours)) hours").font(.system(size: 11))
                }
                .disabled(AutoUpdatePolicy.isForced(AutoUpdatePolicy.intervalHoursKey))
                Text("The new interval applies after the next check.").font(.system(size: 9)).foregroundStyle(.secondary)
                Button { Task { await engine.runCycle() }; openCard = nil } label: { Label("Run check now", systemImage: "play.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(GuardianPalette.pineHighlight).disabled(engine.isRunning)
            }
        case .lastCheck:
            VStack(alignment: .leading, spacing: 12) {
                Text("Last check").font(.system(size: 13, weight: .bold, design: .rounded))
                Text(engine.lastRun.map { "Finished \($0.formatted(date: .abbreviated, time: .shortened))." } ?? "No background check has finished yet.")
                    .font(.system(size: 11))
                Text("\(availableUpdates.count) update\(availableUpdates.count == 1 ? "" : "s") available across \(inventory?.applications.count ?? 0) apps.")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Button { Task { await engine.runCycle() }; openCard = nil } label: { Label(engine.isRunning ? "Checking…" : "Check again", systemImage: "arrow.clockwise").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(GuardianPalette.pineHighlight).disabled(engine.isRunning)
                Button { openCard = nil; selectedPage = .activity } label: { Label("View activity log", systemImage: "list.bullet.rectangle").frame(maxWidth: .infinity) }
            }
        case .queued:
            VStack(alignment: .leading, spacing: 10) {
                Text("Queued updates").font(.system(size: 13, weight: .bold, design: .rounded))
                if queuedApps.isEmpty {
                    Text("Nothing is waiting. New updates appear here with a countdown.").font(.system(size: 10)).foregroundStyle(.secondary)
                } else {
                    ForEach(queuedApps) { app in
                        HStack(spacing: 8) {
                            NativeApplicationIcon(bundlePath: app.installPath, size: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name).font(.system(size: 10, weight: .semibold))
                                Text(autoInstallLabel(for: app)).font(.system(size: 8)).foregroundStyle(.orange)
                            }
                            Spacer()
                            updateControl(for: app, compact: true)
                        }
                    }
                    Button { latest.installAll(queuedApps) { startScan() } } label: {
                        Label("Update all now", systemImage: "arrow.down.circle.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).tint(GuardianPalette.pineHighlight)
                }
                Button { openCard = nil; selectedPage = .updates } label: { Label("Open Updates page", systemImage: "arrow.down.circle").frame(maxWidth: .infinity) }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.fill").foregroundStyle(Color.green)
            Text("Local scan · verified updates")
            Spacer()
            Text("App Guardian · Development build")
        }
        .font(.system(size: 8, weight: .medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 20).frame(height: 30)
        .background(GuardianPalette.canvas)
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
    }

    private func applicationRow(_ app: DiscoveredApplication) -> some View {
        let candidate = updateCandidate(for: app)
        return HStack(spacing: 8) {
            NativeApplicationIcon(bundlePath: app.installPath, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.system(size: 9, weight: .semibold)).lineLimit(1)
                Text(app.bundleID).font(.system(size: 7, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(app.shortVersion).font(.system(size: 8, design: .monospaced)).frame(width: 76, alignment: .leading).lineLimit(1)
            Text(latestVersionLabel(for: app, candidate: candidate))
                .font(.system(size: 8, design: .monospaced)).foregroundStyle(.secondary).frame(width: 72, alignment: .leading).lineLimit(1)
            updateStatusBadge(latest.status(for: app)).frame(width: 69, alignment: .leading)
            HStack(spacing: 2) {
            updateControl(for: app, compact: true)
            Menu {
                Button {
                    selectedPage = .updates
                } label: {
                    Label(candidate.map { "View update · \($0.candidate.targetVersion)" } ?? "View update status", systemImage: "arrow.down.circle")
                }
                Button {
                    AutoUpdatePolicy.setExcluded(app.bundleID, !AutoUpdatePolicy.isExcluded(app.bundleID))
                    latest.objectWillChange.send()
                } label: {
                    Label(AutoUpdatePolicy.isExcluded(app.bundleID) ? "Include in auto-update" : "Exclude from auto-update", systemImage: "pause.circle")
                }
                .disabled(AutoUpdatePolicy.isForced(AutoUpdatePolicy.excludedKey))
                if let previous = latest.previousVersion(for: app) {
                    Button { latest.rollback(app) { startScan() } } label: {
                        Label("Restore previous version (\(previous))", systemImage: "arrow.uturn.backward.circle")
                    }
                }
                if latest.info(for: app)?.storeURL != nil {
                    Button { latest.openInAppStore(app) } label: { Label("Open in App Store", systemImage: "bag") }
                }
                Button {
                    selectedApplication = app
                } label: {
                    Label("Application details", systemImage: "info.circle")
                }
                Divider()
                Button(role: .destructive) {
                    applicationPendingUninstall = app
                    isShowingUninstallConfirmation = true
                } label: {
                    Label("Move to Trash…", systemImage: "trash")
                }
                .disabled(!canMoveToTrash(app))
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(GuardianPalette.pineHighlight)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .guardianPointingCursor()
            .frame(width: 28, alignment: .leading)
            .help("Application actions")
            .accessibilityLabel("Actions for \(app.name)")
            }
            .frame(width: 96, alignment: .leading)
        }
        .padding(.horizontal, 12).frame(height: 37)
        .background(hoveredAppID == app.id ? GuardianPalette.leaf.opacity(0.10) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hoveredAppID = $0 ? app.id : (hoveredAppID == app.id ? nil : hoveredAppID) }
        .onTapGesture { selectedApplication = app }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.055)).frame(height: 1) }
    }

    private func latestVersionLabel(for app: DiscoveredApplication, candidate: AssessedUpdateCandidate?) -> String {
        switch latest.status(for: app) {
        case .updateAvailable(let version, _), .upToDate(let version): version
        case .checking: "Checking…"
        case .unknown: candidate?.candidate.targetVersion ?? "—"
        }
    }

    @ViewBuilder
    private func updateStatusBadge(_ status: AppUpdateStatus) -> some View {
        let (label, tint): (String, Color) = switch status {
        case .updateAvailable: ("Update available", .orange)
        case .upToDate: ("Up to date", .green)
        case .checking: ("Checking…", .blue)
        case .unknown: ("Unknown", .gray)
        }
        Text(label).font(.system(size: 7, weight: .semibold)).foregroundStyle(tint == .gray ? Color.secondary : tint)
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(tint.opacity(0.13), in: Capsule()).lineLimit(1).minimumScaleFactor(0.8)
    }

    /// Update button that turns into an installation progress indicator. Silent: nothing is launched.
    @ViewBuilder
    private func updateControl(for app: DiscoveredApplication, compact: Bool) -> some View {
        if consolePolicy.isBlocked(app.bundleID) {
            Label("Blocked by IT", systemImage: "hand.raised.fill")
                .font(.system(size: compact ? 8 : 9, weight: .bold)).foregroundStyle(.red).lineLimit(1)
                .help("Your organization's administrator has blocked this application.")
        } else if consolePolicy.isUnapproved(app.bundleID), latest.installPhase(for: app) == nil {
            Label("Not approved", systemImage: "questionmark.shield.fill")
                .font(.system(size: compact ? 8 : 9, weight: .semibold)).foregroundStyle(.orange).lineLimit(1)
                .help("Waiting for administrator approval; it won't update automatically.")
        } else if let phase = latest.installPhase(for: app) {
            switch phase {
            case .downloading(let fraction):
                installProgress(label: "Downloading \(Int(fraction * 100))%", value: fraction, compact: compact)
            case .verifying:
                installProgress(label: "Verifying…", value: nil, compact: compact)
            case .installing:
                installProgress(label: "Installing…", value: nil, compact: compact)
            case .done(let version):
                Label("Updated to \(version)", systemImage: "checkmark.circle.fill")
                    .font(.system(size: compact ? 8 : 9, weight: .semibold)).foregroundStyle(.green).lineLimit(1)
            case .failed(let message):
                Button { retryInstall(app) } label: {
                    Label("Retry", systemImage: "exclamationmark.triangle.fill").font(.system(size: compact ? 8 : 9, weight: .semibold))
                }
                .buttonStyle(.bordered).controlSize(compact ? .mini : .small).tint(.red)
                .guardianPointingCursor().help(message)
            }
        } else if case .updateAvailable = latest.status(for: app) {
            if latest.canInstallSilently(app) {
                Button("Update") { retryInstall(app) }
                    .buttonStyle(.borderedProminent).controlSize(compact ? .mini : .small).tint(GuardianPalette.pineHighlight)
                    .guardianPointingCursor().help("Download, verify and install \(app.name) in the background")
            } else if let label = latest.externalUpdateLabel(app) {
                Button { latest.openExternalUpdate(app) } label: {
                    Label(label, systemImage: label == "App Store" ? "bag" : "safari").font(.system(size: compact ? 8 : 9, weight: .semibold))
                }
                .buttonStyle(.bordered).controlSize(compact ? .mini : .small).guardianPointingCursor()
                .help(label == "App Store" ? "Open this app in the App Store to update it" : "Open the vendor's page to get the update")
            }
        }
    }

    private func autoInstallLabel(for app: DiscoveredApplication) -> String {
        if AutoUpdatePolicy.isExcluded(app.bundleID) { return "Excluded from auto-update" }
        guard let due = latest.autoInstallDate(for: app) else {
            return AutoUpdatePolicy.enabled ? "Update manually" : "Auto-update is off"
        }
        if due <= Date() { return app.isRunning ? "Auto-install waiting for \(app.name) to quit" : "Auto-install is due" }
        let remaining = due.timeIntervalSinceNow
        let days = Int(remaining / 86400), hours = Int(remaining.truncatingRemainder(dividingBy: 86400) / 3600)
        return "Auto-installs in " + (days > 0 ? "\(days)d \(hours)h" : hours > 0 ? "\(hours)h" : "under 1h")
    }

    private func retryInstall(_ app: DiscoveredApplication) {
        latest.install(app) { startScan() }
    }

    private func installProgress(label: String, value: Double?, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: compact ? 7 : 8, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
            if let value { ProgressView(value: value).progressViewStyle(.linear).tint(GuardianPalette.leaf) }
            else { ProgressView().progressViewStyle(.linear).tint(GuardianPalette.leaf) }
        }
        .frame(width: compact ? 70 : 110)
    }

    private var availableUpdatesPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    eyebrow("AVAILABLE NOW")
                    Text(availableUpdates.isEmpty ? "No app updates found" : "\(availableUpdates.count) app update\(availableUpdates.count == 1 ? "" : "s") available")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                    Text(latest.lastChecked.map { "Last checked \($0.formatted(date: .omitted, time: .shortened)) · rechecks every 6 hours" } ?? "Not checked yet")
                        .font(.system(size: 8)).foregroundStyle(.secondary)
                }
                Spacer()
                if availableUpdates.contains(where: latest.canInstallSilently) {
                    Button {
                        latest.installAll(availableUpdates) { startScan() }
                    } label: {
                        Label("Update all", systemImage: "arrow.down.circle.fill").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.borderedProminent).tint(GuardianPalette.pineHighlight).guardianPointingCursor()
                }
                Button {
                    if let apps = inventory?.applications { Task { await latest.check(apps) } }
                } label: {
                    Label(latest.isChecking ? "Checking…" : "Check again", systemImage: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
                }
                .disabled(latest.isChecking || inventory == nil).guardianPointingCursor()
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            if availableUpdates.isEmpty {
                emptyMessage(latest.isChecking ? "Checking for updates" : "You're up to date", detail: latest.isChecking ? "Asking the App Store and vendor update feeds." : "Apps with a public App Store or vendor feed are on their latest version.", symbol: latest.isChecking ? "arrow.triangle.2.circlepath" : "checkmark.seal.fill", height: 120)
            } else {
                ForEach(availableUpdates) { app in
                    HStack(spacing: 10) {
                        NativeApplicationIcon(bundlePath: app.installPath, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.name).font(.system(size: 10, weight: .semibold))
                            if case .updateAvailable(let version, let source) = latest.status(for: app) {
                                Text("\(app.shortVersion) → \(version) · \(source.label)").font(.system(size: 9)).foregroundStyle(.secondary)
                            }
                            Text(autoInstallLabel(for: app)).font(.system(size: 8, weight: .medium)).foregroundStyle(.orange)
                        }
                        Spacer()
                        if app.isRunning {
                            Text("Running").font(.system(size: 8)).foregroundStyle(.secondary)
                        }
                        updateControl(for: app, compact: false)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .contentShape(Rectangle()).onTapGesture { selectedApplication = app }
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.055)).frame(height: 1) }
                }
            }
            ForEach(availableUpdates.filter { if case .failed = latest.installPhase(for: $0) { true } else { false } }) { app in
                if case .failed(let message) = latest.installPhase(for: app) {
                    Text("\(app.name): \(message)").font(.system(size: 9)).foregroundStyle(.red).padding(.horizontal, 14).padding(.vertical, 6)
                }
            }
        }
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value).fontWeight(.medium).lineLimit(1).textSelection(.enabled)
        }.font(.system(size: 9))
    }

    private func connectionRow(_ title: String, status: String, tint: Color, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(tint).frame(width: 7, height: 7).padding(.top, 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).font(.system(size: 10, weight: .semibold))
                    Spacer()
                    Text(status.uppercased()).font(.system(size: 7, weight: .bold)).tracking(0.4).foregroundStyle(tint)
                }
                Text(detail).font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var eligibleUpdateCountLabel: String {
        guard case .completed(let candidates) = syncController.updateCheckStatus else { return "—" }
        return "\(candidates.filter(\.eligibility.eligible).count)"
    }

    private func updateCandidate(for application: DiscoveredApplication) -> AssessedUpdateCandidate? {
        guard case .completed(let candidates) = syncController.updateCheckStatus else { return nil }
        return candidates.first { $0.candidate.bundleId == application.bundleID }
    }

    private func canMoveToTrash(_ application: DiscoveredApplication) -> Bool {
        let originalURL = URL(fileURLWithPath: application.installPath).standardizedFileURL
        let appURL = originalURL.resolvingSymlinksInPath().standardizedFileURL
        guard appURL.pathExtension.lowercased() == "app" else { return false }
        guard originalURL.path == appURL.path else { return false }
        let allowedRoots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
        ].map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        return allowedRoots.contains { appURL.path.hasPrefix($0 + "/") }
    }

    private func moveApplicationToTrash(_ application: DiscoveredApplication) {
        guard canMoveToTrash(application) else {
            applicationPendingUninstall = nil
            uninstallError = "This app is outside the locations that this agent can uninstall."
            return
        }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: application.installPath).standardizedFileURL, resultingItemURL: nil)
            applicationPendingUninstall = nil
            startScan()
        } catch {
            applicationPendingUninstall = nil
            uninstallError = error.localizedDescription
        }
    }

    private var updateMetricDetail: String {
        switch syncController.updateCheckStatus {
        case .idle: "Runs after the portal sync completes"
        case .checking: "Checking with the portal…"
        case .failed: "Update check failed"
        case .completed(let candidates): candidates.isEmpty ? "No update candidates" : "of \(candidates.count) candidates found"
        }
    }

    private var portalStatusLabel: String {
        switch syncController.portalStatus {
        case .notEnrolled: "Not enrolled"
        case .syncing: "Syncing"
        case .failed: "Failed"
        case .synced: "Synced"
        }
    }

    private var portalStatusTint: Color {
        switch syncController.portalStatus {
        case .notEnrolled: .orange
        case .syncing: .blue
        case .failed: .red
        case .synced: .green
        }
    }

    private var portalStatusDetail: String {
        switch syncController.portalStatus {
        case .notEnrolled: "No device credential is provisioned at \(DeviceCredentialStore.defaultLocation.path). Enrollment is a deployment-time step, not something this agent can fabricate."
        case .syncing: "Sending the latest scan snapshot to the App Guardian API."
        case .failed(let message): message
        case .synced(let deviceId, let count): "Device \(deviceId) · \(count) applications last synced."
        }
    }

    private var ddmStatusLabel: String {
        switch ddmController.status {
        case .idle: ddmController.reminder == nil ? "No update required" : "Update detected"
        case .checking: "Checking"
        case .failure: "Read failure"
        case .missing: "State missing"
        }
    }

    private var ddmStatusTint: Color {
        switch ddmController.status {
        case .idle: ddmController.reminder == nil ? .green : .orange
        case .checking: .blue
        case .failure, .missing: .red
        }
    }

    private var ddmStatusDetail: String {
        switch ddmController.status {
        case .idle:
            if let reminder = ddmController.reminder {
                return "\(reminder.requiredVersion) · deadline \(reminder.deadline.formatted(date: .abbreviated, time: .shortened))"
            }
            return "No applicable enforced macOS update was detected."
        case .checking:
            return "App Guardian is checking the local macOS DDM state."
        case .failure(let message):
            return message
        case .missing(let message):
            return message
        }
    }

    private func activityLine(symbol: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 15)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 9, weight: .semibold))
                Text(detail).font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
    }

    private func scanTimelineStep(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ZStack {
                Circle().fill(inventory == nil ? Color.gray.opacity(0.4) : Color.blue).frame(width: 30, height: 30)
                if inventory == nil {
                    Text("\(number)").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                } else {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 9, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(2)
            }
            .padding(.top, 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func advisoryLine(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 9)).foregroundStyle(.secondary)
    }

    private func emptyMessage(_ title: String, detail: String, symbol: String, height: CGFloat) -> some View {
        VStack(spacing: 7) {
            Image(systemName: symbol).font(.system(size: 21)).foregroundStyle(.tertiary)
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(detail).font(.system(size: 9)).foregroundStyle(.tertiary).multilineTextAlignment(.center).frame(maxWidth: 310)
        }
        .frame(maxWidth: .infinity, minHeight: height)
        .padding(12)
    }

    private func tableHeader(_ text: String, width: CGFloat) -> some View {
        Text(text).font(.system(size: 7, weight: .bold)).tracking(0.5).foregroundStyle(.secondary).frame(width: width, alignment: .leading)
    }

    private func eyebrow(_ text: String) -> some View {
        Text(text).font(.system(size: 8, weight: .bold)).tracking(1).foregroundStyle(.secondary)
    }

    private func startScan() {
        guard scanState != .scanning else { return }
        scanState = .scanning
        let shouldIncludeUserApplications = includeUserApplications
        DispatchQueue.global(qos: .userInitiated).async {
            let result = InventoryScanner().scan(includeUserApplications: shouldIncludeUserApplications)
            DispatchQueue.main.async {
                inventory = result
                scanState = .complete
                Task { await syncController.syncAndCheckForUpdates(inventory: result) }
                engine.adopt(result)
                Task { await latest.check(result.applications) }
            }
        }
    }
}

private struct AgentSystemInformation {
    let model: String
    let processor: String
    let architecture: String
    let kernelVersion: String
    let memory: String
    let volumeName: String
    let totalStorage: String
    let availableStorage: String
    let powerStatus: String
    let uptime: String

    static var current: AgentSystemInformation {
        let processInfo = ProcessInfo.processInfo
        let volumeURL = URL(fileURLWithPath: "/")
        let volumeValues = try? volumeURL.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ])
        let readiness = DeviceReadinessProbe.current(volumeURL: volumeURL)
        let architecture = sysctlString("hw.machine") ?? "Not reported"
        let processor = sysctlString("machdep.cpu.brand_string")
            ?? (architecture.hasPrefix("arm64") ? "Apple silicon" : "Not reported")
        let totalBytes = Int64(volumeValues?.volumeTotalCapacity ?? 0)
        let availableBytes = volumeValues?.volumeAvailableCapacityForImportantUsage ?? 0

        return AgentSystemInformation(
            model: sysctlString("hw.model") ?? "Not reported",
            processor: processor,
            architecture: architecture,
            kernelVersion: sysctlString("kern.osrelease") ?? "Not reported",
            memory: ByteCountFormatter.string(fromByteCount: Int64(processInfo.physicalMemory), countStyle: .memory),
            volumeName: volumeValues?.volumeName ?? "Macintosh HD",
            totalStorage: totalBytes > 0 ? ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) : "Not available",
            availableStorage: availableBytes > 0 ? ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file) : "Not available",
            powerStatus: readiness.onACPower ? "Connected to power" : "Battery · \(readiness.batteryPercent)%",
            uptime: formattedUptime(processInfo.systemUptime)
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        let bytes = value.map { UInt8(bitPattern: $0) }.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func formattedUptime(_ uptime: TimeInterval) -> String {
        let totalMinutes = Int(uptime / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return "\(days)d \(hours)h \(minutes)m" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }
}

private struct DashboardMetric: View {
    let title: String
    let value: String
    let detail: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(tint)
                    .frame(width: 27, height: 27).background(tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
            }
            Text(value).font(.system(size: 25, weight: .bold, design: .rounded)).foregroundStyle(Color.primary.opacity(0.86))
            Text(detail).font(.system(size: 8)).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(13).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.88), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(GuardianPalette.ink.opacity(0.075), lineWidth: 1))
    }
}

private struct ApplicationDetailSheet: View {
    let application: DiscoveredApplication
    @ObservedObject var latest: LatestVersionController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                NativeApplicationIcon(bundlePath: application.installPath, size: 42)
                VStack(alignment: .leading, spacing: 3) {
                    Text(application.name).font(.system(size: 16, weight: .bold, design: .rounded))
                    Text(application.bundleID).font(.system(size: 9, design: .monospaced)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                .guardianPointingCursor()
            }
            Divider()
            detail("Version", application.shortVersion)
            switch latest.status(for: application) {
            case .updateAvailable(let version, let source):
                HStack {
                    detail("Latest version", "\(version) · \(source.label)")
                    Text(latest.canInstallSilently(application) ? "Update from the Updates page or app list." : "Update through the App Store.")
                        .font(.system(size: 9)).foregroundStyle(.secondary)
                }
            case .upToDate(let version): detail("Latest version", "\(version) · up to date")
            case .checking: detail("Latest version", "Checking…")
            case .unknown: detail("Latest version", "Not published on a public feed")
            }
            HStack {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: application.installPath)]) }
                    .guardianPointingCursor()
                Button("Open app") { NSWorkspace.shared.open(URL(fileURLWithPath: application.installPath)) }
                    .guardianPointingCursor()
            }
            detail("Bundle version", application.bundleVersion)
            detail("Install source", application.installSource.label)
            detail("Team ID", application.teamID ?? "Not signed or unavailable")
            detail("Last modified", application.modifiedAt?.formatted(date: .abbreviated, time: .shortened) ?? "Not reported")
            detail("Install path", application.installPath)
            Text("Signing identity is metadata only; it has not been evaluated against an approval policy.")
                .font(.system(size: 9)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(20).frame(width: 510, height: 500)
    }

    private func detail(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased()).font(.system(size: 8, weight: .bold)).tracking(0.7).foregroundStyle(.secondary)
            Text(value)
                .font(title == "Install path" || title == "Bundle version" ? .system(size: 10, design: .monospaced) : .system(size: 10))
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct NativeApplicationIcon: View {
    let bundlePath: String
    let size: CGFloat

    var body: some View {
        Group {
            if let image = NSWorkspace.shared.icon(forFile: bundlePath) as NSImage? {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "app.fill")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(Color.blue.opacity(0.78))
                    .padding(size * 0.2)
                    .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: size * 0.22))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private enum AutomationCard: Hashable {
    case autoUpdate, schedule, lastCheck, queued
}

private enum AppFilter: CaseIterable {
    case all, updates, current, unapproved

    var title: String {
        switch self {
        case .all: "All"
        case .updates: "Updates"
        case .current: "Up to date"
        case .unapproved: "Not approved"
        }
    }
}

private extension DiscoveredApplication {
    var isRunning: Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleID }
    }
}

private enum ScanState: Equatable {
    case notStarted
    case scanning
    case complete

    var label: String {
        switch self {
        case .notStarted: "NOT SCANNED"
        case .scanning: "SCANNING"
        case .complete: "LOCAL SNAPSHOT"
        }
    }
}

private extension InventoryInstallSource {
    var label: String {
        switch self {
        case .applications: "/Applications"
        case .libraryApplicationSupport: "Library Support"
        case .userApplications: "User Applications"
        }
    }
}

private func initials(for name: String) -> String {
    String(name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
}
