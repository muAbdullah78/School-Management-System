/**
 * After one visit with a connection, does every screen open offline?
 *
 * WHY THIS EXISTS
 *
 * The app used to be one 2.2 MB script, so a device that had loaded it once
 * had all of it. It is now a file per screen (web/src/screens.ts), and that
 * opened two ways for the offline app to break that no unit test can see,
 * because both are about what a service worker and a browser actually do:
 *
 *   * A screen nobody had opened was never fetched, so offline it was not
 *     there. The Windows program, which opens the app offline from the
 *     worker's copy (desktop/ui/index.html), would have failed the same way.
 *     The build now writes every file into the worker (web/scripts/
 *     worker-assets.mjs), which fetches them all when it installs.
 *   * After a deploy, a page still open asks for files that no longer exist.
 *     The app reloads once to fetch the new version (web/src/lib/chunks.ts);
 *     it must not loop, and offline it must say what is wrong instead.
 *
 * WHAT IT DOES. Serves the build the way Cloudflare does (any unknown path
 * gets index.html at 200), opens it once in a fresh browser profile, then stops
 * the server and takes the browser offline, and asks:
 *
 *   1. Is every file of the build on the device, and does the app open?
 *   2. Do screens that were never opened (sign-up, staff check-in) open?
 *   3. A screen whose file is missing says it is not on this device, once,
 *      without reloading.
 *   4. Back online, a deploy deletes the files of earlier builds and fetches
 *      any file the device is missing.
 *   5. A deploy lands while the app is open, and the app is opened again
 *      while the new version takes over: every page loads, every version
 *      takes over. Before the background fetch of screens learned to wait for
 *      the worker (web/src/lib/serviceWorker.ts), such a page load could hang
 *      for good.
 *   6. Without a worker, a screen whose file was replaced by a deploy reloads
 *      exactly once and opens.
 *
 * NOT IN CI, like check-blank-page.mjs: it needs Playwright and a Chromium
 * download, which web/ deliberately does not carry. Run it by hand when
 * touching public/sw.js, src/screens.ts, src/lib/chunks.ts, the worker list in
 * vite.config.ts or the error boundaries:
 *
 *   cd web && VITE_SUPABASE_URL=https://probe.supabase.co \
 *             VITE_SUPABASE_ANON_KEY=probe-anon-key-not-real npm run build
 *   node scripts/check-offline-screens.mjs
 *
 * It needs no network: the Supabase host is unroutable and every call to it
 * is answered by a route handler.
 */
import { createRequire } from 'node:module'
import { spawn } from 'node:child_process'
import { cpSync, mkdtempSync, readFileSync, writeFileSync, rmSync, appendFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { readWorkerAssets } from '../web/scripts/worker-assets.mjs'

const require = createRequire(import.meta.url)
let chromium
try { ({ chromium } = require('playwright')) } catch {
  ({ chromium } = createRequire('/opt/node22/lib/node_modules/')('playwright'))
}

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..')
const DIST = join(ROOT, 'web', 'dist')
const PORT = 8933
const ORIGIN = `http://127.0.0.1:${PORT}`

let failures = 0
function ok(cond, label) {
  console.log(`${cond ? 'PASS  ' : 'FAIL  '}${label}`)
  if (!cond) failures++
}

function serve(dir) {
  return spawn('python3', [join(ROOT, 'scripts', 'spa-server.py'), dir, String(PORT)], { stdio: 'ignore' })
}
const pause = (ms) => new Promise((r) => setTimeout(r, ms))
/** The promise's answer, or `fallback` if it has none within ms: a page stuck loading never answers. */
const within = (promise, ms, fallback) => Promise.race([promise, pause(ms).then(() => fallback)])

/** No network: the Supabase host is answered here. Sign-up's lists are empty. */
async function answerSupabase(page) {
  await page.route('**probe.supabase.co**', (r) => r.fulfill({
    status: 200,
    contentType: 'application/json',
    body: r.request().url().includes('/rpc/fn_signup') ? '[]' : '{}',
  }))
}

async function textAppears(page, re, timeout = 15000) {
  return page.waitForFunction((src) => new RegExp(src, 'i').test(document.body.innerText),
    re.source, { timeout }).then(() => true, () => false)
}

const work = mkdtempSync(join(tmpdir(), 'offline-screens-'))
const site = join(work, 'site')
cpSync(DIST, site, { recursive: true })
const worker = readFileSync(join(site, 'sw.js'), 'utf8')
const files = readWorkerAssets(worker) ?? []
const CACHE = /const CACHE = '([^']+)'/.exec(worker)?.[1]
const signupFile = files.find((f) => /^\/assets\/Signup-/.test(f))
if (!files.length || !CACHE || !signupFile) {
  console.log(`FAIL  the build in web/dist has no worker list, cache name or sign-up file (${files.length} files, cache ${CACHE}): build it first`)
  process.exit(1)
}

