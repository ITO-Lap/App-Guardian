import Foundation
import Security

public struct DeveloperSignatureAssessment: Codable, Equatable, Sendable {
    public let signatureValid: Bool
    public let teamIDAllowed: Bool
    public let notarizationValid: Bool
}

/// Validates the Developer ID signature, Team ID, and notarization ticket of an already-installed
/// bundle using local code-signing APIs only. This assesses the bundle currently on disk; it never
/// downloads, executes, or shells out to a helper process.
public enum DeveloperSignatureVerifier {
    public static func assess(bundleAt url: URL, expectedTeamIDs: [String]) -> DeveloperSignatureAssessment {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return DeveloperSignatureAssessment(signatureValid: false, teamIDAllowed: false, notarizationValid: false)
        }

        let signatureValid = SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess

        var information: CFDictionary?
        let teamID: String?
        if SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
           let values = information as? [String: Any] {
            teamID = values[kSecCodeInfoTeamIdentifier as String] as? String
        } else {
            teamID = nil
        }

        let teamIDAllowed = signatureValid && (teamID.map { !$0.isEmpty && expectedTeamIDs.contains($0) } ?? false)

        var notarizationValid = false
        if teamIDAllowed, let teamID {
            let requirementString = "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\" and notarized"
            var requirement: SecRequirement?
            if SecRequirementCreateWithString(requirementString as CFString, [], &requirement) == errSecSuccess, let requirement {
                notarizationValid = SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess
            }
        }

        return DeveloperSignatureAssessment(signatureValid: signatureValid, teamIDAllowed: teamIDAllowed, notarizationValid: notarizationValid)
    }
}
