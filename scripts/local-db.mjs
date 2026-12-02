// Local stand-in for the hosted Supabase project, for development and tests.
// Starts a real Postgres (no Docker), applies the migrations, creates a game,
// and serves the same /rest/v1/rpc/<fn> endpoint supabase-js talks to. Every
// call runs as the `anon` role, so grants are exercised exactly as in
// production. There is no Realtime here: clients fall back to polling.
//
//   node scripts/local-db.mjs            (code XMAS, host secret "rehearsal")
//   GAME_CODE=TEST HOST_SECRET=abc123 node scripts/local-db.mjs

import EmbeddedPostgres from 'embedded-postgres'
import pg from 'pg'
import http from 'node:http'
import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const PG_PORT = Number(process.env.PG_PORT ?? 15432)
const API_PORT = Number(process.env.API_PORT ?? 18321)
const GAME_CODE = process.env.GAME_CODE ?? 'XMAS'
const HOST_SECRET = process.env.HOST_SECRET ?? 'rehearsal'

const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'friendsmas-pg-'))
const server = new EmbeddedPostgres({
  databaseDir: dataDir,
  user: 'postgres',
  password: 'postgres',
  port: PG_PORT,
  persistent: false,
  initdbFlags: ['--encoding=UTF8', '--locale=C'],
  onLog: (m) => process.env.PG_DEBUG && console.log(String(m)),
  onError: (m) => console.error('[postgres]', String(m)),
})

await server.initialise()
await server.start()

const pool = new pg.Pool({ host: 'localhost', port: PG_PORT, user: 'postgres', password: 'postgres', database: 'postgres', max: 10 })

// The bits of a Supabase database the migrations assume.
await pool.query(`
  create role anon nologin;
  create role authenticated nologin;
  create role service_role nologin bypassrls;
  grant usage on schema public to anon, authenticated, service_role;
  create publication supabase_realtime;
`)

const migrationsDir = path.join(root, 'supabase', 'migrations')
for (const file of fs.readdirSync(migrationsDir).filter((f) => f.endsWith('.sql')).sort()) {
  try {
    await pool.query(fs.readFileSync(path.join(migrationsDir, file), 'utf8'))
    console.log(`applied ${file}`)
  } catch (e) {
    console.error(`FAILED ${file}: ${e.message}${e.position ? ` (at char ${e.position})` : ''}${e.where ? `\n${e.where}` : ''}`)
    await server.stop()
    process.exit(1)
  }
}

await pool.query('select public.admin_create_game($1, $2)', [GAME_CODE, HOST_SECRET])
console.log(`game ${GAME_CODE} created (host secret: ${HOST_SECRET})`)

function toParam(v) {
  if (v !== null && typeof v === 'object' && !Array.isArray(v)) return JSON.stringify(v)
  return v
}

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': '*',
  'Access-Control-Allow-Methods': 'GET,POST,OPTIONS',
}

const api = http.createServer(async (req, res) => {
  if (req.method === 'OPTIONS') {
    res.writeHead(204, cors)
    return res.end()
  }
  const m = /^\/rest\/v1\/rpc\/([a-z_]+)$/.exec(new URL(req.url, 'http://x').pathname)
  if (!m || req.method !== 'POST') {
    res.writeHead(404, { ...cors, 'Content-Type': 'application/json' })
    return res.end(JSON.stringify({ message: 'local shim: only POST /rest/v1/rpc/<fn> is served' }))
  }
  let body = ''
  for await (const chunk of req) body += chunk
  const client = await pool.connect()
  try {
    const args = body ? JSON.parse(body) : {}
    const names = Object.keys(args)
    if (names.some((n) => !/^[a-z_]+$/.test(n))) throw new Error('bad argument name')
    const sql = `select public.${m[1]}(${names.map((n, i) => `${n} => $${i + 1}`).join(', ')}) as result`
    await client.query('begin')
    await client.query('set local role anon')
    const out = await client.query(sql, names.map((n) => toParam(args[n])))
    await client.query('commit')
    res.writeHead(200, { ...cors, 'Content-Type': 'application/json' })
    res.end(JSON.stringify(out.rows[0].result))
  } catch (e) {
    await client.query('rollback').catch(() => {})
    res.writeHead(400, { ...cors, 'Content-Type': 'application/json' })
    res.end(JSON.stringify({ message: e.message, code: e.code ?? null }))
  } finally {
    client.release()
  }
})

api.listen(API_PORT, () => {
  console.log(`rpc shim on http://localhost:${API_PORT}  (postgres on ${PG_PORT})`)
  console.log('READY')
})

async function shutdown() {
  api.close()
  await pool.end().catch(() => {})
  await server.stop().catch(() => {})
  fs.rmSync(dataDir, { recursive: true, force: true })
  process.exit(0)
}
process.on('SIGINT', shutdown)
process.on('SIGTERM', shutdown)