let server = serve(site)
await pause(1000)
const browser = await chromium.launch()
const profile = mkdtempSync(join(tmpdir(), 'offline-profile-'))
const ctx = await chromium.launchPersistentContext(profile, {})
const page = await ctx.newPage()
await answerSupabase(page)

const keptNow = () => page.evaluate(async (name) => {
  const c = await caches.open(name)
  return (await c.keys()).map((r) => new URL(r.url).pathname)
}, CACHE)

// ---------------------------------------------------------------------------
// 1. One visit with a connection keeps the whole app on the device.
// ---------------------------------------------------------------------------
await page.goto(`${ORIGIN}/login`, { waitUntil: 'load' })
await page.waitForFunction(() => navigator.serviceWorker.controller !== null, null, { timeout: 20000 })
  .catch(() => {})
let kept = []
for (let i = 0; i < 60; i++) {
  kept = await keptNow()
  if (files.every((f) => kept.includes(f))) break
  await pause(500)
}
const missing = files.filter((f) => !kept.includes(f))
ok(missing.length === 0,
  `after one visit, all ${files.length} files of the app are on the device` +
  (missing.length ? ` (missing ${missing.length}: ${missing.slice(0, 3).join(', ')})` : ''))
ok(kept.includes('/index.html'), '  and so is the page that starts it')

// Offline: nothing answers, and the browser says it is offline.
server.kill()
await ctx.setOffline(true)

await page.goto(`${ORIGIN}/login`, { waitUntil: 'load' }).catch(() => {})
ok(await textAppears(page, /Sign in/), 'offline, the app opens')

// ---------------------------------------------------------------------------
// 2. Screens never opened on this device open from the copy on it.
// ---------------------------------------------------------------------------
await page.goto(`${ORIGIN}/signup`, { waitUntil: 'load' }).catch(() => {})
ok(await textAppears(page, /Start your free trial/),
  'offline, sign-up opens though it was never opened on this device')
await page.goto(`${ORIGIN}/checkin`, { waitUntil: 'load' }).catch(() => {})
ok(await textAppears(page, /Staff check-in/),
  'offline, staff check-in opens though it was never opened on this device')

// ---------------------------------------------------------------------------
// 3. A screen whose file is not on the device says so, without a reload loop.
// ---------------------------------------------------------------------------
await page.evaluate(async ({ name, file }) => (await caches.open(name)).delete(file),
  { name: CACHE, file: signupFile })
{
  const documents = []
  const onReq = (r) => { if (r.resourceType() === 'document') documents.push(r.url()) }
  page.on('request', onReq)
  await page.goto(`${ORIGIN}/signup`, { waitUntil: 'load' }).catch(() => {})
  const said = await textAppears(page, /This screen is not on this device yet/)
  await pause(1500)
  page.off('request', onReq)
  ok(said, 'offline, a screen whose file is missing says it is not on this device yet')
  ok(await page.evaluate(() => [...document.querySelectorAll('button')].some((b) => b.textContent === 'Reload')),
    '  and offers Reload')
  ok(documents.length === 1, `  and does not reload by itself while offline (${documents.length} page load(s))`)
}

// ---------------------------------------------------------------------------
// 4. Back online, a deploy deletes old files and fetches missing ones.
// ---------------------------------------------------------------------------
await ctx.setOffline(false)
server = serve(site)
await pause(1000)
const OLD = '/assets/RetiredScreen-0ldbu1ld.js'
await page.evaluate(async ({ name, old }) => (await caches.open(name)).put(old,
  new Response('export {}', { headers: { 'Content-Type': 'text/javascript' } })), { name: CACHE, old: OLD })
// The next deploy: any change to the worker is a new worker.
appendFileSync(join(site, 'sw.js'), '\n// the next build\n')
let tidy = false
let refilled = false
let hung = 0
for (let i = 0; i < 8 && !(tidy && refilled); i++) {
  const loaded = await page.goto(`${ORIGIN}/login`, { waitUntil: 'load', timeout: 10000 }).then(() => true, () => false)
  if (!loaded) hung++
  await pause(1500)
  kept = await within(keptNow(), 5000, kept)
  tidy = !kept.includes(OLD)
  refilled = files.every((f) => kept.includes(f))
}
ok(tidy, 'a deploy deletes the files of earlier builds from the device')
ok(refilled, '  and fetches any file of the app the device was missing')
ok(hung === 0, `  and no page load hangs meanwhile (${hung} did)`)

