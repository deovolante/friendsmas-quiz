// Ad hoc RPC call for poking at a game from the terminal.
//   node scripts/rpc.mjs host_get_state
//   node scripts/rpc.mjs next | close | skip        (host_advance at the current step)
//   node scripts/rpc.mjs host_shuffle '{"p_team_count":4}'
const URL = (process.env.SUPABASE_URL ?? 'http://localhost:18321').replace(/\/$/, '')
const KEY = process.env.SUPABASE_KEY ?? 'local'
const CODE = process.env.GAME_CODE ?? 'XMAS'
const SECRET = process.env.HOST_SECRET ?? 'rehearsal'
async function rpc(fn, args) {
  const res = await fetch(`${URL}/rest/v1/rpc/${fn}`, { method: 'POST', headers: { 'Content-Type': 'application/json', apikey: KEY, Authorization: `Bearer ${KEY}` }, body: JSON.stringify(args) })
  const body = await res.json()
  if (!res.ok) { console.error(`ERR ${body.message}`); process.exit(1) }
  return body
}
let [fn, json] = process.argv.slice(2)
let args = { p_code: CODE, ...(json ? JSON.parse(json) : {}) }
if (['next', 'close', 'skip'].includes(fn)) {
  const s = await rpc('host_get_state', { p_code: CODE, p_secret: SECRET })
  args = { p_code: CODE, p_secret: SECRET, p_expected_step: s.state.step, p_action: fn }
  fn = 'host_advance'
} else if (fn.startsWith('host_')) args.p_secret = SECRET
const body = await rpc(fn, args)
if (process.env.QUIET) console.log(`ok phase=${body?.state?.phase} step=${body?.state?.step}`)
else console.log(JSON.stringify(body, null, 1))
