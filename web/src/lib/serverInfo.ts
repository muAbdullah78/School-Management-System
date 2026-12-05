// Does this build of the app fit the database it is talking to?
//
// Three things ship separately: the website (and the Windows program, which
// opens it) deploys when a change reaches main; the database changes when the
// vendor pastes a bundle; an Android app changes when a phone takes the update
// from Google Play. Migration 0158 gave the database a way to say what it is
// (fn_server_info: the newest migration it has, and the oldest app version it
// still accepts), and this file is the app's half: ask, compare, and say plainly
// which side is behind, instead of letting screens fail one by one with
// "Could not find the function ... in the schema cache".
//
// The same comparison runs before a production build (web/scripts/
// check-live-schema.mjs), so in the normal course of things the app never meets
// a database behind it. This is the net for when it does: a database restored
// from an old backup, a check switched off for an emergency deploy, a phone
// that has not taken an update in months.
import { config } from './config'
import { BUNDLES, REQUIRED_SCHEMA } from './schemaBundles'
import { APP_VERSION, compareVersions } from '@/offline/device'

export { REQUIRED_SCHEMA }

export interface ServerInfo {
  /** The newest migration number the database has recorded (0158 onwards). */
  schema: number
  /** The oldest app version the database still accepts. */
  min_app_version: string
}

/**
 * What asking found.
 *   null:      could not ask (no network, a timeout, the server failing). Nothing
 *              is said: an unreachable server is the offline bar's to report.
 *   'missing': the database answered and has no fn_server_info, so it is older
 *              than migration 0158 and therefore older than this app.
 */
export type ServerAnswer = ServerInfo | 'missing' | null

export type Compat =
  | { kind: 'unknown' }
  | { kind: 'ok'; info: ServerInfo }
  /** have: the database's newest migration, or null when it is older than 0158. */
  | { kind: 'database_behind'; have: number | null; need: number }
  | { kind: 'app_too_old'; have: string; need: string }

const TIMEOUT_MS = 10_000

function isServerInfo(v: unknown): v is ServerInfo {
  const o = v as Partial<ServerInfo> | null
  return !!o && typeof o.schema === 'number' && Number.isFinite(o.schema)
    && typeof o.min_app_version === 'string' && o.min_app_version.length > 0
}

/**
 * Ask the database. A plain request with the public key, not the Supabase
 * client: that client answers reads from the offline copies when the network
 * crawls (readCache.ts), and an old copy of this answer is exactly the wrong
 * one. It works before anybody signs in, which is when an out-of-date phone
 * most needs telling.
 */
export async function fetchServerInfo(
  fetchFn: typeof fetch = (...a) => fetch(...a),
  timeoutMs = TIMEOUT_MS,
): Promise<ServerAnswer> {
  if (!config.supabaseUrl || !config.supabaseAnonKey) return null
  const url = `${config.supabaseUrl.replace(/\/+$/, '')}/rest/v1/rpc/fn_server_info`
  const ctl = typeof AbortController !== 'undefined' ? new AbortController() : null
  const timer = ctl ? setTimeout(() => ctl.abort(), timeoutMs) : null
  try {
    const res = await fetchFn(url, {
      method: 'POST',
      headers: {
        apikey: config.supabaseAnonKey,
        Authorization: `Bearer ${config.supabaseAnonKey}`,
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      body: '{}',
      signal: ctl?.signal,
      cache: 'no-store',
    })
    const body: unknown = await res.json().catch(() => null)
    if (res.ok) return isServerInfo(body) ? body : null
    return isMissingFunctionAnswer(res.status, body) ? 'missing' : null
  } catch {
    return null
  } finally {
    if (timer) clearTimeout(timer)
  }
}

/**
 * The database said the function does not exist, as PostgREST says it: 404
 * with code PGRST202. A 404 with any other body (a proxy, a wrong address) is
 * not that, and says nothing about the database.
 */
export function isMissingFunctionAnswer(status: number, body: unknown): boolean {
  const code = (body as { code?: unknown } | null)?.code
  return status === 404 && code === 'PGRST202'
}

/**
 * Compare. An app the database no longer accepts comes first, because the
 * person holding it is the one who can fix it (take the update) and nothing it
 * does is safe until they do.
 */
export function judge(answer: ServerAnswer, appVersion = APP_VERSION, required = REQUIRED_SCHEMA): Compat {
  if (answer === null) return { kind: 'unknown' }
  if (answer === 'missing') return { kind: 'database_behind', have: null, need: required }
  if (compareVersions(appVersion, answer.min_app_version) < 0) {
    return { kind: 'app_too_old', have: appVersion, need: answer.min_app_version }
  }
  if (answer.schema < required) return { kind: 'database_behind', have: answer.schema, need: required }
  return { kind: 'ok', info: answer }
}

/**
 * The bundle files a database at migration `have` still needs, in the order to
 * paste them. Bundles hold unbroken runs of migrations (build-bundles.sh checks
 * it), so this is every bundle that ends after `have`. Re-pasting the bundle a
 * database is part-way through is safe: each migration is written to be run
 * again.
 */
export function bundlesToPaste(have: number): string[] {
  return BUNDLES.filter(([, , last]) => last > have).map(([file]) => file)
}

/** "0157", as migration numbers are written in file names. */
export function migrationLabel(n: number): string {
  return String(n).padStart(4, '0')
}
