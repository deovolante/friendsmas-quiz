// Loads a questions file into a game from the terminal (the host remote's
// Setup tab does the same thing).
//   node scripts/import.mjs content/questions.sample.json
import fs from 'node:fs'
const URL = (process.env.SUPABASE_URL ?? 'http://localhost:18321').replace(/\/$/, '')
const KEY = process.env.SUPABASE_KEY ?? 'local'
const file = process.argv[2] ?? 'content/questions.sample.json'
const res = await fetch(`${URL}/rest/v1/rpc/host_import_questions`, {
  method: 'POST',
  headers: { 'Content-Type': 'application/json', apikey: KEY, Authorization: `Bearer ${KEY}` },
  body: JSON.stringify({ p_code: process.env.GAME_CODE ?? 'XMAS', p_secret: process.env.HOST_SECRET ?? 'rehearsal', p_data: JSON.parse(fs.readFileSync(file, 'utf8')) }),
})
const body = await res.json()
if (!res.ok) { console.error(`Import failed: ${body.message}`); process.exit(1) }
console.log(`Imported ${body.imported.rounds} rounds, ${body.imported.questions} questions, ${body.imported.words} spelling words from ${file}`)