await ctx.close()
rmSync(profile, { recursive: true, force: true })

// ---------------------------------------------------------------------------
// 5. A deploy that lands while the app is open, and the app opened again.
// ---------------------------------------------------------------------------
// After a deploy, opening the app finds the new worker, which installs while
// that page fetches every screen in the background. If that fetch went
// through the old worker, Chrome held the takeover back until it ended, and
// opening the app again ended it, at the very moment of the changeover, which
// Chrome could lose: that page load hung for good. So each round stages a
// deploy, opens the app, and opens it again a moment later, inside that
// window, at a different moment each round. Every page must load, and every
// new version must take over.
{
  writeFileSync(join(site, 'sw.js'), worker)
  const dir = mkdtempSync(join(tmpdir(), 'offline-profile-'))
  const c = await chromium.launchPersistentContext(dir, {})
  const p = await c.newPage()
  await answerSupabase(p)
  await p.goto(`${ORIGIN}/login`, { waitUntil: 'load' })
  await p.waitForFunction(() => navigator.serviceWorker.controller !== null, null, { timeout: 20000 })
    .catch(() => {})
  await pause(3000)
  const open = () => p.goto(`${ORIGIN}/login`, { waitUntil: 'load', timeout: 10000 }).then(() => true, () => false)
  const keys = () => within(p.evaluate(async (name) =>
    (await (await caches.open(name)).keys()).map((r) => new URL(r.url).pathname), CACHE), 5000, null)
  let stuck = 0
  let tookOver = 0
  const rounds = [400, 700, 1000, 1300]
  for (const [i, gap] of rounds.entries()) {
    // A file of an earlier build: the new worker deletes it when it takes over.
    await within(p.evaluate(async ({ name, old }) => (await caches.open(name)).put(old,
      new Response('export {}', { headers: { 'Content-Type': 'text/javascript' } })), { name: CACHE, old: OLD }), 5000)
    appendFileSync(join(site, 'sw.js'), `\n// deploy ${i + 1}\n`)
    if (!(await open())) stuck++
    await pause(gap)
    if (!(await open())) stuck++
    // Time to take over, then open once more so nothing is left in between.
    let gone = false
    for (let t = 0; t < 6 && !gone; t++) {
      await pause(1000)
      const now = await keys()
      if (now === null) { stuck++; if (!(await open())) stuck++; continue }
      gone = !now.includes(OLD)
    }
    if (gone) tookOver++
  }
  ok(stuck === 0, `the app opened again while a deploy takes over always loads (${stuck} load(s) hung)`)
  ok(tookOver === rounds.length, `  and every new version takes over (${tookOver} of ${rounds.length})`)
  await c.close()
  rmSync(dir, { recursive: true, force: true })
}

// ---------------------------------------------------------------------------
// 6. With no worker, a file replaced by a deploy: one reload, then the screen.
// ---------------------------------------------------------------------------
{
  writeFileSync(join(site, 'sw.js'), worker)
  const plain = await browser.newContext({ serviceWorkers: 'block' })
  const p = await plain.newPage()
  await answerSupabase(p)
  let answered = false
  const shell = readFileSync(join(site, 'index.html'), 'utf8')
  await p.route(`**${signupFile}`, (r) => {
    // The first time, exactly what Cloudflare sends for a file that is gone.
    if (!answered) {
      answered = true
      return r.fulfill({ status: 200, contentType: 'text/html', body: shell })
    }
    return r.continue()
  })
  await p.goto(`${ORIGIN}/login`, { waitUntil: 'load' })
  await textAppears(p, /Sign in/)
  const documents = []
  p.on('request', (r) => { if (r.resourceType() === 'document') documents.push(r.url()) })
  await p.click('text=Start a free 14-day trial')
  const opened = await textAppears(p, /Start your free trial/)
  await pause(1500)
  ok(answered && opened, 'a screen whose file was replaced by a deploy opens after a reload')
  ok(documents.length === 1, `  with exactly one reload (${documents.length})`)
  await plain.close()
}

await browser.close()
server.kill()
rmSync(work, { recursive: true, force: true })
console.log(failures ? `\n${failures} check(s) failed` : '\nevery screen opens offline after one visit')
process.exit(failures ? 1 : 0)
