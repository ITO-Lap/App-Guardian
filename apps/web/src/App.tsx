import { useEffect, useState } from 'react'
import {
  Activity, AlertTriangle, AppWindow, ArrowDownToLine, ArrowRight, BadgeCheck,
  Bell, Check, ChevronDown, Grid2X2, Home, Laptop, LockKeyhole, Menu,
  RefreshCw, Search, Settings, Shield, ShieldAlert, ShieldCheck, SlidersHorizontal, Sparkles, Wifi, X,
} from 'lucide-react'
import { getAccessToken } from './auth'
import { ActivityScreen, ComplianceScreen, PolicyEditor } from './screens'

type AppStatus = 'Current' | 'Update ready' | 'Review required' | 'Blocked'
type Product = { id: string; name: string; vendor?: string; bundleId?: string; version: string; latest: string; risk: 'Low' | 'Medium' | 'High' | 'Unknown'; status?: AppStatus; ownerStatus?: string; devices?: number; ring?: string; mark: string; tone: string; note: string }
type FeedItem = { id: string; title: string; detail: string; time: string }
type PortalData = { score: number; scanned: number; updates: number; risks: number; devices: number; compliantDevices: number; nonCompliantDevices: number; warningDevices: number; products: Product[]; activity: FeedItem[] }
type ManagedDevice = { id: string; serialNumber: string; hostname: string; currentUserName: string | null; osVersion: string | null; agentVersion: string | null; lastSeenAt: string | null; lastScanAt: string | null; scanState: string; applicationCount: number }
type DeviceInventory = ManagedDevice & { applications: Product[] }
type Page = 'Overview' | 'My Apps' | 'Updates' | 'Automation' | 'Compliance' | 'Activity' | 'Settings'
type DataMode = 'mock' | 'live'

function getApiRoot(): string {
  const configured = import.meta.env.VITE_API_BASE_URL?.trim()
  if (!configured) throw new Error('Set VITE_API_BASE_URL to the App Guardian API URL before connecting Live mode.')
  return configured.replace(/\/$/, '')
}

const sample: PortalData = {
  score: 92, scanned: 127, updates: 9, risks: 0, devices: 252, compliantDevices: 232, nonCompliantDevices: 8, warningDevices: 12,
  products: [
    { id: 'chrome', name: 'Google Chrome', vendor: 'Google LLC', bundleId: 'com.google.Chrome', version: '120.0.6099.109', latest: '121.0.6167.85', risk: 'Unknown', status: 'Update ready', ownerStatus: 'Approved', devices: 232, ring: 'Critical Security', mark: '◉', tone: 'chrome', note: 'Important security fixes and performance improvements.' },
    { id: 'slack', name: 'Slack', vendor: 'Slack Technologies', bundleId: 'com.tinyspeck.slackmacgap', version: '4.36.122', latest: '4.38.0', risk: 'Unknown', status: 'Update ready', ownerStatus: 'Approved', devices: 184, ring: 'Broad', mark: '✣', tone: 'slack', note: 'Reliability updates and workspace improvements.' },
    { id: 'vscode', name: 'Visual Studio Code', vendor: 'Microsoft', bundleId: 'com.microsoft.VSCode', version: '1.85.1', latest: '1.86.2', risk: 'Unknown', status: 'Update ready', ownerStatus: 'Approved', devices: 96, ring: 'Pilot', mark: '‹›', tone: 'vscode', note: 'Fixes stability issues and improves developer productivity.' },
    { id: 'zoom', name: 'Zoom', vendor: 'Zoom Video Communications', bundleId: 'us.zoom.xos', version: '5.16.6', latest: '5.17.10', risk: 'Unknown', status: 'Update ready', ownerStatus: 'Approved', devices: 146, ring: 'Broad', mark: '▰', tone: 'zoom', note: 'Improved meeting reliability and security.' },
    { id: 'edge', name: 'Microsoft Edge', vendor: 'Microsoft', bundleId: 'com.microsoft.edgemac', version: '120.0.2210.144', latest: '121.0.2277.83', risk: 'Unknown', status: 'Update ready', ownerStatus: 'Approved', devices: 55, ring: 'Broad', mark: '◒', tone: 'edge', note: 'Addresses security vulnerabilities and reliability improvements.' },
  ],
  activity: [
    { id: 'scan', title: 'Scan complete', detail: '127 apps scanned', time: '09:14 AM' },
    { id: 'verify', title: 'Verified package', detail: 'Google Chrome 121.0.6178.85', time: '09:16 AM' },
    { id: 'done', title: 'Update complete', detail: 'Slack 4.38.0', time: '09:19 AM' },
  ],
}

