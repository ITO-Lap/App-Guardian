// ManageEngine Endpoint Central client. Updates are *triggered* in Endpoint Central (its agent
// downloads and installs them, so its schedules, approvals and reporting stay authoritative); this
// service never handles the package itself.
//
// ASSUMPTION: the paths and response shapes below follow Endpoint Central's documented patch REST API
// (/api/1.4/patch/*) as recalled, and have NOT been verified against your server build. Confirm them
// against your instance's API docs and adjust `paths` / `normalizePatch` in this file only.

export interface EndpointCentralConfig {
  baseUrl: string
  authToken: string
  timeoutMs: number
}

import { createHmac, timingSafeEqual } from 'node:crypto'
import { compareVersions, isUpgradeCandidate } from './domain.js'

export interface EndpointCentralPatch {
  patchId: string
  name: string
  severity: string
  vendor: string | null
  version: string | null
  fileName: string | null
}

export type FetchLike = (url: string, init: { method: string; headers: Record<string, string>; body?: string; signal: AbortSignal }) => Promise<{ ok: boolean; status: number; json(): Promise<unknown> }>

const paths = {
  systems: '/api/1.4/patch/allsystems',
  patches: '/api/1.4/patch/allpatches',
  install: '/api/1.4/patch/installpatch',
  // UNVERIFIED: how Endpoint Central serves a patch's installer file. Adjust once confirmed.
  download: '/api/1.4/patch/downloadpatch',
} as const

export function loadEndpointCentralConfig(env: NodeJS.ProcessEnv): EndpointCentralConfig | null {
  const baseUrl = env.EC_BASE_URL?.trim()
  const authToken = env.EC_AUTH_TOKEN?.trim()
  if (!baseUrl || !authToken) return null
  const url = new URL(baseUrl)
  if (url.protocol !== 'https:') throw new Error('EC_BASE_URL must use https')
  return { baseUrl: url.origin + url.pathname.replace(/\/+$/, ''), authToken, timeoutMs: Number(env.EC_TIMEOUT_MS ?? 15_000) }
}

const idPattern = /^[A-Za-z0-9_-]{1,64}$/
export function isValidPatchIds(value: unknown): value is string[] {
  return Array.isArray(value) && value.length > 0 && value.length <= 50 && value.every((id) => typeof id === 'string' && idPattern.test(id))
}

function asText(value: unknown): string | null {
  return typeof value === 'string' && value.trim() ? value.trim() : typeof value === 'number' ? String(value) : null
}

export function normalizePatch(raw: unknown): EndpointCentralPatch | null {
  if (!raw || typeof raw !== 'object') return null
  const r = raw as Record<string, unknown>
  const patchId = asText(r.patch_id ?? r.patchid)
  const name = asText(r.patch_description ?? r.bulletin_id ?? r.patch_name)
  if (!patchId || !idPattern.test(patchId) || !name) return null
  return { patchId, name, severity: asText(r.severity_name ?? r.severity) ?? 'Unrated', vendor: asText(r.vendor_name), version: asText(r.patch_version ?? r.version), fileName: asText(r.file_name ?? r.patch_file_name) }
}

export class EndpointCentralClient {
  constructor(private readonly config: EndpointCentralConfig, private readonly fetchImpl: FetchLike = fetch as unknown as FetchLike, private readonly rawFetch?: typeof fetch) {}

