import 'dotenv/config'
import cors from 'cors'
import express, { type NextFunction, type Request, type Response } from 'express'
import rateLimit from 'express-rate-limit'
import helmet from 'helmet'
import { createRemoteJWKSet, jwtVerify } from 'jose'
import { Pool } from 'pg'
import { compareVersions, getInventoryStatus, isUpgradeCandidate, isValidDeviceInventorySync, toAgentSourceName, type TrustedSourceType } from './domain.js'

const requiredEnv = ['DATABASE_URL', 'ENTRA_TENANT_ID', 'ENTRA_API_AUDIENCE'] as const
for (const name of requiredEnv) {
  if (!process.env[name]) throw new Error(`Missing required environment variable: ${name}`)
}

const tenantId = process.env.ENTRA_TENANT_ID!
const audience = process.env.ENTRA_API_AUDIENCE!
const issuer = `https://login.microsoftonline.com/${tenantId}/v2.0`
const jwks = createRemoteJWKSet(new URL(`https://login.microsoftonline.com/${tenantId}/discovery/v2.0/keys`))
const pool = new Pool({ connectionString: process.env.DATABASE_URL, ssl: process.env.DATABASE_SSL === 'require' ? { rejectUnauthorized: true } : undefined, max: 15, idleTimeoutMillis: 30_000 })
const app = express()

type Role = 'Admin' | 'Helpdesk' | 'Auditor' | 'EndUser' | 'Device'
type Identity = { subject: string; entraTenantId: string; roles: Role[] }
declare global { namespace Express { interface Request { identity?: Identity; tenantUuid?: string } } }

app.disable('x-powered-by')
app.set('trust proxy', process.env.TRUST_PROXY === 'true' ? 1 : false)
app.use(helmet({ contentSecurityPolicy: { directives: { defaultSrc: ["'none'"], frameAncestors: ["'none'"], baseUri: ["'none'"] } } }))
app.use(cors({ origin: process.env.WEB_ORIGIN?.split(',') ?? false, methods: ['GET', 'POST', 'PUT'], allowedHeaders: ['Authorization', 'Content-Type'] }))
// A full-fleet inventory sync from a device with many discovered apps exceeds a tight body limit.
app.use(express.json({ limit: '1mb', strict: true }))
app.use(rateLimit({ windowMs: 60_000, limit: 120, standardHeaders: 'draft-7', legacyHeaders: false }))

function authenticate(req: Request, res: Response, next: NextFunction) {
  const token = req.header('authorization')?.match(/^Bearer (.+)$/i)?.[1]
  if (!token) return res.status(401).json({ error: 'unauthorized' })
  void jwtVerify(token, jwks, { issuer, audience }).then(({ payload }) => {
    const tokenTenant = typeof payload.tid === 'string' ? payload.tid : ''
    const subject = typeof payload.oid === 'string' ? payload.oid : typeof payload.sub === 'string' ? payload.sub : ''
    const roles = Array.isArray(payload.roles) ? payload.roles.filter((role): role is Role => ['Admin', 'Helpdesk', 'Auditor', 'EndUser', 'Device'].includes(String(role))) : []
    if (tokenTenant !== tenantId || !subject || roles.length === 0) return res.status(403).json({ error: 'forbidden' })
    req.identity = { subject, entraTenantId: tokenTenant, roles }
    next()
  }).catch(() => res.status(401).json({ error: 'unauthorized' }))
}

function requireRole(...allowed: Role[]) {
  return (req: Request, res: Response, next: NextFunction) => {
    if (!req.identity || !req.identity.roles.some((role) => allowed.includes(role))) return res.status(403).json({ error: 'forbidden' })
    next()
  }
}

async function resolveTenant(req: Request, res: Response, next: NextFunction) {
  try {
    const result = await pool.query<{ id: string }>('SELECT id FROM tenants WHERE entra_tenant_id = $1', [req.identity!.entraTenantId])
    if (!result.rows[0]) return res.status(403).json({ error: 'tenant_not_provisioned' })
    req.tenantUuid = result.rows[0].id
    next()
  } catch (error) { next(error) }
}

