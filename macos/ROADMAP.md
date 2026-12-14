# App Guardian roadmap

## Done
- Silent verified updates (zip/dmg/pkg), root helper, auto-install with grace period, login/wake scans.
- Latest-version sources: App Store, Sparkle, Homebrew cask. App Store/Website hand-off.
- Close-then-update with a user prompt before auto-closing a running app.
- `.pkg` installers (helper only): same-Team Developer ID Installer signature + Gatekeeper notarization, result re-verified.
- Rollback: previous version kept per app; "Restore previous version" in the app row menu.
- Maintenance window and "not during calls" (microphone in use) rules, in Settings or MDM.
- Staged rollout: MDM `RolloutPercent` (stable per-Mac bucket per app version) for auto-installs.
- Build scripts accept `SIGN_IDENTITY`, `INSTALLER_IDENTITY`, `NOTARY_PROFILE` for Developer ID signing/notarization.

- **Console integration** (`apps/api`): the Mac fetches per-app policy (`GET /devices/{id}/policy`) and reports detections,
  installs, failures and rollbacks (`POST /devices/{id}/events`, queued offline). Once a Mac has received policy, auto-install
  needs the app to be `approved` with silent-install on; `blocked`/`pending_review` apps show "Blocked by IT" / "Not approved"
  and can't be installed; ring `critical_security` = no wait, `pilot` = at most 24 h; an admin deadline can only shorten the wait.
  Admins approve/block in the web "My Apps" page (`PUT /applications/{id}/decision`), set rings (`PUT /policies/{id}`),
  and read the fleet trail (`GET /audit-events`) and unapproved report (`GET /compliance/unapproved`).

## Not done yet
1. **Run the signed build.** Needs a Developer ID Application + Installer certificate and notarytool profile.
2. **Deploy and test the console end to end** (Entra app registrations, PostgreSQL, device credential on a Mac).
3. **Vulnerability / end-of-life flags** (CISA KEV, NVD): needs reliable product-to-app mapping to avoid false claims.
4. ~~Web screens~~ done: Activity (audit trail), Compliance (unapproved software with Approve/Block), per-app ring and silent-install editor in My Apps. Live mode only.
5. **Download cache / peer sharing**: needs fleet infrastructure (e.g. S3/CloudFront or a local caching server).
