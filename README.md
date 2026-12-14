# App Guardian

App Guardian is an enterprise Mac application inventory and verified-update platform. This repository is the first implementation increment: an Overview/My Apps portal, REST/OpenAPI and PostgreSQL contracts, Entra-protected API foundation, macOS agent boundaries, and Endpoint Central deployment guidance. The privileged install pipeline, admin workflows, and the remaining portal sections are staged for subsequent increments; the current native helper does not install packages.

## Monorepo

- `apps/web` — React, TypeScript, Vite, Tailwind CSS, and Lucide icons.
- `apps/api` — TypeScript/Express API, Entra JWT validation, role gates, PostgreSQL access, and domain tests.
- `database/migrations` — relational schema and append-only audit enforcement.
- `api/openapi.yaml` — REST API contract.
- `macos` — SwiftUI agent, inventory scanner, typed XPC contract, and helper/LaunchDaemon skeleton.
- `docs/architecture.md` — component boundaries, update states, trust rules, roles, and data-mode contract.
- `deployment/endpoint-central` — deployment checklist and sample scripts/profile template.

## Local development

Prerequisites: Node.js 20+, npm 10+, PostgreSQL 15+, and (to build or sign native components) Xcode on macOS.

```sh
npm install
npm run dev
```

Open the App Guardian portal at `http://127.0.0.1:5173`. It starts in Live mode and shows no fleet data until the API connects; use the explicit Sample data control to see illustrative records. Use the IPv4 URL because another local development app may claim IPv6 `localhost` on the same port. Live mode requires an explicit `VITE_API_BASE_URL` and never falls back to sample data.

To run the API, provision PostgreSQL, apply `database/migrations/0001_initial.sql`, create a tenant row linked to your Entra tenant, and configure the API audience and app roles. Copy `.env.example` to `apps/api/.env`; its isolated local API port is `4001` to avoid collisions with other development servers. Copy the portal variables from `.env.example` to `apps/web/.env.local`, then start the API with `npm run dev:api`. The interactive web app registration needs the API scope and an authorized `Admin`, `Helpdesk`, or `Auditor` role for device inventory. The agent uses a separate confidential Device-role registration and must be provisioned with its device credential at `/Library/Application Support/AppGuardian/device-credential.json` by MDM before it can upload scans. Never commit local environment files or secrets.

The agent uploads each scan with `PUT /api/v1/devices/inventory`. The web portal lists those tenant-scoped Macs through `GET /api/v1/devices` and reads the selected Mac's exact installed-app versions from `GET /api/v1/devices/{deviceId}`. A Mac appears only after it has a valid enrollment credential, has completed a scan, and successfully synced to the configured App Guardian API. The web app does not directly connect to the Mac agent; both use the same tenant-scoped API.

## Build and tests

```sh
npm run build
npm test
```

The initial domain tests cover numeric version ordering, trusted-source constraints, silent-update policy gates, and classification of current/update-ready/review/blocked inventory. The database-backed API requires a configured Entra tenant and PostgreSQL to serve live tenant data. The fleet inventory endpoint is currently limited to Admin, Helpdesk, and Auditor until Entra user-to-device assignment is implemented; enabling End User inventory without that mapping would expose other users' installed-app records.

## macOS signing and notarization

Signing is intentionally not simulated. Create Apple Developer ID Application and Developer ID Installer certificates, configure the appropriate hardened runtime/entitlements, sign the agent and helper with the same designated team, sign the product archive, submit for notarization, staple the ticket, and verify the final PKG on a clean supported macOS version. Store credentials in the CI secret manager; never commit them. Keep the LaunchDaemon plist, helper executable, and XPC Mach service identifiers aligned with the signed bundle. See `macos/README.md` for the implementation boundary.

## Endpoint Central

Use the deployment sequence and templates in `deployment/endpoint-central/README.md`. Endpoint Central deploys the signed PKG, manages profiles and scan schedules, and can trigger agent commands through a narrowly defined enrollment/scan interface. App Guardian remains responsible for application allowlisting, trusted sources, validation, user deferral UX, and audit/reporting.

## Security model

The web UI never executes commands. The API authenticates Entra JWTs and enforces roles and tenant scoping. The root helper will expose only typed operations over XPC and must independently verify approved artifact metadata. No arbitrary shell, AI-generated download URL, or general “full disk access” permission is part of this design. PPPC is an MDM-delivered, least-privilege exception only when a specific TCC-protected scan capability requires it. Every state-changing operation must be written to `audit_events`.

**Production readiness gates:** configure tenant/app registrations, private database/networking, TLS, migrations and backups, rate/abuse monitoring, secure secret rotation, signed/notarized binaries, Endpoint Central test policies, accessibility review, and macOS integration tests before rollout. The screens outside Overview and My Apps, Entra user-to-device assignment, end-user-scoped self-service inventory, update execution, admin approval UI, WebSocket updates, and AI provider integration are not yet implemented.




<img width="1278" height="843" alt="Screenshot 2026-12-14 at 6 43 17 PM" src="https://github.com/user-attachments/assets/e978378a-93fc-44ba-bfdd-a02b3b0c20d8" />


<img width="434" height="500" alt="Screenshot 2026-12-14 at 6 01 17 PM" src="https://github.com/user-attachments/assets/6b15f94c-60ca-4008-935c-57dc63afd03e" />
