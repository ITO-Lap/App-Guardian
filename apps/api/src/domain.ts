export type TrustedSourceType =
  | 'vendor_api'
  | 'vendor_signed_package'
  | 'sparkle'
  | 'microsoft_autoupdate'
  | 'homebrew_cask'

// The macOS agent's ApprovedUpdateSource enum uses camelCase raw values; keep the mapping in one
// place so the wire format and the DB enum can evolve independently.
const agentSourceNames: Record<TrustedSourceType, string> = {
  vendor_api: 'vendorAPI',
  vendor_signed_package: 'signedVendorPackage',
  sparkle: 'sparkle',
  microsoft_autoupdate: 'microsoftAutoUpdate',
  homebrew_cask: 'policyEnabledHomebrewCask',
}

export function toAgentSourceName(sourceType: TrustedSourceType): string {
  return agentSourceNames[sourceType]
}

export interface UpdatePolicy {
  approved: boolean
  sourceApproved: boolean
  silentInstall: boolean
  allowGracefulQuit: boolean
  maintenanceWindowOpen: boolean
  onAcPower: boolean
  batteryPercent: number
  minimumBatteryPercent: number
  freeBytes: number
  minimumFreeBytes: number
  appActive: boolean
  sourceValidationPassed: boolean
}

export type InventoryStatus = 'Current' | 'Update ready' | 'Review required' | 'Blocked'

export interface InventoryDecisionInput {
  classification: 'approved' | 'pending_review' | 'blocked'
  sourceApproved: boolean
  installedVersions: string[]
  latestVersion: string | null
}

const semverPattern = /^v?(\d+)(?:\.(\d+))?(?:\.(\d+))?(?:[.-]([0-9A-Za-z.-]+))?$/

export function compareVersions(left: string, right: string): -1 | 0 | 1 {
  const parse = (version: string): { core: bigint[]; suffix: string | undefined } => {
    const match = semverPattern.exec(version.trim())
    if (!match) throw new Error(`Unsupported version format: ${version}`)
    return { core: [match[1] ?? '0', match[2] ?? '0', match[3] ?? '0'].map((part) => BigInt(part)), suffix: match[4] }
  }
  const a = parse(left)
  const b = parse(right)
  for (let index = 0; index < a.core.length; index += 1) {
    if (a.core[index] !== b.core[index]) return a.core[index]! < b.core[index]! ? -1 : 1
  }
  if (a.suffix === b.suffix) return 0
  if (a.suffix === undefined) return 1
  if (b.suffix === undefined) return -1
  return a.suffix.localeCompare(b.suffix, undefined, { numeric: true }) < 0 ? -1 : 1
}

export function isTrustedSource(type: string, identifier: string, homebrewEnabled = false): type is TrustedSourceType {
  if (!identifier || identifier.length > 512 || /[\r\n]/.test(identifier)) return false
  switch (type) {
    case 'vendor_api':
    case 'vendor_signed_package':
      return isHttpsUrl(identifier)
    case 'sparkle':
      return isHttpsUrl(identifier)
    case 'microsoft_autoupdate':
      return identifier === 'microsoft-autoupdate'
    case 'homebrew_cask':
      return homebrewEnabled && /^[a-z0-9][a-z0-9-]{0,62}$/.test(identifier)
    default:
      return false
  }
}

function isHttpsUrl(value: string): boolean {
  try {
    const url = new URL(value)
    return url.protocol === 'https:' && url.username === '' && url.password === ''
  } catch {
    return false
  }
}

export function maySilentlyInstall(policy: UpdatePolicy): boolean {
  return policy.approved
    && policy.sourceApproved
    && policy.silentInstall
    && policy.sourceValidationPassed
    && policy.maintenanceWindowOpen
    && (policy.onAcPower || policy.batteryPercent >= policy.minimumBatteryPercent)
    && policy.freeBytes >= policy.minimumFreeBytes
    && (!policy.appActive || policy.allowGracefulQuit)
}

export function getInventoryStatus(input: InventoryDecisionInput): InventoryStatus {
  if (input.classification === 'blocked') return 'Blocked'
  if (input.classification !== 'approved' || !input.sourceApproved) return 'Review required'
  if (!input.latestVersion) return 'Review required'
  try {
    return input.installedVersions.some((version) => compareVersions(version, input.latestVersion!) < 0)
      ? 'Update ready'
      : 'Current'
  } catch {
    return 'Review required'
  }
}

export type InventoryInstallSource = 'applications' | 'libraryApplicationSupport' | 'userApplications'

export interface InventoryApplicationInput {
  bundleId: string
  displayName: string
  installedVersion: string
  bundleVersion?: string | null
  installPath: string
  installSource: InventoryInstallSource
  signingTeamId?: string | null
  lastModifiedAt?: string | null
}

const bundleIdPattern = /^[A-Za-z0-9][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9-]*)+$/
const teamIdPattern = /^[A-Z0-9]{10}$/
const installSources: InventoryInstallSource[] = ['applications', 'libraryApplicationSupport', 'userApplications']

