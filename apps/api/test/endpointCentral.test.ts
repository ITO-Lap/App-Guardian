import assert from 'node:assert/strict'
import test from 'node:test'
import { EndpointCentralClient, isValidPatchIds, loadEndpointCentralConfig, normalizePatch, type FetchLike } from '../src/endpointCentral.js'

const config = { baseUrl: 'https://ec.example.com:8383', authToken: 'tok', timeoutMs: 1000 }
const fake = (routes: Record<string, unknown>, calls: { url: string; method: string; body?: string; auth?: string }[] = []): FetchLike => async (url, init) => {
  calls.push({ url, method: init.method, body: init.body, auth: init.headers.Authorization })
  const key = Object.keys(routes).find((k) => url.includes(k))
  return key ? { ok: true, status: 200, json: async () => routes[key] } : { ok: false, status: 404, json: async () => ({}) }
}

test('config is optional, requires https', () => {
  assert.equal(loadEndpointCentralConfig({}), null)
  assert.throws(() => loadEndpointCentralConfig({ EC_BASE_URL: 'http://ec', EC_AUTH_TOKEN: 'x' }))
  assert.equal(loadEndpointCentralConfig({ EC_BASE_URL: 'https://ec/', EC_AUTH_TOKEN: 'x' })?.baseUrl, 'https://ec')
})

test('patch id validation rejects injection and empties', () => {
  assert.equal(isValidPatchIds(['123', 'abc_1']), true)
  assert.equal(isValidPatchIds([]), false)
  assert.equal(isValidPatchIds(['1; drop']), false)
  assert.equal(isValidPatchIds('1'), false)
})

test('normalizePatch drops malformed entries', () => {
  assert.deepEqual(normalizePatch({ patch_id: 7, patch_description: 'Chrome 130', severity_name: 'Critical' }), { patchId: '7', name: 'Chrome 130', severity: 'Critical', vendor: null, version: null, fileName: null })
  assert.equal(normalizePatch({ patch_description: 'no id' }), null)
})

test('finds resource by hostname, lists patches, deploys with auth header', async () => {
  const calls: { url: string; method: string; body?: string; auth?: string }[] = []
  const client = new EndpointCentralClient(config, fake({
    allsystems: { message_response: { allsystems: [{ resource_id: 11, resource_name: 'other' }, { resource_id: 42, resource_name: 'Mac-01.corp' }] } },
    allpatches: { message_response: { allpatches: [{ patch_id: 9, patch_description: 'Zoom 6.2' }, { bad: true }] } },
    installpatch: {},
  }, calls))
  assert.equal(await client.findResourceId('mac-01'), '42')
  assert.equal(await client.findResourceId('nope'), null)
  assert.deepEqual((await client.listMissingPatches('42')).map((p) => p.patchId), ['9'])
  await client.deployPatches('42', ['9'])
  const post = calls.at(-1)!
  assert.equal(post.method, 'POST'); assert.equal(post.auth, 'tok')
  assert.deepEqual(JSON.parse(post.body!), { ResourceIDs: ['42'], PatchIDs: ['9'] })
})

test('non-2xx surfaces as an error', async () => {
  await assert.rejects(new EndpointCentralClient(config, fake({})).listMissingPatches('1'), /endpoint_central_http_404/)
})

import { selectUpdates, signDownload, verifyDownload } from '../src/endpointCentral.js'

test('selectUpdates picks the newest upgrading patch per mapped app', () => {
  const patch = (patchId: string, name: string, version: string | null, fileName: string | null = null) => ({ patchId, name, severity: 'x', vendor: null, version, fileName })
  const out = selectUpdates(
    [patch('1', 'Google Chrome 130', '130.0'), patch('2', 'Google Chrome 131', '131.0', 'chrome.dmg'), patch('3', 'Zoom 6', '6.0'), patch('4', 'Google Chrome nover', null)],
    [{ applicationId: 'a', bundleId: 'com.google.Chrome', installedVersion: '129.0', matchName: 'google chrome' },
     { applicationId: 'b', bundleId: 'us.zoom.xos', installedVersion: '6.0', matchName: 'Zoom' }])
  assert.deepEqual(out, [{ applicationId: 'a', bundleId: 'com.google.Chrome', patchId: '2', version: '131.0', ext: 'dmg' }])
})

test('download links are bound to device, patch, extension and expiry', () => {
  const key = 'k'.repeat(32), exp = Date.now() + 60_000
  const sig = signDownload(key, 'dev', '9', 'pkg', exp)
  assert.equal(verifyDownload(key, 'dev', '9', 'pkg', exp, sig), true)
  assert.equal(verifyDownload(key, 'other', '9', 'pkg', exp, sig), false)
  assert.equal(verifyDownload(key, 'dev', '10', 'pkg', exp, sig), false)
  assert.equal(verifyDownload(key, 'dev', '9', 'zip', exp, sig), false)
  assert.equal(verifyDownload(key, 'dev', '9', 'pkg', exp + 1, sig), false)
  assert.equal(verifyDownload(key, 'dev', '9', 'pkg', exp, sig, exp + 1), false)
  assert.equal(verifyDownload(key, 'dev', '9', 'exe', exp, sig), false)
})