app.get('/api/v1/health', (_req, res) => res.json({ status: 'ok' }))
app.get('/api/v1/portal', authenticate, requireRole('Admin', 'Helpdesk', 'Auditor', 'EndUser'), resolveTenant, async (req, res, next) => {
  try {
    const [fleet, inventory, updateCount, criticalCount, apps, events] = await Promise.all([
      pool.query<{ devices: string; compliant: string; non_compliant: string; warnings: string }>(`WITH device_health AS (SELECT d.id, count(ai.id) FILTER (WHERE a.classification = 'approved') AS approved_apps, count(ai.id) FILTER (WHERE a.classification = 'approved' AND au.version IS NOT NULL AND ai.installed_version <> au.version) AS outdated_apps, count(ai.id) FILTER (WHERE a.classification = 'blocked') AS blocked_apps, bool_or(d.last_scan_at IS NULL OR d.last_scan_at < now() - interval '24 hours' OR d.scan_state = 'failed') AS warning FROM devices d LEFT JOIN app_inventory ai ON ai.device_id = d.id LEFT JOIN applications a ON a.id = ai.application_id AND a.tenant_id = d.tenant_id LEFT JOIN LATERAL (SELECT version FROM available_updates WHERE application_id = a.id ORDER BY published_at DESC NULLS LAST, created_at DESC LIMIT 1) au ON true WHERE d.tenant_id = $1 GROUP BY d.id) SELECT count(*)::text AS devices, count(*) FILTER (WHERE approved_apps > 0 AND outdated_apps = 0 AND blocked_apps = 0 AND NOT coalesce(warning, false))::text AS compliant, count(*) FILTER (WHERE outdated_apps > 0 OR blocked_apps > 0)::text AS non_compliant, count(*) FILTER (WHERE warning)::text AS warnings FROM device_health`, [req.tenantUuid]),
      pool.query<{ current_count: string; total_count: string }>(`SELECT count(DISTINCT ai.application_id) FILTER (WHERE au.version IS NULL OR ai.installed_version = au.version)::text AS current_count, count(DISTINCT ai.application_id)::text AS total_count FROM app_inventory ai JOIN devices d ON d.id = ai.device_id JOIN applications a ON a.id = ai.application_id AND a.tenant_id = d.tenant_id LEFT JOIN LATERAL (SELECT version FROM available_updates WHERE application_id = a.id ORDER BY published_at DESC NULLS LAST, created_at DESC LIMIT 1) au ON true WHERE d.tenant_id = $1 AND a.classification = 'approved'`, [req.tenantUuid]),
      pool.query<{ count: string }>(`SELECT count(DISTINCT ai.application_id)::text AS count FROM app_inventory ai JOIN devices d ON d.id = ai.device_id JOIN applications a ON a.id = ai.application_id AND a.tenant_id = d.tenant_id JOIN LATERAL (SELECT version FROM available_updates WHERE application_id = a.id ORDER BY published_at DESC NULLS LAST, created_at DESC LIMIT 1) au ON true WHERE d.tenant_id = $1 AND a.classification = 'approved' AND ai.installed_version <> au.version`, [req.tenantUuid]),
      pool.query<{ count: string }>(`SELECT count(*)::text AS count FROM applications WHERE tenant_id = $1 AND classification = 'blocked'`, [req.tenantUuid]),
      pool.query<{ id: string; display_name: string; bundle_id: string; installed_version: string; latest_version: string | null; source_type: string | null }>(`SELECT a.id, a.display_name, a.bundle_id, max(ai.installed_version) AS installed_version, max(au.version) AS latest_version, max(us.source_type::text) AS source_type FROM applications a JOIN app_inventory ai ON ai.application_id = a.id JOIN devices d ON d.id = ai.device_id LEFT JOIN trusted_update_sources us ON us.application_id = a.id AND us.enabled = true LEFT JOIN LATERAL (SELECT version FROM available_updates WHERE application_id = a.id ORDER BY published_at DESC NULLS LAST, created_at DESC LIMIT 1) au ON true WHERE a.tenant_id = $1 AND a.classification = 'approved' GROUP BY a.id ORDER BY a.display_name LIMIT 12`, [req.tenantUuid]),
      pool.query<{ id: string; action: string; subject_type: string; outcome: string; created_at: Date }>(`SELECT id, action::text, subject_type, outcome, created_at FROM audit_events WHERE tenant_id = $1 ORDER BY created_at DESC LIMIT 3`, [req.tenantUuid]),
    ])
    const total = Number(inventory.rows[0]?.total_count ?? 0)
    const current = Number(inventory.rows[0]?.current_count ?? 0)
    res.json({
      score: total === 0 ? 0 : Math.round(current / total * 100),
      scanned: total,
      updates: Number(updateCount.rows[0]?.count ?? 0),
      risks: Number(criticalCount.rows[0]?.count ?? 0),
      devices: Number(fleet.rows[0]?.devices ?? 0),
      compliantDevices: Number(fleet.rows[0]?.compliant ?? 0),
      nonCompliantDevices: Number(fleet.rows[0]?.non_compliant ?? 0),
      warningDevices: Number(fleet.rows[0]?.warnings ?? 0),
      products: apps.rows.map((item) => ({ id: item.id, name: item.display_name, version: item.installed_version, latest: item.latest_version ?? item.installed_version, risk: 'Low', mark: item.display_name.slice(0, 2).toUpperCase(), tone: 'generic', note: `${item.source_type ?? 'Approved source'} · ${item.bundle_id}` })),
      activity: events.rows.map((item) => ({ id: item.id, title: `${item.action.replaceAll('_', ' ')} · ${item.subject_type}`, detail: `Outcome: ${item.outcome}`, time: item.created_at.toISOString() })),
    })
  } catch (error) { next(error) }
})

