// Read-only probe of the ManageEngine MDM cloud API. Prints response *shapes* only (no device data,
// no tokens), so the output is safe to paste back for review.
//   export ME_CLIENT_ID=... ME_CLIENT_SECRET=... ME_REFRESH_TOKEN=... ME_API_DOMAIN=https://mdm.manageengine.com
//   node deployment/endpoint-central/probe-mdm-api.mjs
const env = (k) => process.env[k] ?? (console.error(`Set ${k}`), process.exit(2))
const shape = (v, d = 0) => Array.isArray(v) ? (v.length ? [shape(v[0], d + 1)] : []) : v && typeof v === 'object' ? Object.fromEntries(Object.entries(v).map(([k, x]) => [k, d < 2 ? shape(x, d + 1) : typeof x])) : typeof v
const accounts = process.env.ME_ACCOUNTS_URL ?? 'https://accounts.zoho.com'   // use accounts.zoho.eu / .in etc. for other data centers

const t = await fetch(`${accounts}/oauth/v2/token`, { method: 'POST', body: new URLSearchParams({ grant_type: 'refresh_token', client_id: env('ME_CLIENT_ID'), client_secret: env('ME_CLIENT_SECRET'), refresh_token: env('ME_REFRESH_TOKEN') }) })
const tj = await t.json().catch(() => ({}))
console.log('token:', t.status, { scope: tj.scope, expires_in: tj.expires_in, error: tj.error })
if (!tj.access_token) process.exit(1)

const headers = { Authorization: `Zoho-oauthtoken ${tj.access_token}`, Accept: 'application/vnd.manageengine.v1+json' }
for (const path of ['/api/v1/mdm/devices?limit=1', '/api/v1/mdm/apps?limit=1']) {
  const r = await fetch(env('ME_API_DOMAIN') + path, { headers })
  const text = await r.text()
  let out; try { out = JSON.stringify(shape(JSON.parse(text))).slice(0, 700) } catch { out = text.slice(0, 160) }
  console.log(path, r.status, out)
}
