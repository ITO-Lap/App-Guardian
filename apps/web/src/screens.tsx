import { useCallback, useEffect, useState } from 'react'
import { AlertTriangle, RefreshCw, ShieldAlert } from 'lucide-react'
import { getAccessToken } from './auth'

function apiRoot(): string {
  const configured = import.meta.env.VITE_API_BASE_URL?.trim()
  if (!configured) throw new Error('Set VITE_API_BASE_URL to the App Guardian API URL.')
  return configured.replace(/\/$/, '')
}

async function api<T>(path: string, init?: { method: string; body: unknown }): Promise<T> {
  const token = await getAccessToken()
  const response = await fetch(`${apiRoot()}${path}`, {
    method: init?.method ?? 'GET',
    headers: { Accept: 'application/json', Authorization: `Bearer ${token}`, ...(init ? { 'Content-Type': 'application/json' } : {}) },
    body: init ? JSON.stringify(init.body) : undefined,
  })
  if (response.status === 403) throw new Error('Your account does not have access to this information.')
  if (!response.ok) throw new Error(`Request failed (${response.status})`)
  return response.json() as Promise<T>
}

function useLoad<T>(load: () => Promise<T>) {
  const [data, setData] = useState<T | null>(null)
  const [error, setError] = useState('')
  const [loading, setLoading] = useState(true)
  const reload = useCallback(() => {
    setLoading(true); setError('')
    load().then(setData).catch((e: Error) => setError(e.message)).finally(() => setLoading(false))
  }, [load])
  useEffect(reload, [reload])
  return { data, error, loading, reload }
}

function Heading({ eyebrow, title, detail, onRefresh }: { eyebrow: string; title: string; detail: string; onRefresh: () => void }) {
  return <div className="subpage-heading"><div><span className="eyebrow">{eyebrow}</span><h1>{title}</h1><p>{detail}</p></div>
    <button className="scan-button" onClick={onRefresh}><RefreshCw size={16} /> Refresh</button></div>
}

function State({ loading, error, empty, emptyText }: { loading: boolean; error: string; empty: boolean; emptyText: string }) {
  if (error) return <div className="inventory-error" role="alert"><AlertTriangle size={16} />{error}</div>
  if (loading) return <div className="empty-inventory" role="status"><span className="spinner" />Loading…</div>
  return empty ? <div className="empty-inventory"><strong>{emptyText}</strong></div> : null
}

// ---- Activity: fleet audit trail -------------------------------------------------------------------

type AuditItem = { id: string; created_at: string; actor_role: string; action: string; bundle_id: string; outcome: string; details: { event?: string; appName?: string; detail?: string; classification?: string } | null; hostname: string | null }

const actionLabels: Record<string, string> = {
  recommendation: 'Update detected', install: 'Installed', failure: 'Failed', rollback: 'Rolled back', deferral: 'Skipped',
  approval: 'Approved', block: 'Blocked', admin_change: 'Policy changed', scan: 'Inventory synced',
}

export function ActivityScreen() {
  const [filter, setFilter] = useState('all')
  const load = useCallback(() => api<{ items: AuditItem[] }>('/api/v1/audit-events?limit=200'), [])
  const { data, error, loading, reload } = useLoad(load)
  const items = (data?.items ?? []).filter((item) => filter === 'all' || item.outcome === filter)
  return <>
    <Heading eyebrow="AUDIT TRAIL" title="Activity" detail="Every detection, install, failure, rollback and administrator decision across your Macs. Entries can't be edited or deleted." onRefresh={reload} />
    <section className="panel inventory-panel">
      <div className="inventory-toolbar"><label>Outcome <select aria-label="Filter by outcome" value={filter} onChange={(e) => setFilter(e.target.value)}>
        <option value="all">All</option><option value="succeeded">Succeeded</option><option value="failed">Failed</option><option value="skipped">Skipped</option><option value="denied">Denied</option></select></label></div>
      <State loading={loading} error={error} empty={items.length === 0} emptyText="No activity recorded yet" />
      {items.length > 0 && <div className="inventory-table-wrap"><table className="updates-table inventory-table"><thead><tr><th>WHEN</th><th>EVENT</th><th>APPLICATION</th><th>MAC</th><th>OUTCOME</th><th>DETAIL</th></tr></thead><tbody>
        {items.map((item) => <tr key={item.id}>
          <td>{new Date(item.created_at).toLocaleString()}</td>
          <td>{actionLabels[item.action] ?? item.action}</td>
          <td><strong>{item.details?.appName ?? item.bundle_id}</strong><small className="status-detail">{item.bundle_id}</small></td>
          <td>{item.hostname ?? item.actor_role}</td>
          <td><span className={`inventory-status status-${item.outcome === 'failed' || item.outcome === 'denied' ? 'blocked' : item.outcome === 'skipped' ? 'review-required' : 'current'}`}><i />{item.outcome}</span></td>
          <td style={{ whiteSpace: 'normal', maxWidth: 360 }}>{item.details?.detail ?? item.details?.classification ?? ''}</td>
        </tr>)}
      </tbody></table></div>}
    </section>
  </>
}

