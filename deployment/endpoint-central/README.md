# Endpoint Central Deployment

Endpoint Central deploys and schedules the signed App Guardian agent. It does not select or fetch third-party application updates. App Guardian applies the approved-source and update-policy workflow.

## Deployment sequence

1. Build, sign, notarize, staple, and verify the versioned PKG in the organization’s CI pipeline. Replace the placeholder package ID, Team ID, and install paths in scripts only after matching the signed release.
2. Pilot-deploy the PKG to a small Endpoint Central Pilot group. Validate LaunchDaemon ownership/mode, agent launch, XPC peer identity checks, inventory upload, and uninstall behavior before broad rollout.
3. Deploy the optional PPPC profile only for a demonstrated TCC-protected data source. Prefer standard bundle metadata access without Full Disk Access. Explain and scope each PPPC service; never request a broad “full access” grant.
4. Create an Endpoint Central Self Service entry for opening App Guardian or requesting a scan. It must not expose package installation or arbitrary command parameters to end users.
5. Configure a daily inventory scan with jitter and a user-request scan action. Rate-limit check-ins and respect network/power policy. Endpoint Central can trigger a scan but cannot approve an app or bypass artifact validation.
6. Configure custom inventory reporting for serial, hostname, logged-in user, app name, bundle ID, short version, bundle version, install path/source, Team ID, modified timestamp, and scan time. Protect reports as device/user data.
7. Export deployment, scan, and install status to the organization's monitoring/audit retention systems. Compare server audit events with Endpoint Central task logs.

## Package deployment script

Use `deploy-agent.sh` as a parameter-validated starting point. It installs a pre-staged, signed PKG only. Upload the PKG to Endpoint Central's software repository and set its artifact path/hash in the deployment configuration. Do not pass an arbitrary package URL or shell command through a self-service parameter.

## PPPC and self-service

`pppc-profile.template.mobileconfig` is a documentation placeholder, not a deployable profile. Replace identifiers with the final code-signed bundle ID and Team ID, request only a required service, and have MDM/security owners review it. The self-service command template invokes the installed, signed agent by fixed path with a fixed scan action.