// When the app breaks, the vendor hears of it (migration 0159).
//
// Until now an error on a phone or in a browser was seen by the one person it
// happened to. Google Play reports a native crash of the Android app, but this
// app is a web page inside that app, so none of its errors ever reached Play.
//
// WHAT IS SENT: what broke (the message, the first part of the stack), where
// (the screen's path, with ids taken out), and in what (web, Android or
// Windows; the app version and build; the browser). NOTHING the person typed:
// no names, no amounts, no form contents. Text shaped like an email address, a
// phone or CNIC number or a login token is replaced here AND again by the
// server, which is the only place that can promise it. The database records the
// school and the role, never who.
//
// WHAT IS CAUGHT:
//   * crash      a screen that could not draw (ErrorBoundary);
//   * error      an error nothing caught, and the database answering a request
//                with a fault in its own code (a column or function that is not
//                there, a statement timeout), which no screen can explain;
//   * rejection  a promise that failed with nothing to catch it;
//   * sync       the offline engine failing for a reason that is not the network.
// Noise is dropped: a lost connection, a request cancelled on purpose, browser
// extensions, the known harmless browser warnings, and a file from an older
// deploy (the app reloads itself for that).
//
// HOW IT IS SENT: through fn_report_app_error, for a signed-in user only (the
// database accepts nothing from an anonymous caller). Until then reports wait
// in this browser's storage, at most 20, and go after the next sign-in or when
// the connection returns. Each kind of error is sent once per page load, and
// at most 10 reports per page load, so a screen failing in a loop cannot flood
// anything. A report that cannot be sent is kept, never retried in a loop, and
// sending never reports its own failure.
import type { SupabaseClient } from '@supabase/supabase-js'
import { APP_BUILD, APP_VERSION, platform } from '@/offline/device'
import { CHUNK_ERROR } from './chunks'

export type ReportKind = 'crash' | 'error' | 'rejection' | 'sync'

export interface ErrorReport {
  kind: ReportKind
  platform: 'web' | 'android' | 'windows'
  app_version: string
  build: string
  message: string
  stack: string | null
  route: string | null
  user_agent: string | null
}

const QUEUE_KEY = 'sm.error_reports'
const MAX_QUEUED = 20
const MAX_PER_PAGE = 10
const REPORT_RPC = 'fn_report_app_error'

/** The same replacements the server makes (fn__scrub_report_text), in the same order. */
export function scrub(text: string, max: number): string {
  return text
    .replace(/[\u0000-\u001f\u007f]+/g, ' ')
    .replace(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/g, '[email]')
    .replace(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/g, '[token]')
    .replace(/[A-Za-z0-9_-]{40,}/g, '[token]')
    .replace(/[0-9]{7,}/g, '[number]')
    .trim()
    .slice(0, max)
}

const NOISE: RegExp[] = [
  /ResizeObserver loop/i,
  /^Script error\.?$/i,
  /failed to fetch|networkerror|load failed|network request failed|network connection was lost|err_network|err_internet_disconnected/i,
  /aborterror|the operation was aborted|signal is aborted|user aborted/i,
  // A file from an older deploy, or never fetched before the connection went
  // (lib/chunks.ts): the app reloads itself or says so.
  CHUNK_ERROR,
  /non-error promise rejection captured/i,
]
const EXTENSION = /(chrome|moz|safari(-web)?)-extension:\/\//i

function messageOf(e: unknown): string {
  if (e instanceof Error) return e.message || e.name
  if (typeof e === 'string') return e
  const m = (e as { message?: unknown } | null)?.message
  if (typeof m === 'string') return m
  try { return JSON.stringify(e) ?? String(e) } catch { return String(e) }
}

function stackOf(e: unknown): string | null {
  const s = (e as { stack?: unknown } | null)?.stack
  return typeof s === 'string' && s ? s : null
}

/** Worth sending? Network trouble, cancellations and extensions are not the app's faults. */
export function isNoise(message: string, stack: string | null): boolean {
  if (!message.trim()) return true
  if (NOISE.some((r) => r.test(message))) return true
  return !!stack && EXTENSION.test(stack)
}

/** The report as it will be sent, or null for noise. */
export function buildReport(kind: ReportKind, e: unknown, extraStack?: string | null): ErrorReport | null {
  const message = messageOf(e)
  const rawStack = [stackOf(e), extraStack].filter(Boolean).join('\n') || null
  if (isNoise(message, rawStack)) return null
  const route = typeof location !== 'undefined' ? location.pathname : null
  const agent = typeof navigator !== 'undefined' ? navigator.userAgent : null
  return {
    kind,
    platform: platform(),
    app_version: APP_VERSION,
    build: APP_BUILD,
    message: scrub(message, 300) || 'unknown error',
    stack: rawStack ? scrub(rawStack, 2000) || null : null,
    route: route ? route.slice(0, 120) : null,
    user_agent: agent ? scrub(agent, 200) || null : null,
  }
}

/** One kind of error, for "once per page load". */
function fingerprint(r: ErrorReport): string {
  return `${r.kind}|${r.message}|${(r.stack ?? '').split('\n').slice(0, 2).join('|')}`
}

function readQueue(): ErrorReport[] {
  try {
    const raw = localStorage.getItem(QUEUE_KEY)
    const v = raw ? JSON.parse(raw) as unknown : []
    return Array.isArray(v) ? v as ErrorReport[] : []
  } catch {
    return []
  }
}

function writeQueue(q: ErrorReport[]): void {
  try {
    if (q.length) localStorage.setItem(QUEUE_KEY, JSON.stringify(q.slice(-MAX_QUEUED)))
    else localStorage.removeItem(QUEUE_KEY)
  } catch { /* storage off or full: the report is lost, which is acceptable */ }
}