const mainNav: Array<{ label: Page; icon: typeof Home }> = [
  { label: 'Overview', icon: Home }, { label: 'My Apps', icon: Grid2X2 },
  { label: 'Updates', icon: ArrowDownToLine }, { label: 'Automation', icon: Activity }, { label: 'Compliance', icon: ShieldAlert },
  { label: 'Activity', icon: Activity }, { label: 'Settings', icon: Settings },
]

async function getLiveData(accessToken: string): Promise<PortalData> {
  const root = getApiRoot()
  const response = await fetch(`${root}/api/v1/portal`, { headers: { Accept: 'application/json', Authorization: `Bearer ${accessToken}` } })
  if (!response.ok) throw new Error(`API request failed (${response.status})`)
  return response.json() as Promise<PortalData>
}

async function getLiveDevices(accessToken: string): Promise<ManagedDevice[]> {
  const root = getApiRoot()
  const response = await fetch(`${root}/api/v1/devices`, { headers: { Accept: 'application/json', Authorization: `Bearer ${accessToken}` } })
  if (!response.ok) throw new Error(`Device inventory request failed (${response.status})`)
  const result = await response.json() as { items: ManagedDevice[] }
  return result.items
}

async function getLiveInventory(accessToken: string, deviceId: string): Promise<DeviceInventory> {
  const root = getApiRoot()
  const response = await fetch(`${root}/api/v1/devices/${encodeURIComponent(deviceId)}`, { headers: { Accept: 'application/json', Authorization: `Bearer ${accessToken}` } })
  if (!response.ok) throw new Error(`Device app inventory request failed (${response.status})`)
  return response.json() as Promise<DeviceInventory>
}