// ---- Compliance: unapproved software ---------------------------------------------------------------

type Unapproved = { deviceId: string; applicationId: string; hostname: string; user: string | null; bundleId: string; name: string; classification: 'pending_review' | 'blocked'; installedVersion: string; installPath: string }

export function ComplianceScreen({ notify }: { notify: (message: string) => void }) {
  const load = useCallback(() => api<{ items: Unapproved[] }>('/api/v1/compliance/unapproved'), [])
  const { data, error, loading, reload } = useLoad(load)
  const items = data?.items ?? []
  const blockedCount = items.filter((i) => i.classification === 'blocked').length
  const decide = (item: Unapproved, classification: 'approved' | 'blocked') =>
    api(`/api/v1/applications/${encodeURIComponent(item.applicationId)}/decision`, { method: 'PUT', body: { classification } })
      .then(() => { notify(`${item.name} ${classification === 'approved' ? 'approved' : 'blocked'}. Macs apply this at their next sync.`); reload() })
      .catch((e: Error) => notify(e.message))
  return <>
    <Heading eyebrow="SOFTWARE COMPLIANCE" title="Unapproved software" detail="Applications installed on managed Macs that an administrator hasn't approved. Blocked apps can't be updated by users." onRefresh={reload} />
    <section className="panel inventory-panel">
      {items.length > 0 && <div className="inventory-toolbar"><ShieldAlert size={16} /> <strong>{items.length}</strong> installs on {new Set(items.map((i) => i.deviceId)).size} Macs · <strong>{blockedCount}</strong> blocked</div>}
      <State loading={loading} error={error} empty={items.length === 0} emptyText="Every installed app is approved" />
      {items.length > 0 && <div className="inventory-table-wrap"><table className="updates-table inventory-table"><thead><tr><th>APPLICATION</th><th>MAC</th><th>USER</th><th>VERSION</th><th>STATUS</th><th>DECISION</th></tr></thead><tbody>
        {items.map((item) => <tr key={`${item.deviceId}-${item.installPath}`}>
          <td><strong>{item.name}</strong><small className="status-detail">{item.bundleId}</small></td>
          <td>{item.hostname}</td><td>{item.user ?? '—'}</td><td>{item.installedVersion}</td>
          <td><span className={`inventory-status status-${item.classification === 'blocked' ? 'blocked' : 'review-required'}`}><i />{item.classification === 'blocked' ? 'Blocked' : 'Pending review'}</span></td>
          <td><span className="decision-actions"><button onClick={() => void decide(item, 'approved')}>Approve</button> <button onClick={() => void decide(item, 'blocked')} disabled={item.classification === 'blocked'}>Block</button></span></td>
        </tr>)}
      </tbody></table></div>}
    </section>
  </>
}

// ---- Ring / silent-install editor (used in My Apps) ------------------------------------------------

export function PolicyEditor({ applicationId, name, notify }: { applicationId: string; name: string; notify: (message: string) => void }) {
  const [open, setOpen] = useState(false)
  const [ring, setRing] = useState<'pilot' | 'broad' | 'critical_security'>('broad')
  const [silent, setSilent] = useState(true)
  const save = () => api(`/api/v1/policies/${encodeURIComponent(applicationId)}`, { method: 'PUT', body: { ring, silentInstall: silent, deadlineAt: null } })
    .then(() => { notify(`${name}: ${ring.replace('_', ' ')} ring, silent install ${silent ? 'on' : 'off'}.`); setOpen(false) })
    .catch((e: Error) => notify(e.message))
  if (!open) return <button onClick={() => setOpen(true)}>Policy</button>
  return <span className="decision-actions">
    <select aria-label={`Update ring for ${name}`} value={ring} onChange={(e) => setRing(e.target.value as typeof ring)}>
      <option value="pilot">Pilot</option><option value="broad">Broad</option><option value="critical_security">Critical security</option></select>
    <label><input type="checkbox" checked={silent} onChange={(e) => setSilent(e.target.checked)} /> Silent install</label>
    <button onClick={() => void save()}>Save</button> <button onClick={() => setOpen(false)}>Cancel</button>
  </span>
}
