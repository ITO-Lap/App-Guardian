import Foundation

/// Per-app decision from the central console (approval, ring, silent-install, deadline).
struct ConsoleAppPolicy: Codable, Equatable {
    let bundleId: String
    let classification: String      // approved | pending_review | blocked
    let ring: String                // pilot | broad | critical_security
    let silentInstall: Bool
    let deadlineAt: String?         // ISO-8601 with fractional seconds, as sent by the API
}

struct ConsolePolicyResponse: Codable { let items: [ConsoleAppPolicy] }

struct ConsoleEvent: Codable, Equatable {
    let event: String
    let bundleId: String
    let appName: String
    let detail: String
    let occurredAt: Date
}

struct ConsoleEventBatch: Codable { let events: [ConsoleEvent] }
struct ConsoleAck: Codable { let accepted: Int }

/// What the central console has told this Mac. When the Mac isn't enrolled (no device credential) or
/// the console is unreachable and nothing was ever fetched, `isGoverned` is false and the local
/// auto-update policy applies unchanged. Once governed, auto-install needs explicit approval.
@MainActor
final class ConsolePolicyStore: ObservableObject {
    static let shared = ConsolePolicyStore()

    @Published private(set) var policies: [String: ConsoleAppPolicy] = [:]
    @Published private(set) var lastSynced: Date?
    private var pending: [ConsoleEvent]

    private static let cacheKey = "ConsolePolicyCache"
    private static let pendingKey = "ConsolePendingEvents"

    private init() {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let items = try? decoder.decode([ConsoleAppPolicy].self, from: data) {
            policies = Dictionary(items.map { ($0.bundleId, $0) }, uniquingKeysWith: { $1 })
        }
        pending = (UserDefaults.standard.data(forKey: Self.pendingKey)).flatMap { try? decoder.decode([ConsoleEvent].self, from: $0) } ?? []
    }

    /// True once a policy has been received (even from an earlier run: cached policy keeps applying offline).
    var isGoverned: Bool { !policies.isEmpty }

    func apply(_ items: [ConsoleAppPolicy]) {
        policies = Dictionary(items.map { ($0.bundleId, $0) }, uniquingKeysWith: { $1 })
        lastSynced = Date()
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: Self.cacheKey) }
    }

    func isBlocked(_ bundleID: String) -> Bool { policies[bundleID]?.classification == "blocked" }
    func isUnapproved(_ bundleID: String) -> Bool { isGoverned && (policies[bundleID]?.classification ?? "pending_review") != "approved" }

    /// May this app install by itself? Ungoverned Macs follow the local policy only.
    func allowsAutoInstall(_ bundleID: String) -> Bool {
        guard isGoverned else { return true }
        guard let policy = policies[bundleID] else { return false }
        return policy.classification == "approved" && policy.silentInstall
    }

    /// Grace period for this app: critical-security updates install at once, pilot ring within a day,
    /// and an administrator deadline can only shorten the wait.
    func graceHours(for bundleID: String, localHours: Double) -> Double {
        guard let policy = policies[bundleID] else { return localHours }
        var hours = localHours
        switch policy.ring {
        case "critical_security": hours = 0
        case "pilot": hours = min(hours, 24)
        default: break
        }
        return hours
    }

    func deadline(for bundleID: String) -> Date? {
        guard let text = policies[bundleID]?.deadlineAt else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    // MARK: Event queue (sent when the console is reachable; kept across launches)

    func enqueue(_ event: ConsoleEvent) {
        // The API rejects a whole batch for one malformed event, so never queue one it would refuse.
        guard event.bundleId.range(of: "^[A-Za-z0-9][A-Za-z0-9-]*(\\.[A-Za-z0-9][A-Za-z0-9-]*)+$", options: .regularExpression) != nil,
              !event.appName.isEmpty else { return }
        pending.append(event)
        if pending.count > 500 { pending.removeFirst(pending.count - 500) }
        persistPending()
    }

    var pendingEvents: [ConsoleEvent] { Array(pending.prefix(50)) }

    func markSent(_ count: Int) {
        pending.removeFirst(min(count, pending.count))
        persistPending()
    }

    private func persistPending() {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        UserDefaults.standard.set(try? encoder.encode(pending), forKey: Self.pendingKey)
    }
}
