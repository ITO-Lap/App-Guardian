import assert from 'node:assert/strict'
import test from 'node:test'
import {
  compareVersions,
  getInventoryStatus,
  isTrustedSource,
  auditForDeviceEvent,
  isUpgradeCandidate,
  isValidDeviceEventBatch,
  isValidPolicyChange,
  isValidDeviceInventorySync,
  isValidInventoryApplication,
  maySilentlyInstall,
  type DeviceInventorySyncInput,
  type InventoryApplicationInput,
  type UpdatePolicy,
} from '../src/domain.js'

test('compareVersions compares numeric components rather than strings', () => {
  assert.equal(compareVersions('1.10.0', '1.9.9'), 1)
  assert.equal(compareVersions('126.0.6478.127', '126.0.6478.183'), -1)
  assert.equal(compareVersions('2.4', '2.4.0'), 0)
})

test('compareVersions rejects non-version input', () => {
  assert.throws(() => compareVersions('latest', '1.0.0'), /Unsupported version format/)
})

test('trusted sources require HTTPS or an explicit Homebrew policy opt-in', () => {
  assert.equal(isTrustedSource('sparkle', 'https://vendor.example/appcast.xml'), true)
  assert.equal(isTrustedSource('vendor_api', 'http://vendor.example/feed'), false)
  assert.equal(isTrustedSource('vendor_signed_package', 'https://user:password@vendor.example/pkg'), false)
  assert.equal(isTrustedSource('homebrew_cask', 'visual-studio-code'), false)
  assert.equal(isTrustedSource('homebrew_cask', 'visual-studio-code', true), true)
  assert.equal(isTrustedSource('shell', 'curl | sh'), false)
})

test('silent update requires every policy and device readiness gate', () => {
  const ready: UpdatePolicy = { approved: true, sourceApproved: true, silentInstall: true, allowGracefulQuit: false, maintenanceWindowOpen: true, onAcPower: false, batteryPercent: 80, minimumBatteryPercent: 50, freeBytes: 5_000_000_000, minimumFreeBytes: 2_000_000_000, appActive: false, sourceValidationPassed: true }
  assert.equal(maySilentlyInstall(ready), true)
  assert.equal(maySilentlyInstall({ ...ready, sourceValidationPassed: false }), false)
  assert.equal(maySilentlyInstall({ ...ready, approved: false }), false)
  assert.equal(maySilentlyInstall({ ...ready, appActive: true }), false)
  assert.equal(maySilentlyInstall({ ...ready, batteryPercent: 20 }), false)
})

test('inventory status never labels unapproved or untrusted apps as update-ready', () => {
  assert.equal(getInventoryStatus({ classification: 'pending_review', sourceApproved: false, installedVersions: ['1.0.0'], latestVersion: '2.0.0' }), 'Review required')
  assert.equal(getInventoryStatus({ classification: 'approved', sourceApproved: false, installedVersions: ['1.0.0'], latestVersion: '2.0.0' }), 'Review required')
  assert.equal(getInventoryStatus({ classification: 'blocked', sourceApproved: true, installedVersions: ['1.0.0'], latestVersion: '2.0.0' }), 'Blocked')
  assert.equal(getInventoryStatus({ classification: 'approved', sourceApproved: true, installedVersions: ['1.0.0', '2.0.0'], latestVersion: '2.0.0' }), 'Update ready')
  assert.equal(getInventoryStatus({ classification: 'approved', sourceApproved: true, installedVersions: ['2.0.0'], latestVersion: '2.0.0' }), 'Current')
  assert.equal(getInventoryStatus({ classification: 'approved', sourceApproved: true, installedVersions: ['2.0.0'], latestVersion: null }), 'Review required')
  assert.equal(getInventoryStatus({ classification: 'approved', sourceApproved: true, installedVersions: ['version-2024'], latestVersion: '2024.1.1' }), 'Review required')
})