app.get('/api/v1/devices', authenticate, requireRole('Admin', 'Helpdesk', 'Auditor'), resolveTenant, async (req, res, next) => {
  try {
    const result = await pool.query<{
      id: string
      serial_number: string
      hostname: string
      current_user_name: string | null
      os_version: string | null
      agent_version: string | null
      last_seen_at: Date | null
      last_scan_at: Date | null
      scan_state: string
      application_count: string
    }>(
      `SELECT d.id, d.serial_number, d.hostname, d.current_user_name, d.os_version, d.agent_version,
              d.last_seen_at, d.last_scan_at, d.scan_state, count(ai.id)::text AS application_count
       FROM devices d
       LEFT JOIN app_inventory ai ON ai.device_id = d.id
       WHERE d.tenant_id = $1
       GROUP BY d.id
       ORDER BY d.last_seen_at DESC NULLS LAST, d.hostname`,
      [req.tenantUuid],
    )
    res.json({ items: result.rows.map((device) => ({
      id: device.id,
      serialNumber: device.serial_number,
      hostname: device.hostname,
      currentUserName: device.current_user_name,
      osVersion: device.os_version,
      agentVersion: device.agent_version,
      lastSeenAt: device.last_seen_at,
      lastScanAt: device.last_scan_at,
      scanState: device.scan_state,
      applicationCount: Number(device.application_count),
    })) })
  } catch (error) { next(error) }
})