let client: SupabaseClient | null = null
const seen = new Set<string>()
let sentThisPage = 0
let flushing = false

/** Record an error. Safe to call from anywhere, any number of times; never throws. */
export function reportError(kind: ReportKind, e: unknown, extraStack?: string | null): void {
  try {
    const r = buildReport(kind, e, extraStack)
    if (!r) return
    const fp = fingerprint(r)
    if (seen.has(fp) || sentThisPage >= MAX_PER_PAGE) return
    seen.add(fp)
    sentThisPage++
    const q = readQueue()
    if (!q.some((x) => fingerprint(x) === fp)) writeQueue([...q, r])
    void flushErrorReports()
  } catch { /* reporting must never be the next error */ }
}

/** Send what is waiting, if somebody is signed in. Stops at the first failure and keeps the rest. */
export async function flushErrorReports(): Promise<void> {
  if (flushing || !client) return
  flushing = true
  try {
    const { data } = await client.auth.getSession()
    if (!data.session) return
    for (;;) {
      const next = readQueue()[0]
      if (!next) return
      const { error } = await client.rpc(REPORT_RPC, { p_report: next })
      // Not sent (no connection, a database without 0159, a sign-in that has
      // lapsed): kept for the next sign-in or the next time the connection
      // returns. Never retried here, so a failure cannot become a loop.
      if (error) return
      const key = JSON.stringify(next)
      writeQueue(readQueue().filter((x) => JSON.stringify(x) !== key))
    }
  } catch {
    /* never report a failure to report */
  } finally {
    flushing = false
  }
}

/**
 * The database answered a request with a fault in code, its own or the app's:
 * a column, table or function that is not there, a statement that is not
 * valid, a request the app built wrong, a timeout, a resource running out.
 *
 * Not a refusal (42501 is a rule doing its job, PGRST3xx a sign-in that has
 * lapsed), not anything a person did (a duplicate, a missing pupil, a sentence
 * raised for them: 23xxx, P0001), and not the database being briefly out of
 * reach (PGRST0xx, which the network watch and the offline copies deal with).
 * PGRST103 (a page past the end) and PGRST116 (no row where one was asked for)
 * are answers screens expect.
 */
export function isServerFault(code: string): boolean {
  if (!code || code === '42501') return false
  // Postgres: syntax and missing objects (42), a subquery with more rows than
  // one (21), unsupported (0A), internal (XX), resources (53), limits (54),
  // a function with no RETURN (2F), a write in a read-only call (25006),
  // missing schema (3F), and plpgsql's own STRICT and ASSERT failures.
  if (/^(42|21|0A|XX|53|54|2F|3F)/.test(code)) return true
  if (['22012', '25006', '57014', '40P01', 'P0002', 'P0003', 'P0004'].includes(code)) return true
  // PostgREST: a request it could not read (1xx) or that names what the
  // database does not have (2xx), and its own internal fault.
  if (/^PGRST[12]\d\d$/.test(code)) return code !== 'PGRST103' && code !== 'PGRST116'
  return code.startsWith('PGRSTX')
}

function requestName(url: string): string {
  const m = url.match(/\/rest\/v1\/(?:rpc\/)?([A-Za-z0-9_]+)/)
  return m ? m[1] : 'request'
}

/**
 * Wrap the fetch the Supabase client uses, so a database fault on any screen is
 * reported, whatever that screen does with the error. Only failed answers are
 * read, from a copy, and the screen receives the answer untouched.
 */
export function watchServerErrors(base: typeof fetch): typeof fetch {
  return async (input, init) => {
    const res = await base(input, init)
    // Not only 4xx and 5xx: PostgREST answers 300 for a call that matches two
    // functions (PGRST203), and that is a fault too.
    if (!res.ok) {
      const url = typeof input === 'string' ? input : input instanceof URL ? input.href : (input as Request).url
      if (url.includes('/rest/v1/') && !url.includes(`/rpc/${REPORT_RPC}`)) {
        void res.clone().json().then((body: { code?: unknown; message?: unknown } | null) => {
          const code = typeof body?.code === 'string' ? body.code : ''
          if (isServerFault(code)) {
            reportError('error', new Error(`${requestName(url)}: ${String(body?.message ?? code)} (${code})`))
          }
        }, () => undefined)
      }
    }
    return res
  }
}

let installed = false

/**
 * Listen for errors nothing caught, and send what is waiting whenever somebody
 * signs in or the connection returns. Called once, from main.tsx.
 */
export function installErrorReporting(sb: SupabaseClient | null, win: Window = window): void {
  if (installed) return
  installed = true
  client = sb
  win.addEventListener('error', (ev: ErrorEvent) => {
    // A runtime error. A file that failed to load fires on its element and
    // does not reach a listener on window, which is what is wanted here.
    reportError('error', ev.error ?? ev.message)
  })
  win.addEventListener('unhandledrejection', (ev: PromiseRejectionEvent) => {
    reportError('rejection', ev.reason)
  })
  win.addEventListener('online', () => { void flushErrorReports() })
  sb?.auth.onAuthStateChange((event) => {
    if (event === 'SIGNED_IN' || event === 'INITIAL_SESSION') {
      // After the screen has had its turn at the network.
      setTimeout(() => { void flushErrorReports() }, 5_000)
    }
  })
}

/** For tests: forget what this page has seen and which client to use. */
export function resetErrorReportingForTests(sb: SupabaseClient | null = null): void {
  seen.clear()
  sentThisPage = 0
  flushing = false
  client = sb
}
