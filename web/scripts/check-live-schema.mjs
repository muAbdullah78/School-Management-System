#!/usr/bin/env node
// Before a production build: is the live database ready for this version of
// the app? If not, stop the build, so the version already live stays live.
//
// WHY. The website deploys itself when a change reaches main, and an Android
// release ships to phones that cannot be called back. The database changes only
// when the vendor pastes a bundle. Nothing used to compare them, so the website
// could go live calling functions its database did not have yet, and every
// school saw errors at once.
//
// WHEN IT RUNS. `npm run build` runs it first, everywhere, and it decides:
//   * Cloudflare's production build (Workers Builds sets WORKERS_CI=1 and
//     WORKERS_CI_BRANCH; the older Pages flow sets CF_PAGES=1 and
//     CF_PAGES_BRANCH; production is SCHEMA_GATE_BRANCH, default main): checks.
//   * SCHEMA_GATE=required (the Android release workflow sets it): checks.
//   * SCHEMA_GATE=off: skips, saying so. For an emergency deploy while the
//     database cannot be reached; set it in the build's settings, then remove it.
//   * Anything else (a pull request, a preview branch, a laptop): skips quietly.
//
// WHAT IT CHECKS, against fn_server_info (migration 0158), with the public key:
//   * the database's newest migration is at least the one this build needs
//     (REQUIRED_SCHEMA in src/lib/schemaBundles.ts, written by
//     supabase/build-bundles.sh), and
//   * the database still accepts this build's app version ("version" in
//     web/package.json, which vite.config.ts stamps in as APP_VERSION,
//     against fn__min_app_version).
// It fails closed: a database it cannot reach stops the build, because "could
// not check" is not "fine". The message says what to do in each case.
import { readFileSync } from 'node:fs'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { dirname, resolve } from 'node:path'

const HERE = dirname(fileURLToPath(import.meta.url))
const WEB = resolve(HERE, '..')

/** Should this build be checked? Returns 'check', 'skip' or 'off'. */
export function gateMode(env) {
  const flag = (env.SCHEMA_GATE ?? '').trim().toLowerCase()
  if (flag === 'off') return 'off'
  if (flag === 'required') return 'check'
  const branch = (env.SCHEMA_GATE_BRANCH ?? '').trim() || 'main'
  if (env.WORKERS_CI === '1' && (env.WORKERS_CI_BRANCH ?? '') === branch) return 'check'
  if (env.CF_PAGES === '1' && (env.CF_PAGES_BRANCH ?? '') === branch) return 'check'
  return 'skip'
}

/** REQUIRED_SCHEMA and the bundle list, from the generated file. */
export function readSchemaBundles(text) {
  const required = Number(text.match(/^export const REQUIRED_SCHEMA = (\d+)$/m)?.[1])
  const bundles = [...text.matchAll(/^\s*\['([^']+)', (\d+), (\d+)\],$/gm)]
    .map((m) => [m[1], Number(m[2]), Number(m[3])])
  if (!Number.isInteger(required) || required <= 0 || bundles.length === 0) {
    throw new Error('src/lib/schemaBundles.ts could not be read. Run ./supabase/build-bundles.sh.')
  }
  return { required, bundles }
}

/** The app version: "version" in web/package.json (the text of the file). */
export function readAppVersion(text) {
  let v
  try { v = JSON.parse(text).version } catch { v = undefined }
  if (typeof v !== 'string' || !/^[0-9]+(\.[0-9]+){0,3}$/.test(v)) {
    throw new Error('"version" in web/package.json is missing or not like 1.0.0.')
  }
  return v
}

/** -1, 0 or 1, comparing dotted versions part by part (as device.ts does). */
export function compareVersions(a, b) {
  const pa = a.split('.').map((x) => parseInt(x, 10) || 0)
  const pb = b.split('.').map((x) => parseInt(x, 10) || 0)
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const d = (pa[i] ?? 0) - (pb[i] ?? 0)
    if (d !== 0) return d < 0 ? -1 : 1
  }
  return 0
}

const label = (n) => String(n).padStart(4, '0')

function pasteList(bundles, have) {
  return bundles.filter(([, , last]) => last > have).map(([f]) => `    supabase/bundles/${f}`).join('\n')
}

const THEN = 'Then run supabase/verify.sql, and start this build again (Cloudflare: Retry build; '
  + 'Android: run the release again).'

/**
 * The verdict on what the database answered. `answer` is
 *   { status, body } for an HTTP answer, or { error } when there was none.
 * Returns { ok, message }.
 */