// Bundle enumeration on a compromised or misconfigured device is untrusted input; reject anything
// that doesn't look like a real app bundle before it reaches a SQL statement or an audit record.
export function isValidInventoryApplication(app: unknown): app is InventoryApplicationInput {
  if (typeof app !== 'object' || app === null) return false
  const value = app as Record<string, unknown>
  if (typeof value.bundleId !== 'string' || value.bundleId.length === 0 || value.bundleId.length > 255 || !bundleIdPattern.test(value.bundleId)) return false
  if (typeof value.displayName !== 'string' || value.displayName.length === 0 || value.displayName.length > 255) return false
  if (typeof value.installedVersion !== 'string' || value.installedVersion.length === 0 || value.installedVersion.length > 64) return false
  if (value.bundleVersion !== undefined && value.bundleVersion !== null && (typeof value.bundleVersion !== 'string' || value.bundleVersion.length > 64)) return false
  if (typeof value.installPath !== 'string' || value.installPath.length === 0 || value.installPath.length > 1024 || /[\r\n]/.test(value.installPath)) return false
  if (!installSources.includes(value.installSource as InventoryInstallSource)) return false
  if (value.signingTeamId !== undefined && value.signingTeamId !== null && (typeof value.signingTeamId !== 'string' || !teamIdPattern.test(value.signingTeamId))) return false
  if (value.lastModifiedAt !== undefined && value.lastModifiedAt !== null && (typeof value.lastModifiedAt !== 'string' || Number.isNaN(Date.parse(value.lastModifiedAt)))) return false
  return true
}

const serialNumberPattern = /^[A-Za-z0-9][A-Za-z0-9-]{0,63}$/

export interface DeviceInventorySyncInput {
  serialNumber: string
  hostname: string
  currentUserName?: string | null
  osVersion?: string | null
  agentVersion?: string | null
  scannedAt: string
  applications: InventoryApplicationInput[]
}

export function isValidDeviceInventorySync(payload: unknown): payload is DeviceInventorySyncInput {
  if (typeof payload !== 'object' || payload === null) return false
  const value = payload as Record<string, unknown>
  if (typeof value.serialNumber !== 'string' || !serialNumberPattern.test(value.serialNumber)) return false
  if (typeof value.hostname !== 'string' || value.hostname.length === 0 || value.hostname.length > 255) return false
  if (typeof value.scannedAt !== 'string' || Number.isNaN(Date.parse(value.scannedAt))) return false
  if (!Array.isArray(value.applications) || value.applications.length > 2000) return false
  return value.applications.every((app) => isValidInventoryApplication(app))
}

// Only surface a device's discovered app as an "update candidate" when the fleet-latest
// version is actually newer than what's installed; unparseable versions fail closed (excluded).
export function isUpgradeCandidate(installedVersion: string, latestVersion: string): boolean {
  try {
    return compareVersions(installedVersion, latestVersion) < 0
  } catch {
    return false
  }
}
// ---- Device-reported events (installs, failures, rollbacks) -------------------------------------

export type AuditAction = 'recommendation' | 'install' | 'failure' | 'rollback' | 'deferral'
export type AuditOutcome = 'started' | 'succeeded' | 'failed' | 'denied' | 'skipped'

const deviceEventMap: Record<string, { action: AuditAction; outcome: AuditOutcome }> = {
  detected: { action: 'recommendation', outcome: 'succeeded' },
  'auto-install': { action: 'install', outcome: 'succeeded' },
  'manual-install': { action: 'install', outcome: 'succeeded' },
  failed: { action: 'failure', outcome: 'failed' },
  rollback: { action: 'rollback', outcome: 'succeeded' },
  skipped: { action: 'deferral', outcome: 'skipped' },
}

export interface DeviceEventInput {
  event: string
  bundleId: string
  appName: string
  detail: string
  occurredAt: string
}

export function isValidDeviceEvent(value: unknown): value is DeviceEventInput {
  if (typeof value !== 'object' || value === null) return false
  const e = value as Record<string, unknown>
  return typeof e.event === 'string' && Object.hasOwn(deviceEventMap, e.event)
    && typeof e.bundleId === 'string' && bundleIdPattern.test(e.bundleId) && e.bundleId.length <= 255
    && typeof e.appName === 'string' && e.appName.length > 0 && e.appName.length <= 255
    && typeof e.detail === 'string' && e.detail.length <= 1000
    && typeof e.occurredAt === 'string' && !Number.isNaN(Date.parse(e.occurredAt))
}

export function isValidDeviceEventBatch(payload: unknown): payload is { events: DeviceEventInput[] } {
  if (typeof payload !== 'object' || payload === null) return false
  const events = (payload as { events?: unknown }).events
  return Array.isArray(events) && events.length > 0 && events.length <= 50 && events.every(isValidDeviceEvent)
}

export function auditForDeviceEvent(event: string): { action: AuditAction; outcome: AuditOutcome } {
  const mapped = deviceEventMap[event]
  if (!mapped) throw new Error('Unsupported device event')
  return mapped
}

// ---- Administrator changes -----------------------------------------------------------------------

export type Classification = 'approved' | 'pending_review' | 'blocked'
export type UpdateRing = 'pilot' | 'broad' | 'critical_security'

export function isClassification(value: unknown): value is Classification {
  return value === 'approved' || value === 'pending_review' || value === 'blocked'
}

export interface PolicyChangeInput { ring: UpdateRing; silentInstall: boolean; deadlineAt: string | null }

export function isValidPolicyChange(value: unknown): value is PolicyChangeInput {
  if (typeof value !== 'object' || value === null) return false
  const v = value as Record<string, unknown>
  return (v.ring === 'pilot' || v.ring === 'broad' || v.ring === 'critical_security')
    && typeof v.silentInstall === 'boolean'
    && (v.deadlineAt === null || (typeof v.deadlineAt === 'string' && !Number.isNaN(Date.parse(v.deadlineAt))))
}
