import AppKit
import Foundation
import GuardianInventory
import GuardianShared

/// Glue between the local inventory scanner, the App Guardian API contract, and the pure
/// eligibility evaluator. It syncs a scan snapshot to the portal, fetches server-evaluated update
/// candidates, and assesses local eligibility. It never contacts the privileged helper: no XPC
/// listener/LaunchDaemon registration exists yet (`macos/Sources/Helper/main.swift` is not wired
/// to a running XPC service), so an eligible result is reported, not acted on.
@MainActor
final class UpdateSyncController: ObservableObject {
    static let shared = UpdateSyncController()

    enum PortalStatus: Equatable {
        case notEnrolled
        case syncing
        case failed(String)
        case synced(deviceId: String, applicationCount: Int)
    }

    enum UpdateCheckStatus: Equatable {
        case idle
        case checking
        case failed(String)
        case completed([AssessedUpdateCandidate])
    }

    @Published private(set) var portalStatus: PortalStatus = .notEnrolled
    @Published private(set) var updateCheckStatus: UpdateCheckStatus = .idle

    /// Updates the console offers from Endpoint Central, keyed by bundle ID. Empty when not configured.
    @Published private(set) var endpointCentralUpdates: [String: LatestVersionInfo] = [:]

    private var apiClient: GuardianAPIClient?
    private var deviceId: String?

    func refreshEnrollmentStatus() {
        guard portalStatus == .notEnrolled else { return }
        if (try? DeviceCredentialStore.load()) == nil {
            portalStatus = .notEnrolled
        }
    }

    func syncAndCheckForUpdates(inventory: InventorySnapshot) async {
        let credential: DeviceCredentialConfiguration?
        do {
            credential = try DeviceCredentialStore.load()
        } catch {
            portalStatus = .failed("Device credential file is present but unreadable: \(error.localizedDescription)")
            return
        }
        guard let credential else {
            portalStatus = .notEnrolled
            return
        }
        guard let payload = DeviceInventorySyncPayload(
            snapshot: inventory,
            agentVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        ) else {
            portalStatus = .failed("Device serial number is unavailable; cannot sync without a stable device identity")
            return
        }

        portalStatus = .syncing
        let client = apiClient ?? GuardianAPIClient(configuration: credential)
        apiClient = client

        do {
            let result: DeviceInventorySyncResult = try await client.send(
                method: "PUT",
                path: "/api/v1/devices/inventory",
                body: payload,
                as: DeviceInventorySyncResult.self
            )
            deviceId = result.deviceId
            portalStatus = .synced(deviceId: result.deviceId, applicationCount: result.applications.count)
        } catch {
            portalStatus = .failed(error.localizedDescription)
            return
        }

        await refreshPolicy()
        await flushEvents()
        await refreshEndpointCentralUpdates(installed: inventory.applications, apiBase: credential.apiBaseURL)
        await checkForUpdates(installedApplications: inventory.applications)
    }

    /// Fetches this device's approval/ring decisions from the console. Failure keeps the last policy.
    func refreshPolicy() async {
        guard let client = apiClient, let deviceId else { return }
        if let response = try? await client.send(method: "GET", path: "/api/v1/devices/\(deviceId)/policy", as: ConsolePolicyResponse.self) {
            ConsolePolicyStore.shared.apply(response.items)
        }
    }

    /// Asks the console which installed apps Endpoint Central can update. Failure keeps nothing: the
    /// app then falls back to its normal sources.
    func refreshEndpointCentralUpdates(installed: [DiscoveredApplication], apiBase: URL) async {
        guard let client = apiClient, let deviceId else { return }
        guard let list = try? await client.send(method: "GET", path: "/api/v1/devices/\(deviceId)/endpoint-central/updates", as: EndpointCentralUpdateList.self) else {
            endpointCentralUpdates = [:]; return
        }
        var versions: [String: String] = [:]
        for app in installed { versions[app.bundleID] = app.shortVersion }
        var result: [String: LatestVersionInfo] = [:]
        for item in list.items {
            guard let installedVersion = versions[item.bundleId],
                  let info = LatestVersionInfo.endpointCentral(item, installedVersion: installedVersion, apiHost: apiBase.host) else { continue }
            result[item.bundleId] = info
        }
        endpointCentralUpdates = result
    }

    /// Sends queued install/failure/rollback events to the console's audit trail.
    func flushEvents() async {
        guard let client = apiClient, let deviceId else { return }
        let store = ConsolePolicyStore.shared
        while !store.pendingEvents.isEmpty {
            let batch = store.pendingEvents
            do {
                _ = try await client.send(method: "POST", path: "/api/v1/devices/\(deviceId)/events",
                                          body: ConsoleEventBatch(events: batch), as: ConsoleAck.self)
                store.markSent(batch.count)
            } catch GuardianAPIError.requestFailed(let status, _) where status == 400 {
                store.markSent(batch.count)   // the API will never accept these; don't block the queue
            } catch { return }   // keep them queued; retried at the next sync
        }
    }

    func checkForUpdates(installedApplications: [DiscoveredApplication]) async {
        guard let client = apiClient, let deviceId else { return }
        updateCheckStatus = .checking
        do {
            let list: RemoteUpdateCandidateList = try await client.send(
                method: "GET",
                path: "/api/v1/devices/\(deviceId)/update-candidates",
                as: RemoteUpdateCandidateList.self
            )
            let readiness = DeviceReadinessProbe.current()
            let runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            let assessed = UpdateCandidateAssessor.assess(
                candidates: list.items,
                installedApplications: installedApplications,
                readiness: readiness,
                isApplicationActive: { runningBundleIDs.contains($0) }
            )
            updateCheckStatus = .completed(assessed)
        } catch {
            updateCheckStatus = .failed(error.localizedDescription)
        }
    }
}