export default function App() {
  const [page, setPage] = useState<Page>('Overview')
  const [mode, setMode] = useState<DataMode>('live')
  const [data, setData] = useState<PortalData>({ score: 0, scanned: 0, updates: 0, risks: 0, devices: 0, compliantDevices: 0, nonCompliantDevices: 0, warningDevices: 0, products: [], activity: [] })
  const [state, setState] = useState<'idle' | 'loading' | 'ready' | 'error'>('idle')
  const [message, setMessage] = useState('')
  const [search, setSearch] = useState('')
  const [menuOpen, setMenuOpen] = useState(false)
  const [liveInventory, setLiveInventory] = useState<Product[]>([])
  const [liveDevices, setLiveDevices] = useState<ManagedDevice[]>([])
  const [selectedDeviceId, setSelectedDeviceId] = useState('')
  const [inventoryState, setInventoryState] = useState<'idle' | 'loading' | 'error'>('idle')
  const [inventoryError, setInventoryError] = useState('')

  useEffect(() => {
    if (mode !== 'live' || page !== 'My Apps') { setInventoryState('idle'); return }
    let active = true
    setInventoryState('loading')
    setInventoryError('')
    void getAccessToken().then(getLiveDevices).then((devices) => {
      if (active) {
        setLiveDevices(devices)
        setSelectedDeviceId((current) => devices.some((device) => device.id === current) ? current : devices[0]?.id ?? '')
        if (devices.length === 0) { setLiveInventory([]); setInventoryState('idle') }
      }
    }).catch((error: unknown) => {
      if (active) {
        setInventoryState('error')
        setInventoryError(error instanceof Error ? error.message : 'Unable to load synced Mac inventory')
      }
    })
    return () => { active = false }
  }, [mode, page])

  useEffect(() => {
    if (mode !== 'live' || page !== 'My Apps' || !selectedDeviceId) return
    let active = true
    setInventoryState('loading')
    setInventoryError('')
    void getAccessToken().then((token) => getLiveInventory(token, selectedDeviceId)).then((device) => {
      if (active) { setLiveInventory(device.applications); setInventoryState('idle') }
    }).catch((error: unknown) => {
      if (active) {
        setInventoryState('error')
        setInventoryError(error instanceof Error ? error.message : 'Unable to load this Mac app inventory')
      }
    })
    return () => { active = false }
  }, [mode, page, selectedDeviceId])

  async function connectLive() {
    setMode('live')
    setState('loading')
    setMessage('')
    try {
      getApiRoot()
      const token = await getAccessToken()
      setData(await getLiveData(token))
      setState('ready')
    } catch (error) {
      setState('error')
      setData({ score: 0, scanned: 0, updates: 0, risks: 0, devices: 0, compliantDevices: 0, nonCompliantDevices: 0, warningDevices: 0, products: [], activity: [] })
      setMessage(error instanceof Error ? error.message : 'Unable to reach the API')
    }
  }
  function useMockData() { setMode('mock'); setData(sample); setState('idle'); setMessage('') }

  function notify(text: string) { setMessage(text); window.setTimeout(() => setMessage(''), 3500) }
  const products = (mode === 'mock' ? data.products : liveInventory).filter((app) => `${app.name} ${app.vendor ?? ''} ${app.bundleId ?? ''} ${app.version}`.toLowerCase().includes(search.toLowerCase()))

  return <div className="app-shell">
    <aside className={`sidebar ${menuOpen ? 'menu-open' : ''}`}>
      <div className="brand"><div className="brand-shield"><ShieldCheck size={25} fill="currentColor" /></div><div><strong>App Guardian</strong><span>Managed Mac Software Updates</span></div></div>
      <div className="tenant"><div className="tenant-logo">AG</div><div><strong>Tenant workspace</strong><span>App Guardian</span></div><ChevronDown size={14} /></div>
      <div className="nav-label">WORKSPACE</div>
      <nav aria-label="Main navigation">{mainNav.map(({ label, icon: Icon }) => <button key={label} className={`nav-link ${page === label ? 'selected' : ''}`} onClick={() => { setPage(label); setMenuOpen(false) }} aria-current={page === label ? 'page' : undefined}><Icon size={19} /><span>{label}</span>{label === 'Updates' && <b>{data.updates}</b>}</button>)}</nav>
      <div className="sidebar-bottom"><div className="sidebar-protect"><LockKeyhole size={15} /><span><strong>Policy protected</strong><small>Verified updates only</small></span><BadgeCheck size={15} /></div><button className="user-profile" onClick={() => notify('User identity is provided by Microsoft Entra ID when Live mode is connected.')}><div className="user-avatar">ID</div><span><strong>Signed-in user</strong><small>Microsoft Entra ID</small></span><span className="user-dots">•••</span></button></div>
    </aside>

    {menuOpen && <button className="nav-scrim" aria-label="Close navigation" onClick={() => setMenuOpen(false)} />}
    <main className="main-content">
      <header className="topbar"><button className="menu-toggle" aria-label={menuOpen ? 'Close navigation' : 'Open navigation'} aria-expanded={menuOpen} onClick={() => setMenuOpen(!menuOpen)}>{menuOpen ? <X size={20} /> : <Menu size={20} />}</button><div className="top-brand"><div className="brand-shield"><ShieldCheck size={20} fill="currentColor" /></div><strong>App Guardian</strong></div><label className="global-search"><Search size={18} /><input aria-label="Search apps, updates or settings" placeholder="Search apps, updates or settings..." value={search} onChange={(event) => setSearch(event.target.value)} /><kbd>⌘ K</kbd></label><div className="topbar-right"><div className="data-mode" role="group" aria-label="Data source"><button className={mode === 'mock' ? 'active' : ''} onClick={useMockData}><i className="mock-dot" />Mock</button><button className={mode === 'live' ? 'active' : ''} onClick={() => void connectLive()}><i className="live-dot" />Live</button></div><button className="top-icon" aria-label="Notifications" onClick={() => notify('No new notifications')}><Bell size={19} /><i /></button><button className="top-avatar" aria-label="Open profile menu" onClick={() => notify('Open Entra account settings through your organization')}>ID</button></div></header>
      {mode === 'mock' && <div className="data-banner"><i className="mock-dot" /><strong>Sample data</strong><span>Illustrative workspace, no device changes will be made.</span><button onClick={() => void connectLive()}>Connect live API <ArrowRight size={14} /></button></div>}
      {mode === 'live' && state === 'idle' && <div className="live-connect-banner"><i className="live-dot" /><strong>Not connected</strong><span>Connect to the App Guardian API to load Macs and scans reported by the agent.</span><button onClick={() => void connectLive()}>Connect live API <ArrowRight size={14} /></button><button className="sample-link" onClick={useMockData}>Use sample data</button></div>}
      {mode === 'live' && state === 'error' && <div className="live-error" role="alert"><AlertTriangle size={15} />Live API unavailable: {message}<button onClick={() => void connectLive()}>Retry</button></div>}
      {mode === 'live' && state === 'loading' && <div className="live-loading" role="status"><span className="spinner" /> Connecting to App Guardian API…</div>}
      <div className={`status-strip ${mode === 'live' && state === 'error' ? 'status-offline' : ''}`}><div className="connection-state">{mode === 'live' && state === 'error' ? <AlertTriangle size={16} /> : <Wifi size={16} />}<strong>{mode === 'mock' ? 'SAMPLE' : state === 'loading' ? 'CONNECTING' : state === 'error' ? 'OFFLINE' : state === 'idle' ? 'NOT CONNECTED' : 'LIVE'}</strong></div><span className="status-chip status-source"><i className={mode === 'mock' ? 'mock-dot' : 'live-dot'} />{mode === 'mock' ? 'Sample workspace' : state === 'error' ? 'No API connection' : state === 'ready' ? 'Tenant API' : 'Awaiting tenant API'}</span><span className="status-chip status-count"><i className="orange-dot" />{mode === 'mock' || state === 'ready' ? data.devices.toLocaleString() : '—'} Macs</span><span className="status-chip status-updates"><i className="orange-dot" />{mode === 'mock' || state === 'ready' ? data.updates : '—'} updates</span><button className="refresh-button" aria-label="Refresh dashboard" onClick={() => mode === 'mock' ? useMockData() : void connectLive()}><RefreshCw size={16} /></button></div>
      {message && state !== 'error' && <div className="toast" role="status"><Check size={16} />{message}<button aria-label="Dismiss" onClick={() => setMessage('')}><X size={15} /></button></div>}
      {page === 'My Apps' && mode === 'live' && <DeviceSelector devices={liveDevices} selectedDeviceId={selectedDeviceId} onSelect={setSelectedDeviceId} />}
      <div className="content-wrap">
        {page === 'Overview' ? <Overview data={data} connected={mode === 'mock' || state === 'ready'} loading={state === 'loading'} setPage={setPage} notify={notify} /> : page === 'My Apps' ? <MyApps products={products} search={search} setSearch={setSearch} notify={notify} loading={mode === 'live' && inventoryState === 'loading'} error={mode === 'live' && inventoryState === 'error' ? inventoryError : ''} /> : page === 'Activity' && mode === 'live' ? <ActivityScreen /> : page === 'Compliance' && mode === 'live' ? <ComplianceScreen notify={notify} /> : <ModulePage page={page} setPage={setPage} />}
      </div>
      <footer className="page-footer"><span><LockKeyhole size={12} /> Secure by design</span><span><i className={mode === 'mock' ? 'mock-dot' : 'live-dot'} /> {mode === 'mock' ? 'Sample data' : state === 'idle' ? 'No agent sync loaded' : state === 'loading' ? 'Loading tenant data' : state === 'error' ? 'API disconnected' : 'Tenant data loaded'}</span><span>App Guardian <b>·</b> v1.0.0-beta</span></footer>
    </main>
  </div>
}

