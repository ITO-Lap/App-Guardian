// ManageEngine Endpoint Central client. Updates are *triggered* in Endpoint Central (its agent
// downloads and installs them, so its schedules, approvals and reporting stay authoritative); this
// service never handles the package itself.
//
// ASSUMPTION: the paths and response shapes below follow Endpoint Central's documented patch REST API
// (/api/1.4/patch/*) as recalled, and have NOT been verified against your server build. Confirm them
// against your instance's API docs and adjust `paths` / `normalizePatch` in this file only.
import { createHmac, timingSafeEqual } from 'node:crypto';
import { compareVersions, isUpgradeCandidate } from './domain.js';
const paths = {
    systems: '/api/1.4/patch/allsystems',
    patches: '/api/1.4/patch/allpatches',
    install: '/api/1.4/patch/installpatch',
    // UNVERIFIED: how Endpoint Central serves a patch's installer file. Adjust once confirmed.
    download: '/api/1.4/patch/downloadpatch',
};
export function loadEndpointCentralConfig(env) {
    const baseUrl = env.EC_BASE_URL?.trim();
    const authToken = env.EC_AUTH_TOKEN?.trim();
    if (!baseUrl || !authToken)
        return null;
    const url = new URL(baseUrl);
    if (url.protocol !== 'https:')
        throw new Error('EC_BASE_URL must use https');
    return { baseUrl: url.origin + url.pathname.replace(/\/+$/, ''), authToken, timeoutMs: Number(env.EC_TIMEOUT_MS ?? 15_000) };
}
const idPattern = /^[A-Za-z0-9_-]{1,64}$/;
export function isValidPatchIds(value) {
    return Array.isArray(value) && value.length > 0 && value.length <= 50 && value.every((id) => typeof id === 'string' && idPattern.test(id));
}
function asText(value) {
    return typeof value === 'string' && value.trim() ? value.trim() : typeof value === 'number' ? String(value) : null;
}
export function normalizePatch(raw) {
    if (!raw || typeof raw !== 'object')
        return null;
    const r = raw;
    const patchId = asText(r.patch_id ?? r.patchid);
    const name = asText(r.patch_description ?? r.bulletin_id ?? r.patch_name);
    if (!patchId || !idPattern.test(patchId) || !name)
        return null;
    return { patchId, name, severity: asText(r.severity_name ?? r.severity) ?? 'Unrated', vendor: asText(r.vendor_name), version: asText(r.patch_version ?? r.version), fileName: asText(r.file_name ?? r.patch_file_name) };
}
export class EndpointCentralClient {
    config;
    fetchImpl;
    rawFetch;
    constructor(config, fetchImpl = fetch, rawFetch) {
        this.config = config;
        this.fetchImpl = fetchImpl;
        this.rawFetch = rawFetch;
    }
    async call(method, path, query = {}, body) {
        const url = new URL(this.config.baseUrl + path);
        for (const [key, value] of Object.entries(query))
            url.searchParams.set(key, value);
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), this.config.timeoutMs);
        try {
            const response = await this.fetchImpl(url.toString(), {
                method, signal: controller.signal,
                headers: { Authorization: this.config.authToken, Accept: 'application/json', ...(body ? { 'Content-Type': 'application/json' } : {}) },
                body: body ? JSON.stringify(body) : undefined,
            });
            if (!response.ok)
                throw new Error(`endpoint_central_http_${response.status}`);
            const parsed = await response.json();
            return parsed && typeof parsed === 'object' ? parsed : {};
        }
        finally {
            clearTimeout(timer);
        }
    }
    static list(payload, key) {
        const inner = (payload.message_response ?? payload);
        const value = inner[key];
        return Array.isArray(value) ? value : [];
    }
    /** Finds the Endpoint Central resource id for a Mac by hostname (case-insensitive exact match). */
    async findResourceId(hostname) {
        const payload = await this.call('GET', paths.systems, { search: hostname });
        const wanted = hostname.toLowerCase();
        for (const item of EndpointCentralClient.list(payload, 'allsystems')) {
            const r = item;
            const name = asText(r.resource_name ?? r.computer_name)?.toLowerCase().split('.')[0];
            const id = asText(r.resource_id);
            if (id && idPattern.test(id) && name === wanted.split('.')[0])
                return id;
        }
        return null;
    }
    async listMissingPatches(resourceId) {
        const payload = await this.call('GET', paths.patches, { resourceid: resourceId, patchstatusfilter: 'missing', platform: 'mac' });
        return EndpointCentralClient.list(payload, 'allpatches').map(normalizePatch).filter((p) => p !== null);
    }
    /** Opens the patch's installer file. The caller streams it onward; the token never leaves this service. */
    async openPackage(patchId) {
        const controller = new AbortController();
        const timer = setTimeout(() => controller.abort(), this.config.timeoutMs); // covers connect + headers only
        try {
            const url = new URL(this.config.baseUrl + paths.download);
            url.searchParams.set('patchid', patchId);
            const response = await (this.rawFetch ?? fetch)(url.toString(), { headers: { Authorization: this.config.authToken }, signal: controller.signal });
            const length = Number(response.headers.get('content-length'));
            return { ok: response.ok, status: response.status, body: response.body, length: Number.isFinite(length) && length > 0 ? length : null };
        }
        finally {
            clearTimeout(timer);
        }
    }
    async deployPatches(resourceId, patchIds) {
        await this.call('POST', paths.install, {}, { ResourceIDs: [resourceId], PatchIDs: patchIds });
    }
}
function packageExt(fileName) {
    const ext = fileName?.toLowerCase().split('.').pop();
    return ext === 'zip' || ext === 'dmg' ? ext : 'pkg';
}
/** For each approved, mapped app on the device, the newest Endpoint Central patch that upgrades it. */
export function selectUpdates(patches, mappings) {
    const out = [];
    for (const m of mappings) {
        const needle = m.matchName.toLowerCase();
        let best = null;
        for (const p of patches) {
            if (!p.version || !p.name.toLowerCase().startsWith(needle) || !isUpgradeCandidate(m.installedVersion, p.version))
                continue;
            try {
                if (!best || compareVersions(best.version, p.version) < 0)
                    best = p;
            }
            catch { /* unparseable version: skip */ }
        }
        if (best)
            out.push({ applicationId: m.applicationId, bundleId: m.bundleId, patchId: best.patchId, version: best.version, ext: packageExt(best.fileName) });
    }
    return out;
}
// Short-lived, device- and patch-bound download links. The agent downloads with no credentials, so
// the link itself is the capability: HMAC over device|patch|ext|expiry.
export function signDownload(key, deviceId, patchId, ext, expiresAt) {
    return createHmac('sha256', key).update(`${deviceId}|${patchId}|${ext}|${expiresAt}`).digest('base64url');
}
export function verifyDownload(key, deviceId, patchId, ext, expiresAt, signature, now = Date.now()) {
    if (!['pkg', 'zip', 'dmg'].includes(ext) || !Number.isFinite(expiresAt) || expiresAt < now)
        return false;
    const expected = Buffer.from(signDownload(key, deviceId, patchId, ext, expiresAt));
    const given = Buffer.from(signature);
    return expected.length === given.length && timingSafeEqual(expected, given);
}