test('isUpgradeCandidate only flags strictly newer, parseable versions', () => {
  assert.equal(isUpgradeCandidate('1.2.0', '1.3.0'), true)
  assert.equal(isUpgradeCandidate('1.3.0', '1.3.0'), false)
  assert.equal(isUpgradeCandidate('1.4.0', '1.3.0'), false)
  assert.equal(isUpgradeCandidate('not-a-version', '1.3.0'), false)
})

test('isValidInventoryApplication rejects malformed or oversized agent-submitted rows', () => {
  const valid: InventoryApplicationInput = {
    bundleId: 'com.vendor.app',
    displayName: 'Vendor App',
    installedVersion: '2.4.1',
    bundleVersion: '20401',
    installPath: '/Applications/Vendor App.app',
    installSource: 'applications',
    signingTeamId: 'ABCDE12345',
    lastModifiedAt: '2026-01-01T00:00:00.000Z',
  }
  assert.equal(isValidInventoryApplication(valid), true)
  assert.equal(isValidInventoryApplication({ ...valid, bundleId: 'not a bundle id' }), false)
  assert.equal(isValidInventoryApplication({ ...valid, installPath: `/Applications/${'a'.repeat(1025)}.app` }), false)
  assert.equal(isValidInventoryApplication({ ...valid, installPath: "/Applications/evil\r\nrm -rf /.app" }), false)
  assert.equal(isValidInventoryApplication({ ...valid, installSource: 'shellExec' }), false)
  assert.equal(isValidInventoryApplication({ ...valid, signingTeamId: 'not-a-team-id' }), false)
  assert.equal(isValidInventoryApplication(null), false)
})

test('isValidDeviceInventorySync bounds the application list and requires a stable serial number', () => {
  const app: InventoryApplicationInput = {
    bundleId: 'com.vendor.app',
    displayName: 'Vendor App',
    installedVersion: '2.4.1',
    installPath: '/Applications/Vendor App.app',
    installSource: 'applications',
  }
  const valid: DeviceInventorySyncInput = {
    serialNumber: 'C02EXAMPLE',
    hostname: 'mac-01.example.test',
    scannedAt: '2026-01-01T00:00:00.000Z',
    applications: [app],
  }
  assert.equal(isValidDeviceInventorySync(valid), true)
  assert.equal(isValidDeviceInventorySync({ ...valid, serialNumber: '' }), false)
  assert.equal(isValidDeviceInventorySync({ ...valid, scannedAt: 'not-a-date' }), false)
  assert.equal(isValidDeviceInventorySync({ ...valid, applications: [{ ...app, bundleId: '' }] }), false)
  assert.equal(isValidDeviceInventorySync({ ...valid, applications: Array.from({ length: 2001 }, () => app) }), false)
})
test('device event batches are validated and mapped to audit actions', () => {
  const event = { event: 'auto-install', bundleId: 'com.example.app', appName: 'Example', detail: '1.0 → 1.1', occurredAt: '2026-12-03T12:00:00Z' }
  assert.equal(isValidDeviceEventBatch({ events: [event] }), true)
  assert.equal(isValidDeviceEventBatch({ events: [] }), false)
  assert.equal(isValidDeviceEventBatch({ events: [{ ...event, event: 'drop-table' }] }), false)
  assert.equal(isValidDeviceEventBatch({ events: [{ ...event, bundleId: 'bad id' }] }), false)
  assert.equal(isValidDeviceEventBatch({ events: Array(51).fill(event) }), false)
  assert.deepEqual(auditForDeviceEvent('failed'), { action: 'failure', outcome: 'failed' })
  assert.throws(() => auditForDeviceEvent('nope'))
})

test('policy changes accept only known rings and typed fields', () => {
  assert.equal(isValidPolicyChange({ ring: 'pilot', silentInstall: true, deadlineAt: null }), true)
  assert.equal(isValidPolicyChange({ ring: 'wild', silentInstall: true, deadlineAt: null }), false)
  assert.equal(isValidPolicyChange({ ring: 'broad', silentInstall: 'yes', deadlineAt: null }), false)
  assert.equal(isValidPolicyChange({ ring: 'broad', silentInstall: false, deadlineAt: 'not a date' }), false)
})