  private async call(method: 'GET' | 'POST', path: string, query: Record<string, string> = {}, body?: unknown): Promise<Record<string, unknown>> {
    const url = new URL(this.config.baseUrl + path)
    for (const [key, value] of Object.entries(query)) url.searchParams.set(key, value)
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), this.config.timeoutMs)
    try {
      const response = await this.fetchImpl(url.toString(), {
        method, signal: controller.signal,
        headers: { Authorization: this.config.authToken, Accept: 'application/json', ...(body ? { 'Content-Type': 'application/json' } : {}) },
        body: body ? JSON.stringify(body) : undefined,
      })
      if (!response.ok) throw new Error(`endpoint_central_http_${response.status}`)
      const parsed = await response.json()
      return parsed && typeof parsed === 'object' ? parsed as Record<string, unknown> : {}
    } finally { clearTimeout(timer) }
  }

  private static list(payload: Record<string, unknown>, key: string): unknown[] {
    const inner = (payload.message_response ?? payload) as Record<string, unknown>
    const value = inner[key]
    return Array.isArray(value) ? value : []
  }

  /** Finds the Endpoint Central resource id for a Mac by hostname (case-insensitive exact match). */
  async findResourceId(hostname: string): Promise<string | null> {
    const payload = await this.call('GET', paths.systems, { search: hostname })
    const wanted = hostname.toLowerCase()
    for (const item of EndpointCentralClient.list(payload, 'allsystems')) {
      const r = item as Record<string, unknown>
      const name = asText(r.resource_name ?? r.computer_name)?.toLowerCase().split('.')[0]
      const id = asText(r.resource_id)
      if (id && idPattern.test(id) && name === wanted.split('.')[0]) return id
    }
    return null
  }

  async listMissingPatches(resourceId: string): Promise<EndpointCentralPatch[]> {
    const payload = await this.call('GET', paths.patches, { resourceid: resourceId, patchstatusfilter: 'missing', platform: 'mac' })
    return EndpointCentralClient.list(payload, 'allpatches').map(normalizePatch).filter((p): p is EndpointCentralPatch => p !== null)
  }

  /** Opens the patch's installer file. The caller streams it onward; the token never leaves this service. */
  async openPackage(patchId: string): Promise<{ ok: boolean; status: number; body: ReadableStream<Uint8Array> | null; length: number | null }> {
    const controller = new AbortController()
    const timer = setTimeout(() => controller.abort(), this.config.timeoutMs)   // covers connect + headers only
    try {
      const url = new URL(this.config.baseUrl + paths.download)
      url.searchParams.set('patchid', patchId)
      const response = await (this.rawFetch ?? fetch)(url.toString(), { headers: { Authorization: this.config.authToken }, signal: controller.signal })
      const length = Number(response.headers.get('content-length'))
      return { ok: response.ok, status: response.status, body: response.body, length: Number.isFinite(length) && length > 0 ? length : null }
    } finally { clearTimeout(timer) }
  }

  async deployPatches(resourceId: string, patchIds: string[]): Promise<void> {
    await this.call('POST', paths.install, {}, { ResourceIDs: [resourceId], PatchIDs: patchIds })
  }
}

// ---- Mac agent delivery -------------------------------------------------------------------------

export interface AppMapping { applicationId: string; bundleId: string; installedVersion: string; matchName: string }
export interface EndpointCentralUpdate { applicationId: string; bundleId: string; patchId: string; version: string; ext: PackageExt }
export type PackageExt = 'pkg' | 'zip' | 'dmg'

function packageExt(fileName: string | null): PackageExt {
  const ext = fileName?.toLowerCase().split('.').pop()
  return ext === 'zip' || ext === 'dmg' ? ext : 'pkg'
}

/** For each approved, mapped app on the device, the newest Endpoint Central patch that upgrades it. */
export function selectUpdates(patches: EndpointCentralPatch[], mappings: AppMapping[]): EndpointCentralUpdate[] {
  const out: EndpointCentralUpdate[] = []
  for (const m of mappings) {
    const needle = m.matchName.toLowerCase()
    let best: EndpointCentralPatch | null = null
    for (const p of patches) {
      if (!p.version || !p.name.toLowerCase().startsWith(needle) || !isUpgradeCandidate(m.installedVersion, p.version)) continue
      try { if (!best || compareVersions(best.version!, p.version) < 0) best = p } catch { /* unparseable version: skip */ }
    }
    if (best) out.push({ applicationId: m.applicationId, bundleId: m.bundleId, patchId: best.patchId, version: best.version!, ext: packageExt(best.fileName) })
  }
  return out
}

// Short-lived, device- and patch-bound download links. The agent downloads with no credentials, so
// the link itself is the capability: HMAC over device|patch|ext|expiry.
export function signDownload(key: string, deviceId: string, patchId: string, ext: PackageExt, expiresAt: number): string {
  return createHmac('sha256', key).update(`${deviceId}|${patchId}|${ext}|${expiresAt}`).digest('base64url')
}

export function verifyDownload(key: string, deviceId: string, patchId: string, ext: string, expiresAt: number, signature: string, now = Date.now()): boolean {
  if (!['pkg', 'zip', 'dmg'].includes(ext) || !Number.isFinite(expiresAt) || expiresAt < now) return false
  const expected = Buffer.from(signDownload(key, deviceId, patchId, ext as PackageExt, expiresAt))
  const given = Buffer.from(signature)
  return expected.length === given.length && timingSafeEqual(expected, given)
}
