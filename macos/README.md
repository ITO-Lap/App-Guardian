# macOS Agent and Helper

The intended product is a SwiftUI menu-bar/self-service agent plus a separate signed privileged helper registered as a root LaunchDaemon. The UI communicates over an authenticated, typed XPC service. The helper's install API must accept an approved update identifier and policy-derived action, never an arbitrary path, URL, command string, or shell arguments.

The current source implements a read-only inventory slice. It recursively scans `/Applications` and `/Library/Application Support`; `/Users/*/Applications` is opt-in in the menu UI because it inspects other home folders. It reads app bundle identity/version, install path/source, modification date, signing Team ID when available, device serial (IOKit), hostname, logged-in user, and package receipt identifiers. Bundle enumeration skips hidden files and app-package descendants. Receipt enumeration invokes only fixed `/usr/sbin/pkgutil --pkgs` arguments without a shell. A receipt failure is recorded as a scan warning and does not discard app inventory.

Run the macOS unit tests and compile every target with:

```sh
swift test --package-path macos
```

To build a local Finder-launchable menu-bar `.app` bundle from the repository root:

```sh
bash macos/Scripts/build-app.sh
open "macos/dist/App Guardian.app"
```

The script places the SwiftPM release executable into a standard app bundle and ad-hoc signs it for local verification. The app opens a normal dashboard window and also provides a menu-bar extra. It refuses to overwrite an existing bundle. Ad-hoc signing is not Developer ID signing and is not notarization; do not distribute this build.

The Swift package compiles the menu agent and helper executable targets and currently tests nested app discovery, user-scope opt-in, device metadata, and receipt failure reporting. The agent currently performs read-only scanning directly as the logged-in user. XPC transport activation, authenticated caller validation, LaunchDaemon installation, device/backend reporting, and artifact staging still need implementation. The helper deliberately rejects every operation; do not deploy it as a production updater.

Apple platform-signed bundles are excluded using local code-signature validation (`anchor apple`) and the absence of a Developer ID Team ID. This preserves ordinary third-party Developer ID apps even though their certificate chains also terminate at Apple Root CA. Do not replace this with display-name matching.

## Update and portal integration status

`UpdateEligibilityEvaluator` (`Sources/Inventory/UpdateEligibility.swift`) is a pure fail-closed gate: it requires approved source/app policy, a strictly newer parseable version, bundle/signature/Team ID/notarization checks, any required digest and package signature, an open maintenance window, sufficient power and disk, and app activity/quit policy. It does not download or install anything.

That evaluator is now wired to real evidence end to end:

- `PUT /api/v1/devices/inventory` and `GET /api/v1/devices/{deviceId}/update-candidates` (see `api/openapi.yaml`, implemented in `apps/api/src/server.ts`) give the agent an authenticated, tenant/device-scoped contract to sync a scan snapshot and read back server-evaluated candidates — approved classification, enabled trusted source, Team ID allowlist, and update policy all come from the tenant's Postgres data, never invented client-side.
- `GuardianAPIClient` (`Sources/Shared/GuardianAPIClient.swift`) acquires an OAuth2 client-credentials token for a `Device`-role Entra app registration and calls that contract over TLS.
- `DeviceReadinessProbe` and `DeveloperSignatureVerifier` (`Sources/Inventory/`) supply the device-local evidence — AC/battery, free disk space, and a local Developer ID signature/Team ID/notarization check on the currently installed bundle using `SecStaticCode` APIs only, no shell-out.
- `UpdateCandidateAssessor` combines both into `UpdateCandidateEvidence` and calls the existing evaluator; the Updates page in the dashboard shows the real eligible/blocked result and reasons per app.

Two things are still deliberately unimplemented, matching the fail-closed philosophy above:

1. **Device enrollment credential.** `DeviceCredentialStore` (`Sources/Shared/GuardianDeviceCredential.swift`) reads a confidential-client Entra app registration secret from `/Library/Application Support/AppGuardian/device-credential.json`. Provisioning that file (via Endpoint Central or equivalent MDM) is a deployment-time step, same category as the Entra app registration and signing credentials called out below — this repository does not fabricate one. Until it exists, the dashboard reports "Device not enrolled" rather than syncing.
2. **Artifact download and installation.** Because no update artifact is staged, `digestValid` and `packageSignatureValid` are always evaluated as `false` for candidates that require them, and a configured maintenance window (count > 0) fails closed because no window-matching engine exists yet. Automatic installation remains disabled: the helper (`Sources/Helper/main.swift`) currently rejects every operation and has not yet implemented authenticated XPC peer validation, root-owned staging, package validation, post-install verification, audit reporting, or rollback. The agent never calls it — there is no running XPC listener to call. Do not enable an installer path until those checks are independently implemented and security-reviewed.

Build and sign under Xcode on macOS after selecting the organization’s bundle IDs, Developer ID team, deployment target, and hardened-runtime entitlements. The PKG signing and notarization flow is documented in the root README. Credentials and profiles are supplied by the deployment environment, not committed here.