app.get('/api/v1/devices/:deviceId', authenticate, requireRole('Admin', 'Helpdesk', 'Auditor'), resolveTenant, async (req, res, next) => {
  try {
    const deviceResult = await pool.query<{
      id: string
      serial_number: string
      hostname: string
      current_user_name: string | null
      os_version: string | null
      agent_version: string | null
      last_seen_at: Date | null
      last_scan_at: Date | null
      scan_state: string
    }>(
      `SELECT id, serial_number, hostname, current_user_name, os_version, agent_version, last_seen_at, last_scan_at, scan_state
       FROM devices WHERE id = $1 AND tenant_id = $2`,
      [req.params.deviceId, req.tenantUuid],
    )
    const device = deviceResult.rows[0]
    if (!device) return res.status(404).json({ error: 'device_not_found' })

    const inventoryResult = await pool.query<{
      application_id: string
      bundle_id: string
      display_name: string
      vendor: string | null
      classification: 'approved' | 'pending_review' | 'blocked'
      source_approved: boolean
      installed_version: string
      latest_version: string | null
      install_path: string
      install_source: string
      signing_team_id: string | null
      last_modified_at: Date | null
    }>(
      `SELECT a.id AS application_id, a.bundle_id, a.display_name, a.vendor, a.classification::text AS classification,
              coalesce(us.enabled, false) AS source_approved, ai.installed_version, au.version AS latest_version,
              ai.install_path, ai.install_source, ai.signing_team_id, ai.last_modified_at
       FROM app_inventory ai
       JOIN applications a ON a.id = ai.application_id AND a.tenant_id = $2
       LEFT JOIN trusted_update_sources us ON us.application_id = a.id
       LEFT JOIN LATERAL (
         SELECT version FROM available_updates WHERE application_id = a.id
         ORDER BY published_at DESC NULLS LAST, created_at DESC LIMIT 1
       ) au ON true
       WHERE ai.device_id = $1
       ORDER BY a.display_name, ai.install_path`,
      [device.id, req.tenantUuid],
    )

    res.json({
      ...{
        id: device.id,
        serialNumber: device.serial_number,
        hostname: device.hostname,
        currentUserName: device.current_user_name,
        osVersion: device.os_version,
        agentVersion: device.agent_version,
        lastSeenAt: device.last_seen_at,
        lastScanAt: device.last_scan_at,
        scanState: device.scan_state,
        applicationCount: inventoryResult.rows.length,
      },
      applications: inventoryResult.rows.map((item) => {
        const status = getInventoryStatus({ classification: item.classification, sourceApproved: item.source_approved, installedVersions: [item.installed_version], latestVersion: item.latest_version })
        return {
          id: item.application_id,
          name: item.display_name,
          vendor: item.vendor ?? 'Unknown vendor',
          bundleId: item.bundle_id,
          version: item.installed_version,
          latest: item.latest_version ?? '—',
          status,
          ownerStatus: item.classification === 'approved' ? 'Approved' : item.classification === 'blocked' ? 'Blocked' : 'Pending review',
          risk: 'Unknown',
          devices: 1,
          ring: 'Unassigned',
          mark: item.display_name.slice(0, 2).toUpperCase(),
          tone: 'generic',
          note: item.source_approved ? 'Administrator-approved source' : 'No approved update source',
          installPath: item.install_path,
          installSource: item.install_source,
          signingTeamId: item.signing_team_id,
          lastModifiedAt: item.last_modified_at,
        }
      }),
    })
  } catch (error) { next(error) }
})

app.get('/api/v1/applications', authenticate, requireRole('Admin', 'Helpdesk', 'Auditor'), resolveTenant, async (req, res, next) => {
  try {
    const classification = typeof req.query.classification === 'string' ? req.query.classification : null
    if (classification && !['approved', 'pending_review', 'blocked'].includes(classification)) return res.status(400).json({ error: 'invalid_classification' })
    const result = await pool.query<{ id: string; bundle_id: string; display_name: string; vendor: string | null; classification: 'approved' | 'pending_review' | 'blocked'; source_approved: boolean; installed_versions: string[]; latest_version: string | null; device_count: string; ring: string | null }>(`SELECT a.id, a.bundle_id, a.display_name, a.vendor, a.classification::text AS classification, coalesce(us.enabled, false) AS source_approved, coalesce(array_agg(DISTINCT ai.installed_version) FILTER (WHERE d.id IS NOT NULL AND ai.installed_version IS NOT NULL), ARRAY[]::text[]) AS installed_versions, au.version AS latest_version, count(DISTINCT d.id)::text AS device_count, up.ring::text AS ring FROM applications a LEFT JOIN app_inventory ai ON ai.application_id = a.id LEFT JOIN devices d ON d.id = ai.device_id AND d.tenant_id = a.tenant_id LEFT JOIN trusted_update_sources us ON us.application_id = a.id LEFT JOIN update_policies up ON up.application_id = a.id LEFT JOIN LATERAL (SELECT version FROM available_updates WHERE application_id = a.id ORDER BY published_at DESC NULLS LAST, created_at DESC LIMIT 1) au ON true WHERE a.tenant_id = $1 AND ($2::text IS NULL OR a.classification::text = $2) GROUP BY a.id, us.enabled, au.version, up.ring ORDER BY a.display_name LIMIT 100`, [req.tenantUuid, classification])
    res.json({ items: result.rows.map((item) => {
      const versions = item.installed_versions.sort((left, right) => {
        try { return compareVersions(right, left) } catch { return right.localeCompare(left, undefined, { numeric: true }) }
      })
      const installedVersion = versions[0] ?? 'unknown'
      const status = getInventoryStatus({ classification: item.classification, sourceApproved: item.source_approved, installedVersions: versions, latestVersion: item.latest_version })
      return {
        id: item.id,
        name: item.display_name,
        vendor: item.vendor ?? 'Unknown vendor',
        bundleId: item.bundle_id,
        version: installedVersion,
        latest: item.latest_version ?? '—',
        status,
        ownerStatus: item.classification === 'approved' ? 'Approved' : item.classification === 'blocked' ? 'Blocked' : 'Pending review',
        risk: 'Unknown',
        devices: Number(item.device_count),
        ring: item.ring ?? 'Unassigned',
        mark: item.display_name.slice(0, 2).toUpperCase(),
        tone: 'generic',
        note: item.source_approved ? 'Administrator-approved source' : 'No approved update source',
      }
    }) })
  } catch (error) { next(error) }
})

