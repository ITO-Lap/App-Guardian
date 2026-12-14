// Usage: DATABASE_URL=postgres://... [DATABASE_SSL=require] node database/apply-migration.mjs database/migrations/0002_endpoint_central_app_map.sql
// Runs one migration file with the repo's own `pg` package, so psql isn't needed.
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
const require = createRequire(new URL('../apps/api/package.json', import.meta.url))
const { Client } = require('pg')

const file = process.argv[2]
if (!file || !process.env.DATABASE_URL) { console.error('Usage: DATABASE_URL=... node database/apply-migration.mjs <migration.sql>'); process.exit(2) }
const client = new Client({ connectionString: process.env.DATABASE_URL, ssl: process.env.DATABASE_SSL === 'require' ? { rejectUnauthorized: true } : undefined })
try {
  await client.connect()
  await client.query(readFileSync(file, 'utf8'))   // file wraps itself in BEGIN/COMMIT
  console.log(`Applied ${file}`)
} catch (error) {
  console.error(`Failed: ${error.message}`); process.exitCode = 1
} finally { await client.end().catch(() => {}) }