function DeviceSelector({ devices, selectedDeviceId, onSelect }: { devices: ManagedDevice[]; selectedDeviceId: string; onSelect: (deviceId: string) => void }) {
  const selected = devices.find((device) => device.id === selectedDeviceId)
  return <section className="agent-device-bar" aria-label="Agent-synced Mac">
    <div className="agent-device-icon"><Laptop size={19} /></div>
    <div className="agent-device-copy"><strong>App Guardian Agent</strong><span>{selected ? `${selected.hostname} · ${selected.applicationCount} apps · ${selected.osVersion ?? 'macOS version unavailable'}` : devices.length === 0 ? 'No Mac inventory has synced to this tenant yet.' : 'Select the Mac whose agent inventory you want to view.'}</span></div>
    {devices.length > 0 && <select aria-label="Select agent-synced Mac" value={selectedDeviceId} onChange={(event) => onSelect(event.target.value)}>{devices.map((device) => <option key={device.id} value={device.id}>{device.hostname} · {device.serialNumber}</option>)}</select>}
    {selected?.lastScanAt && <span className="agent-scan-time">Last scan {new Date(selected.lastScanAt).toLocaleString()}</span>}
  </section>
}

function Overview({ data, connected, loading, setPage, notify }: { data: PortalData; connected: boolean; loading: boolean; setPage: (page: Page) => void; notify: (message: string) => void }) {
  const displayCount = (value: number) => connected ? value : '—'
  return <>
    <div className="dashboard-grid" aria-label="Mac fleet health">
      <MetricCard icon={<ShieldCheck size={22} />} value={connected ? `${data.score}%` : '—'} label="Secure & current" kind="green" detail="Verified app inventory" />
      <MetricCard icon={<Laptop size={22} />} value={displayCount(data.devices)} label="Total devices" kind="orange" detail="Managed Mac devices" />
      <MetricCard icon={<BadgeCheck size={22} />} value={displayCount(data.compliantDevices)} label="Compliant devices" kind="green" detail="Within current policy" />
      <MetricCard icon={<Shield size={22} />} value={displayCount(data.nonCompliantDevices)} label="Non-compliant" kind="red" detail="Updates or policy attention" />
      <MetricCard icon={<AlertTriangle size={22} />} value={displayCount(data.warningDevices)} label="Warning devices" kind="amber" detail="Scan or connectivity attention" />
      <MetricCard icon={<AppWindow size={22} />} value={displayCount(data.scanned)} label="Apps scanned" kind="blue" detail="Unique applications found" />
      <MetricCard icon={<ArrowDownToLine size={22} />} value={displayCount(data.updates)} label="Updates ready" kind="green" detail="Approved update candidates" />
      <MetricCard icon={<ShieldAlert size={22} />} value={displayCount(data.risks)} label="Critical risks" kind="red" detail="Blocked or high-risk apps" />
    </div>
    {loading ? <div className="loading-placeholder"><span className="spinner" />Fetching fleet status…</div> : <div className="dashboard-lower">
      <div className="left-stack">
        <section className="panel updates-panel"><div className="panel-title"><div><h2>Updates Ready</h2><span>{connected ? `${data.updates} approved updates for your fleet` : 'Connect the tenant API to load agent-reported inventory'}</span></div><button className="view-link" onClick={() => setPage('Updates')}>View all <ArrowRight size={15} /></button></div>
          <div className="updates-table-wrap"><table className="updates-table"><thead><tr><th>APP</th><th>INSTALLED</th><th>LATEST</th><th>RISK</th><th>ACTION</th></tr></thead><tbody>{data.products.slice(0, 5).map((app) => <tr key={app.id}><td><div className="app-cell"><AppLogo product={app} /><strong>{app.name}</strong></div></td><td>{app.version}</td><td>{app.latest}</td><td><span className={`risk-chip ${app.risk.toLowerCase()}`}>{app.risk}</span></td><td><div className="row-actions"><button className="update-now" onClick={() => notify('Update execution is not enabled in this increment. No device change was made.')}>Update now</button><button className="schedule" onClick={() => notify('Scheduling is not enabled in this increment. No device change was made.')}>Schedule</button></div></td></tr>)}</tbody></table>{data.products.length === 0 && <div className="empty-state">{stateText(data)}</div>}</div>
        </section>
        <section className="panel timeline-panel"><div className="panel-title"><div><h2>Recent Activity</h2><span>Verified events from your Mac fleet</span></div><button className="view-link" onClick={() => setPage('Activity')}>Activity log <ArrowRight size={15} /></button></div><div className="timeline">{data.activity.slice(0, 3).map((item, index) => <div className="timeline-item" key={item.id}><div className="timeline-check"><Check size={15} /></div>{index < 2 && <div className="timeline-link" />}<strong>{item.title}</strong><span>{item.detail}</span><time>{item.time}</time></div>)}</div></section>
      </div>
      <aside className="assistant-panel"><div className="assistant-head"><Sparkles size={20} fill="currentColor" /><h2>AI Update Assistant</h2><span>RECOMMENDATION ONLY</span></div><div className="assistant-body"><div className="assistant-summary"><div className="assistant-brain"><Sparkles size={23} /></div><div><strong>{Math.min(3, data.products.length)} recommendations to review</strong><p>Advisory only. Review sources and policy before any update.</p></div></div><div className="recommendations">{data.products.slice(0, 3).map((app) => <div className="recommendation" key={app.id}><AppLogo product={app} /><div><strong>{app.name}</strong><p>{app.note}</p></div></div>)}</div><button className="apply-recommendations" onClick={() => notify('Recommendations are advisory only. No app has been approved or updated.')}>Review recommendations <ArrowRight size={16} /></button><div className="assistant-source"><LockKeyhole size={12} /> Sources: inventory and approved vendor metadata</div></div></aside>
    </div>}
  </>
}

