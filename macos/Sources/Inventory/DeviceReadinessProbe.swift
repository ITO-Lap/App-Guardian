import Foundation
import IOKit.ps

public struct DeviceReadiness: Codable, Equatable, Sendable {
    public let onACPower: Bool
    public let batteryPercent: Int
    public let freeBytes: Int64

    public init(onACPower: Bool, batteryPercent: Int, freeBytes: Int64) {
        self.onACPower = onACPower
        self.batteryPercent = batteryPercent
        self.freeBytes = freeBytes
    }
}

public enum DeviceReadinessProbe {
    public static func current(volumeURL: URL = URL(fileURLWithPath: "/")) -> DeviceReadiness {
        let power = powerState()
        let free = freeBytes(at: volumeURL)
        return DeviceReadiness(onACPower: power.onACPower, batteryPercent: power.batteryPercent, freeBytes: free)
    }

    static func powerState() -> (onACPower: Bool, batteryPercent: Int) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let source = sources.first,
              let description = IOPSGetPowerSourceDescription(snapshot, source)?.takeUnretainedValue() as? [String: Any]
        else {
            // No battery (e.g. desktop Mac or the info is unavailable): treat as on AC power
            // so desktop fleets are never blocked by a battery reading that doesn't exist.
            return (true, 100)
        }

        let state = description[kIOPSPowerSourceStateKey] as? String
        let onACPower = state == kIOPSACPowerValue
        let capacity = description[kIOPSCurrentCapacityKey] as? Int ?? 100
        return (onACPower, capacity)
    }

    static func freeBytes(at url: URL) -> Int64 {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let capacity = values.volumeAvailableCapacityForImportantUsage
        else { return 0 }
        return capacity
    }
}