app.put('/api/v1/devices/inventory', authenticate, requireRole('Device'), resolveTenant, async (req, res, next) => {
  if (!isValidDeviceInventorySync(req.body)) return res.status(400).json({ error: 'invalid_payload' })
  const sync = req.body
  const client = await pool.connect()
  try {
    await client.query('BEGIN')
    const deviceResult = await client.query<{ id: string }>(
      `INSERT INTO devices (tenant_id, serial_number, hostname, current_user_name, os_version, agent_version, last_seen_at, last_scan_at, scan_state)
       VALUES ($1, $2, $3, $4, $5, $6, now(), $7, 'succeeded')
       ON CONFLICT (tenant_id, serial_number) DO UPDATE SET
         hostname = excluded.hostname,
         current_user_name = excluded.current_user_name,
         os_version = excluded.os_version,
         agent_version = excluded.agent_version,
         last_seen_at = now(),
         last_scan_at = excluded.last_scan_at,
         scan_state = 'succeeded',
         updated_at = now()
       RETURNING id`,
      [req.tenantUuid, sync.serialNumber, sync.hostname, sync.currentUserName ?? null, sync.osVersion ?? null, sync.agentVersion ?? null, sync.scannedAt],
    )
    const deviceId = deviceResult.rows[0]!.id

    const applications: { applicationId: string; bundleId: string; classification: 'approved' | 'pending_review' | 'blocked' }[] = []
    const keptInstallPaths: string[] = []
    for (const app of sync.applications) {
      const applicationResult = await client.query<{ id: string; classification: 'approved' | 'pending_review' | 'blocked' }>(
        `INSERT INTO applications (tenant_id, bundle_id, display_name)
         VALUES ($1, $2, $3)
         ON CONFLICT (tenant_id, bundle_id) DO UPDATE SET display_name = excluded.display_name
         RETURNING id, classification::text AS classification`,
        [req.tenantUuid, app.bundleId, app.displayName],
      )
      const application = applicationResult.rows[0]!
      await client.query(
        `INSERT INTO app_inventory (device_id, application_id, installed_version, bundle_version, install_path, install_source, signing_team_id, last_modified_at, last_seen_at)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, now())
         ON CONFLICT (device_id, application_id, install_path) DO UPDATE SET
           installed_version = excluded.installed_version,
           bundle_version = excluded.bundle_version,
           install_source = excluded.install_source,
           signing_team_id = excluded.signing_team_id,
           last_modified_at = excluded.last_modified_at,
           last_seen_at = now()`,
        [deviceId, application.id, app.installedVersion, app.bundleVersion ?? null, app.installPath, app.installSource, app.signingTeamId ?? null, app.lastModifiedAt ?? null],
      )
      keptInstallPaths.push(app.installPath)
      applications.push({ applicationId: application.id, bundleId: app.bundleId, classification: application.classification })
    }

    await client.query(
      `DELETE FROM app_inventory WHERE device_id = $1 AND NOT (install_path = ANY($2::text[]))`,
      [deviceId, keptInstallPaths],
    )
    await client.query(
      `INSERT INTO audit_events (tenant_id, actor_id, actor_role, action, subject_type, subject_id, device_id, outcome, details)
       VALUES ($1, $2, 'Device', 'scan', 'device', $3, $3, 'succeeded', $4)`,
      [req.tenantUuid, req.identity!.subject, deviceId, JSON.stringify({ applicationCount: applications.length })],
    )
    await client.query('COMMIT')
    res.json({ deviceId, applications })
  } catch (error) {
    await client.query('ROLLBACK')
    next(error)
  } finally {
    client.release()
  }
})

