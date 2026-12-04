// Builds the offline backup deck: one self-contained HTML file, made from the
// same questions file the app loads, for running the quiz if the app is down.
//   node scripts/backup-deck.mjs [questions.json] [output.html]
// Pictures referenced as /images/... are read from public/ and embedded, so the
// file needs no internet, server or database. Open it in any browser.
import fs from 'node:fs'
import path from 'node:path'
import crypto from 'node:crypto'
import { fileURLToPath } from 'node:url'

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')
const src = process.argv[2] ?? 'content/questions.sample.json'
const out = process.argv[3] ?? 'dist-backup/quiz-backup.html'

const raw = fs.readFileSync(src, 'utf8')
let data
try { data = JSON.parse(raw) } catch (e) { console.error(`${src} is not valid JSON: ${e.message}`); process.exit(1) }
if (!Array.isArray(data.rounds) || !data.rounds.length) { console.error(`${src} has no rounds`); process.exit(1) }

const warnings = []
const MIME = { '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png', '.gif': 'image/gif', '.webp': 'image/webp', '.svg': 'image/svg+xml', '.avif': 'image/avif' }
const images = {}
const KNOWN = ['multiple_choice', 'music', 'picture_reveal', 'who_in_room', 'closest_wins', 'spelling_bee', 'spelling_knockout', 'final_wager']

data.rounds.forEach((r, ri) => {
  const where = `Round ${ri + 1} (${r.title ?? 'untitled'})`
  if (!KNOWN.includes(r.type)) warnings.push(`${where}: unknown type "${r.type}"; shown as plain questions.`)
  if (r.type === 'spelling_bee') {
    const n = ['easy', 'medium', 'hard'].reduce((a, k) => a + (r.words?.[k]?.length ?? 0), 0)
    if (!n) warnings.push(`${where}: no spelling words.`)
    return
  }
  if (r.type === 'spelling_knockout') {
    if (!r.words?.length) warnings.push(`${where}: no spelling words.`)
    for (const w of r.words ?? []) if (!(w.tier >= 1 && w.tier <= 5)) warnings.push(`${where}: "${w.word}" has tier ${w.tier}; only 1 to 5 are shown.`)
    return
  }
  ;(r.questions ?? []).forEach((q, qi) => {
    const at = `${where}, question ${qi + 1}`
    if (Array.isArray(q.options) && !(Number.isInteger(q.correct) && q.correct >= 0 && q.correct < q.options.length))
      warnings.push(`${at}: "correct" (${q.correct}) does not point at an option.`)
    if (r.type === 'closest_wins' && typeof q.answer !== 'number') warnings.push(`${at}: no numeric answer.`)
    if (q.image && !images[q.image]) {
      if (/^data:/.test(q.image)) return
      if (/^https?:/.test(q.image)) { warnings.push(`${at}: picture is on the internet (${q.image}) and will not show offline.`); return }
      const file = path.join(root, 'public', q.image.replace(/^\//, ''))
      const mime = MIME[path.extname(file).toLowerCase()]
      if (!fs.existsSync(file) || !mime) { warnings.push(`${at}: picture ${q.image} not found in public/.`); return }
      images[q.image] = `data:${mime};base64,${fs.readFileSync(file).toString('base64')}`
    }
  })
})

const payload = {
  id: crypto.createHash('sha1').update(raw).digest('hex').slice(0, 10),
  title: data.title ?? 'Friendsmas Quiz',
  subtitle: data.subtitle ?? 'Friendsmas',
  source: path.basename(src),
  built: new Date().toLocaleString('en-GB', { dateStyle: 'medium', timeStyle: 'short' }),
  rounds: data.rounds,
  images,
  warnings,
}
// Escape "<" so nothing in the questions can close the script tag.
const json = JSON.stringify(payload).replace(/</g, '\\u003c')
const template = fs.readFileSync(path.join(root, 'scripts/backup-template.html'), 'utf8')
const html = template.replace('/*__QUIZ_DATA__*/', () => json)

fs.mkdirSync(path.dirname(out), { recursive: true })
fs.writeFileSync(out, html)
const qs = data.rounds.reduce((n, r) => n + (r.questions?.length ?? 0), 0)
console.log(`Backup deck: ${out} (${(html.length / 1024).toFixed(0)} KB, ${data.rounds.length} rounds, ${qs} questions, ${Object.keys(images).length} pictures embedded)`)
for (const w of warnings) console.warn(`  ! ${w}`)
