import Foundation

/// When Intune / Endpoint Central patches apps, the agent must not also auto-install them: two
/// installers racing on the same bundle corrupts updates and breaks the MDM's compliance reporting.
/// Set `DeferToMDMPatching` in the managed preferences to turn automatic installs off. The optional
/// `MDMPatchedBundleIDs` list limits that to the apps the MDM really patches (empty = every app).
/// Detection and user-initiated updates are unaffected.
public enum MDMPatchDeferral {
    public static let deferKey = "DeferToMDMPatching"
    public static let bundleIDsKey = "MDMPatchedBundleIDs"

    public static func defersAutoInstall(bundleID: String, deferToMDM: Bool, mdmPatchedBundleIDs: Set<String>) -> Bool {
        guard deferToMDM else { return false }
        return mdmPatchedBundleIDs.isEmpty || mdmPatchedBundleIDs.contains(bundleID)
    }

    public static func defersAutoInstall(bundleID: String, defaults: UserDefaults = .standard) -> Bool {
        defersAutoInstall(bundleID: bundleID,
                          deferToMDM: defaults.object(forKey: deferKey) as? Bool ?? false,
                          mdmPatchedBundleIDs: Set(defaults.stringArray(forKey: bundleIDsKey) ?? []))
    }
}