app.get('/api/v1/devices/:deviceId/update-candidates', authenticate, requireRole('Device', 'Admin', 'Helpdesk', 'Auditor'), resolveTenant, async (req, res, next) => {
  try {
    const deviceCheck = await pool.query('SELECT id FROM devices WHERE id = $1 AND tenant_id = $2', [req.params.deviceId, req.tenantUuid])
    if (!deviceCheck.rows[0]) return res.status(404).json({ error: 'device_not_found' })

    const result = await pool.query<{
      application_id: string
      available_update_id: string
      bundle_id: string
      installed_version: string
      latest_version: string
      source_type: TrustedSourceType
      source_enabled: boolean
      silent_install: boolean
      allow_graceful_quit: boolean
      minimum_battery_percent: number
      minimum_free_bytes: string
      maintenance_windows: unknown[]
      expected_team_ids: string[]
      artifact_digest_sha256: string | null
    }>(
      `SELECT DISTINCT ON (a.id)
         a.id AS application_id, au.id AS available_update_id, a.bundle_id, ai.installed_version, au.version AS latest_version,
         us.source_type::text AS source_type, us.enabled AS source_enabled,
         coalesce(up.silent_install, false) AS silent_install, coalesce(up.allow_graceful_quit, false) AS allow_graceful_quit,
         coalesce(up.minimum_battery_percent, 50) AS minimum_battery_percent, coalesce(up.minimum_free_bytes, 2147483648) AS minimum_free_bytes,
         coalesce(up.maintenance_windows, '[]'::jsonb) AS maintenance_windows, a.expected_team_ids, au.artifact_digest_sha256
       FROM app_inventory ai
       JOIN applications a ON a.id = ai.application_id
       JOIN trusted_update_sources us ON us.application_id = a.id
       LEFT JOIN update_policies up ON up.application_id = a.id
       JOIN LATERAL (SELECT id, version, artifact_digest_sha256 FROM available_updates WHERE application_id = a.id ORDER BY published_at DESC NULLS LAST, created_at DESC LIMIT 1) au ON true
       WHERE ai.device_id = $1 AND a.tenant_id = $2 AND a.classification = 'approved' AND us.enabled = true
       ORDER BY a.id, ai.last_seen_at DESC`,
      [req.params.deviceId, req.tenantUuid],
    )

    const items = result.rows
      .filter((row) => isUpgradeCandidate(row.installed_version, row.latest_version))
      .map((row) => ({
        applicationId: row.application_id,
        availableUpdateId: row.available_update_id,
        bundleId: row.bundle_id,
        installedVersion: row.installed_version,
        targetVersion: row.latest_version,
        source: toAgentSourceName(row.source_type),
        sourcePolicyApproved: row.source_enabled,
        appPolicyApproved: true,
        silentInstallAllowed: row.silent_install,
        allowGracefulQuit: row.allow_graceful_quit,
        minimumBatteryPercent: row.minimum_battery_percent,
        minimumFreeBytes: Number(row.minimum_free_bytes),
        maintenanceWindowCount: Array.isArray(row.maintenance_windows) ? row.maintenance_windows.length : 0,
        expectedTeamIds: row.expected_team_ids,
        digestRequired: row.artifact_digest_sha256 !== null,
        artifactDigestSha256: row.artifact_digest_sha256 ?? undefined,
      }))
    res.json({ items })
  } catch (error) { next(error) }
})

app.use((error: unknown, _req: Request, res: Response, _next: NextFunction) => {
  console.error('request_failed', error instanceof Error ? error.message : 'unknown')
  res.status(500).json({ error: 'internal_error' })
})

const port = Number(process.env.PORT ?? 4000)
const server = app.listen(port, () => console.info(`App Guardian API listening on ${port}`))
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => server.close(() => void pool.end()))