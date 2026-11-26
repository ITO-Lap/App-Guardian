import Foundation

public struct AssessedUpdateCandidate: Codable, Equatable, Identifiable, Sendable {
    public var id: String { candidate.applicationId }
    public let candidate: RemoteUpdateCandidate
    public let eligibility: UpdateEligibility
}

/// Combines server-supplied policy evidence (`RemoteUpdateCandidate`) with device-local evidence
/// (installed bundle identity/signature, power, disk, running state) into the same
/// `UpdateCandidateEvidence` that `UpdateEligibilityEvaluator` already evaluates. No network or
/// installation call happens here — this only decides whether a candidate is safe to *request*.
public enum UpdateCandidateAssessor {
    public static func assess(
        candidates: [RemoteUpdateCandidate],
        installedApplications: [DiscoveredApplication],
        readiness: DeviceReadiness,
        isApplicationActive: (String) -> Bool,
        signatureVerifier: (URL, [String]) -> DeveloperSignatureAssessment = DeveloperSignatureVerifier.assess
    ) -> [AssessedUpdateCandidate] {
        let installedByBundleID = Dictionary(uniqueKeysWithValues: installedApplications.map { ($0.bundleID, $0) })

        return candidates.map { candidate in
            guard let installed = installedByBundleID[candidate.bundleId] else {
                let eligibility = UpdateEligibility(eligible: false, blockedReasons: ["Application is no longer present in the local inventory"])
                return AssessedUpdateCandidate(candidate: candidate, eligibility: eligibility)
            }

            let signature = signatureVerifier(URL(fileURLWithPath: installed.installPath), candidate.expectedTeamIds)
            let evidence = UpdateCandidateEvidence(
                bundleID: candidate.bundleId,
                installedVersion: candidate.installedVersion,
                targetVersion: candidate.targetVersion,
                source: candidate.source,
                sourcePolicyApproved: candidate.sourcePolicyApproved,
                appPolicyApproved: candidate.appPolicyApproved,
                silentInstallAllowed: candidate.silentInstallAllowed,
                bundleIDMatches: installed.bundleID == candidate.bundleId,
                developerSignatureValid: signature.signatureValid,
                teamIDAllowed: signature.teamIDAllowed,
                notarizationValid: signature.notarizationValid,
                digestRequired: candidate.digestRequired,
                // No update artifact has been staged in this increment, so a required digest can
                // never be independently confirmed yet; fail closed rather than assume it matches.
                digestValid: false,
                // Same reasoning: package-signature validation only applies to a staged installer.
                packageSignatureValid: false,
                maintenanceWindowOpen: candidate.maintenanceWindowCount == 0,
                onACPower: readiness.onACPower,
                batteryPercent: readiness.batteryPercent,
                minimumBatteryPercent: candidate.minimumBatteryPercent,
                freeBytes: readiness.freeBytes,
                requiredFreeBytes: candidate.minimumFreeBytes,
                appIsActive: isApplicationActive(candidate.bundleId),
                gracefulQuitAllowed: candidate.allowGracefulQuit
            )

            return AssessedUpdateCandidate(candidate: candidate, eligibility: UpdateEligibilityEvaluator.evaluate(evidence))
        }
    }
}