export function decide(answer, { required, bundles, appVersion }) {
  if (answer.error) {
    return {
      ok: false,
      message: `Could not reach the database to check it is ready for this version (${answer.error}).\n`
        + 'Start the build again in a few minutes. If the database is down and this deploy cannot wait,\n'
        + 'set SCHEMA_GATE=off in the build settings for this one build, and remove it afterwards.',
    }
  }
  const { status, body } = answer
  if (status === 404 && body && body.code === 'PGRST202') {
    return {
      ok: false,
      message: `The live database is older than migration 0158, and this version of the app needs ${label(required)}.\n`
        + 'Run supabase/repair/detect.sql in the Supabase SQL editor: it names every bundle the database lacks.\n'
        + `Paste each one, one at a time, in order, ending with supabase/bundles/${bundles[bundles.length - 1][0]}.\n${THEN}`,
    }
  }
  if (status === 401 || status === 403) {
    return {
      ok: false,
      message: `The database refused the public key (HTTP ${status}). Check VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY\n`
        + 'in the build settings: they must be the live project\'s URL and its anon (public) key.',
    }
  }
  const schema = body && typeof body.schema === 'number' ? body.schema : NaN
  const minApp = body && typeof body.min_app_version === 'string' ? body.min_app_version : ''
  if (status < 200 || status >= 300 || !Number.isFinite(schema) || !minApp) {
    return {
      ok: false,
      message: `The database gave an answer this check does not understand (HTTP ${status}): ${JSON.stringify(body).slice(0, 300)}\n`
        + 'Start the build again in a few minutes. If it keeps happening, set SCHEMA_GATE=off for one build and look into it.',
    }
  }
  if (schema < required) {
    return {
      ok: false,
      message: `The live database has migrations up to ${label(schema)}; this version of the app needs ${label(required)}.\n`
        + 'The version already live stays live. To ship this one, paste these into the Supabase SQL editor,\n'
        + `one at a time, in this order, pressing Run for each:\n${pasteList(bundles, schema)}\n${THEN}`,
    }
  }
  if (compareVersions(appVersion, minApp) < 0) {
    return {
      ok: false,
      message: `The live database no longer accepts app version ${appVersion} (it needs ${minApp} or newer).\n`
        + 'Raise "version" in web/package.json (and mobile/package.json) to the release that brought that change.',
    }
  }
  return {
    ok: true,
    message: `The live database is ready: it has migrations up to ${label(schema)} and this build needs ${label(required)}; `
      + `it accepts app version ${appVersion} (oldest accepted: ${minApp}).`,
  }
}

/** Ask the live database, a few times, before giving up. */
export async function askDatabase(url, key, fetchFn = fetch, tries = 3, delayMs = 2000) {
  const endpoint = `${url.replace(/\/+$/, '')}/rest/v1/rpc/fn_server_info`
  let last = 'no answer'
  for (let i = 0; i < tries; i++) {
    if (i > 0) await new Promise((r) => setTimeout(r, delayMs * i))
    try {
      const res = await fetchFn(endpoint, {
        method: 'POST',
        headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json', Accept: 'application/json' },
        body: '{}',
        signal: AbortSignal.timeout(15_000),
      })
      const body = await res.json().catch(() => null)
      // A server error is worth another try; any other answer is the answer.
      if (res.status >= 500) { last = `HTTP ${res.status}`; continue }
      return { status: res.status, body }
    } catch (e) {
      last = e instanceof Error ? e.message : String(e)
    }
  }
  return { error: last }
}

/** The Supabase settings the build will bake in: the environment, then web/.env files, as Vite reads them. */
async function supabaseSettings(env) {
  let url = env.VITE_SUPABASE_URL
  let key = env.VITE_SUPABASE_ANON_KEY
  if (!url || !key) {
    try {
      const { loadEnv } = await import('vite')
      const fromFiles = loadEnv('production', WEB, 'VITE_')
      url ||= fromFiles.VITE_SUPABASE_URL
      key ||= fromFiles.VITE_SUPABASE_ANON_KEY
    } catch { /* vite not installed: only the environment counts */ }
  }
  return { url, key }
}

async function main() {
  const mode = gateMode(process.env)
  if (mode === 'skip') {
    console.log('live database check: not a production build, skipped')
    return 0
  }
  if (mode === 'off') {
    console.log('::warning::live database check: SCHEMA_GATE=off, so this build was NOT checked against the live database. Remove the setting after this deploy.')
    return 0
  }
  const { required, bundles } = readSchemaBundles(readFileSync(resolve(WEB, 'src/lib/schemaBundles.ts'), 'utf8'))
  const appVersion = readAppVersion(readFileSync(resolve(WEB, 'package.json'), 'utf8'))
  const { url, key } = await supabaseSettings(process.env)
  if (!url || !key) {
    console.error('::error::live database check: VITE_SUPABASE_URL and VITE_SUPABASE_ANON_KEY are not set for this build, '
      + 'so the app would open on "not configured". Set them in the build settings.')
    return 1
  }
  const verdict = decide(await askDatabase(url, key), { required, bundles, appVersion })
  if (verdict.ok) {
    console.log(`live database check: ${verdict.message}`)
    return 0
  }
  console.error('::error::live database check: this build was stopped before anything was deployed.')
  console.error(verdict.message)
  return 1
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  main().then((code) => process.exit(code), (e) => {
    console.error(`::error::live database check failed to run: ${e instanceof Error ? e.message : e}`)
    process.exit(1)
  })
}