function MetricCard({ icon, value, label, kind, detail }: { icon: React.ReactNode; value: number | string; label: string; kind: string; detail: string }) {
  return <article className={`metric-card ${kind}`}><span className="metric-eyebrow">{label}</span><div className="metric-icon">{icon}</div><strong className="metric-value">{typeof value === 'number' ? value.toLocaleString() : value}</strong><div className="metric-progress"><i /></div><small>{detail}</small></article>
}

const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

async function decideApplication(applicationId: string, classification: 'approved' | 'blocked' | 'pending_review'): Promise<void> {
  const token = await getAccessToken()
  const response = await fetch(`${getApiRoot()}/api/v1/applications/${encodeURIComponent(applicationId)}/decision`, {
    method: 'PUT',
    headers: { Accept: 'application/json', 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
    body: JSON.stringify({ classification }),
  })
  if (!response.ok) throw new Error(response.status === 403 ? 'Only administrators can approve or block applications.' : `Decision failed (${response.status})`)
}

function MyApps({ products, search, setSearch, notify, loading, error }: { products: Product[]; search: string; setSearch: (value: string) => void; notify: (message: string) => void; loading: boolean; error: string }) {
  return <><div className="subpage-heading"><div><span className="eyebrow">MANAGED APPLICATIONS</span><h1>My Apps</h1><p>Installed applications and update availability across your managed fleet.</p></div><button className="scan-button" onClick={() => notify('Scan requests are not enabled in this increment. No device change was made.')}><Activity size={16} /> Scan inventory</button></div><section className="panel inventory-panel"><div className="inventory-toolbar"><label><Search size={16} /><input aria-label="Search applications" placeholder="Search applications..." value={search} onChange={(event) => setSearch(event.target.value)} /></label><button onClick={() => notify('Inventory filters will be available with the full application inventory API.')}><SlidersHorizontal size={15} /> Filters</button></div>{error && <div className="inventory-error" role="alert"><AlertTriangle size={16} />{error}</div>}{loading ? <div className="empty-inventory" role="status"><span className="spinner" />Loading application inventory…</div> : <div className="inventory-table-wrap"><table className="updates-table inventory-table"><thead><tr><th>APPLICATION</th><th>INSTALLED</th><th>LATEST</th><th>OWNER STATUS</th><th>RISK</th><th>DEVICES</th><th>DECISION</th><th>ACTION</th></tr></thead><tbody>{products.map((app) => { const status = app.status ?? (app.latest !== '—' && app.version !== app.latest ? 'Update ready' : 'Current'); return <tr key={app.id}><td><div className="app-cell"><AppLogo product={app} /><div><strong>{app.name}</strong><small>{app.bundleId ?? app.vendor ?? ''}</small></div></div></td><td>{app.version}</td><td>{app.latest}</td><td><span className={`inventory-status status-${status.toLowerCase().replaceAll(' ', '-')}`}><i />{app.ownerStatus ?? 'Approved'}</span><small className="status-detail">{status}</small></td><td><span className={`risk-chip ${app.risk.toLowerCase()}`}>{app.risk}</span></td><td>{app.devices ?? '—'}</td><td>{uuidPattern.test(app.id) ? <span className="decision-actions"><button onClick={() => void decideApplication(app.id, 'approved').then(() => notify(`${app.name} approved. Macs apply this at their next sync.`)).catch((e: Error) => notify(e.message))}>Approve</button> <button onClick={() => void decideApplication(app.id, 'blocked').then(() => notify(`${app.name} blocked. Macs apply this at their next sync.`)).catch((e: Error) => notify(e.message))}>Block</button> <PolicyEditor applicationId={app.id} name={app.name} notify={notify} /></span> : '—'}</td><td><button className={status === 'Update ready' ? 'update-now' : 'schedule'} disabled={status !== 'Update ready'} onClick={() => notify('Update execution is not enabled in this increment. No device change was made.')}>{status === 'Update ready' ? 'Review update' : status}</button></td></tr> })}</tbody></table>{products.length === 0 && !error && <div className="empty-inventory"><Search size={22} /><strong>{search ? 'No apps match your search' : 'No application inventory'}</strong><span>{search ? 'Try another name or clear the search.' : 'No inventory is available in this data source.'}</span>{search && <button onClick={() => setSearch('')}>Clear search</button>}</div>}</div>}<div className="inventory-foot"><LockKeyhole size={13} /> Updates require admin approval, a trusted source, and successful signature validation.</div></section></>
}

function AppLogo({ product }: { product: Product }) { return <div className={`app-logo ${product.tone}`} aria-hidden="true">{product.mark}</div> }
function stateText(data: PortalData) { return data.products.length ? 'No matching apps.' : 'No application inventory is available in this data source.' }

function ModulePage({ page, setPage }: { page: Page; setPage: (page: Page) => void }) {
  return <div className="module-empty"><div className="module-icon"><Laptop size={22} /></div><span className="eyebrow">APP GUARDIAN</span><h1>{page}</h1><p>This workspace is ready for its next implementation increment. Inventory and updates remain available in Overview and My Apps.</p><button className="update-now" onClick={() => setPage('Overview')}>Back to overview</button></div>
}