import AppKit
import Foundation
import GuardianInventory

@MainActor
final class GuardianReminderController: ObservableObject {
    enum RefreshStatus: Equatable {
        case idle
        case checking
        case failure(String)
        case missing(String)
    }

    @Published private(set) var reminder: GuardianOperatingSystemReminder?
    @Published private(set) var previewReminder: GuardianOperatingSystemReminder?
    @Published private(set) var status: RefreshStatus = .idle
    @Published private(set) var deferredUntil: Date?

    private let provider: GuardianOperatingSystemUpdateProvider
    private let defaults: UserDefaults
    private let refreshInterval: Duration
    private var refreshTask: Task<Void, Never>?
    private var cachedReminder: GuardianOperatingSystemReminder?
    private var consecutiveMissingReads = 0

    init(
        provider: GuardianOperatingSystemUpdateProvider = GuardianOperatingSystemUpdateProvider(),
        defaults: UserDefaults? = nil,
        refreshInterval: Duration = .seconds(60)
    ) {
        self.provider = provider
        self.defaults = defaults
            ?? UserDefaults(suiteName: "com.appguardian.ddm.state")
            ?? .standard
        self.refreshInterval = refreshInterval
    }

    func start() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await refresh()
                do {
                    try await Task.sleep(for: refreshInterval)
                } catch {
                    return
                }
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    func refresh() async {
        status = .checking
        let result = await provider.fetchUpdate()
        switch result {
        case .success(let found):
            consecutiveMissingReads = 0
            guard let found else {
                cachedReminder = nil
                reminder = nil
                deferredUntil = nil
                status = .idle
                clearDeferral()
                return
            }
            cachedReminder = found
            reminder = found
            applyDeferral(to: found)
            status = .idle
        case .missingStateFile:
            consecutiveMissingReads = min(consecutiveMissingReads + 1, 3)
            guard let cached = cachedReminder, consecutiveMissingReads < 3 else {
                cachedReminder = nil
                reminder = nil
                clearDeferral()
                status = .missing("DDM state file is missing; no cached deadline retained.")
                return
            }
            reminder = cached
            applyDeferral(to: cached)
            status = .missing("DDM state file is missing (\(consecutiveMissingReads)/3); using the cached deadline.")
        case .failure(let message):
            guard let cached = cachedReminder else {
                reminder = nil
                status = .failure(message)
                return
            }
            reminder = cached
            applyDeferral(to: cached)
            status = .failure("Could not refresh DDM state: \(message)")
        }
    }

    func deferReminder() {
        guard let reminder else { return }
        let next = min(Date.now.addingTimeInterval(60 * 60), reminder.deadline)
        defaults.set(reminder.identifier, forKey: "DismissedReminderIdentifier")
        defaults.set(next, forKey: "NextReminderDate")
        deferredUntil = next
    }

    func preview() {
        previewReminder = GuardianOperatingSystemReminder(
            identifier: "app-guardian-preview",
            requiredVersion: "macOS 26.1",
            requiredBuild: "Preview",
            deadline: Date.now.addingTimeInterval(3 * 86400)
        )
    }

    func dismissPreview() {
        previewReminder = nil
    }

    func resetDeferral() {
        clearDeferral()
        if let reminder { applyDeferral(to: reminder) }
    }

    func canShowReminder() -> Bool {
        guard reminder != nil else { return false }
        guard let deferredUntil else { return true }
        return Date.now >= deferredUntil
    }

    var softwareUpdateURL: URL { URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")! }

    func openSoftwareUpdate() {
        NSWorkspace.shared.open(softwareUpdateURL)
    }

    private func applyDeferral(to reminder: GuardianOperatingSystemReminder) {
        guard defaults.string(forKey: "DismissedReminderIdentifier") == reminder.identifier,
              let date = defaults.object(forKey: "NextReminderDate") as? Date,
              date > .now else {
            defaults.removeObject(forKey: "DismissedReminderIdentifier")
            defaults.removeObject(forKey: "NextReminderDate")
            deferredUntil = nil
            return
        }
        deferredUntil = date
    }

    private func clearDeferral() {
        defaults.removeObject(forKey: "DismissedReminderIdentifier")
        defaults.removeObject(forKey: "NextReminderDate")
        deferredUntil = nil
    }
}
