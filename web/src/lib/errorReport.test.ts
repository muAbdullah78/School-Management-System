// @vitest-environment jsdom
// The app's half of "when the app breaks, we hear of it" (migration 0159):
// what a report holds, what is never sent, and how sending behaves when it
// cannot.
import { readFileSync } from 'node:fs'
import { URL as NodeURL } from 'node:url'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { SupabaseClient } from '@supabase/supabase-js'
import {
  buildReport, flushErrorReports, isNoise, isServerFault, reportError,
  resetErrorReportingForTests, scrub, watchServerErrors, type ErrorReport,
} from './errorReport'
import { APP_BUILD, APP_VERSION } from '@/offline/device'

const QUEUE = 'sm.error_reports'
const queued = (): ErrorReport[] => JSON.parse(localStorage.getItem(QUEUE) ?? '[]') as ErrorReport[]

/** A Supabase client with just what the reporter uses. */
function fakeClient(opts: { session?: boolean; fail?: () => unknown } = {}) {
  const sent: unknown[] = []
  const client = {
    auth: {
      getSession: async () => ({ data: { session: opts.session === false ? null : { user: { id: 'u' } } } }),
    },
    rpc: vi.fn(async (name: string, args: { p_report: unknown }) => {
      if (name !== 'fn_report_app_error') throw new Error(`unexpected ${name}`)
      const error = opts.fail?.() ?? null
      if (!error) sent.push(args.p_report)
      return { data: null, error }
    }),
  }
  return { client: client as unknown as SupabaseClient, sent, rpc: client.rpc }
}

beforeEach(() => {
  localStorage.clear()
  resetErrorReportingForTests(null)
})
afterEach(() => { vi.restoreAllMocks() })

describe('what is taken out of a line of text', () => {
  it('replaces email addresses, login tokens and long numbers, as the server does', () => {
    expect(scrub('no row for ali.khan@gmail.com', 300)).toBe('no row for [email]')
    expect(scrub('bad jwt eyJhbGciOi.eyJzdWIiOi.c2lnbmF0dXJl here', 300)).toBe('bad jwt [token] here')
    expect(scrub('key ' + 'a'.repeat(40), 300)).toBe('key [token]')
    expect(scrub('call 03001234567 or 35202-1234567-1', 300)).toBe('call [number] or 35202-[number]-1')
    expect(scrub('line one\nline two\t!', 300)).toBe('line one line two !')
    expect(scrub('  x'.repeat(200), 10)).toHaveLength(10)
  })

  it('makes the same replacements, in the same order, as fn__scrub_report_text', () => {
    // The server is the one that promises it; this keeps the two the same.
    // (Node's URL: the page's own, under jsdom, is not one readFileSync takes.)
    const sql = readFileSync(new NodeURL('../../../supabase/migrations/0159_when_the_app_breaks_we_hear_of_it.sql', import.meta.url), 'utf8')
    const fn = sql.slice(sql.indexOf('fn__scrub_report_text(p_text text'), sql.indexOf('revoke all on function public.fn__scrub_report_text'))
    const patterns = [...fn.matchAll(/'([^']+)', '\[(\w+)\]', 'g'\)/g)].map((m) => [m[1], m[2]])
    expect(patterns).toEqual([
      ['[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}', 'email'],
      ['eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+', 'token'],
      ['[A-Za-z0-9_-]{40,}', 'token'],
      ['[0-9]{7,}', 'number'],
    ])
    const src = readFileSync(new NodeURL('./errorReport.ts', import.meta.url), 'utf8')
    for (const [pattern, word] of patterns) {
      expect(src).toContain(`.replace(/${pattern}/g, '[${word}]')`)
    }
  })
})

describe('what is worth sending', () => {
  it('drops a lost connection, a cancelled request, extensions and known browser noise', () => {
    for (const m of [
      'TypeError: Failed to fetch', 'NetworkError when attempting to fetch resource.', 'Load failed',
      'AbortError: The operation was aborted.', 'ResizeObserver loop completed with undelivered notifications.',
      'Script error.', 'Failed to fetch dynamically imported module: /assets/Fees-abc.js', '',
    ]) {
      expect(isNoise(m, null), m).toBe(true)
    }
    expect(isNoise('x is undefined', 'at f (chrome-extension://abc/content.js:1:1)')).toBe(true)
  })

  it('keeps a real fault in the app', () => {
    expect(isNoise("Cannot read properties of undefined (reading 'name')", 'at Fees (https://app/x.js:1:2)')).toBe(false)
  })

  it('builds a report from what broke, where, and in what: never more', () => {
    history.replaceState(null, '', '/students/4f3c2b1a-0000-4000-8000-123456789abc?tab=fees')
    const e = new Error('Cannot read properties of undefined')
    e.stack = 'Error: Cannot read properties of undefined\n    at Fees (https://app/assets/index.js:1:2)'
    const r = buildReport('crash', e, '\n    at FeeScreen')!
    expect(r).toMatchObject({
      kind: 'crash', platform: 'web', app_version: APP_VERSION, build: APP_BUILD,
      message: 'Cannot read properties of undefined',
      // The query string is never sent: it can carry what a person searched for.
      route: '/students/4f3c2b1a-0000-4000-8000-123456789abc',
    })
    expect(r.stack).toContain('at Fees')
    expect(r.stack).toContain('at FeeScreen')
    expect(Object.keys(r).sort()).toEqual(
      ['app_version', 'build', 'kind', 'message', 'platform', 'route', 'stack', 'user_agent'])
    expect(buildReport('error', new TypeError('Failed to fetch'))).toBeNull()
  })

  it('reads a message from whatever was thrown', () => {
    expect(buildReport('rejection', 'plain words')!.message).toBe('plain words')
    expect(buildReport('rejection', { message: 'an object' })!.message).toBe('an object')
    expect(buildReport('rejection', { code: 7 })!.message).toBe('{"code":7}')
  })
})

describe('sending', () => {
  it('sends a report once somebody is signed in, and empties the queue', async () => {
    const { client, sent } = fakeClient()
    resetErrorReportingForTests(client)
    reportError('error', new Error('boom'))
    await vi.waitFor(() => expect(sent).toHaveLength(1))
    expect((sent[0] as ErrorReport).message).toBe('boom')
    await vi.waitFor(() => expect(queued()).toEqual([]))
  })

  it('sends the same error once per page load, and at most ten in all', async () => {
    const { client, sent } = fakeClient({ session: false })
    resetErrorReportingForTests(client)
    for (let i = 0; i < 5; i++) reportError('error', new Error('same'))
    for (let i = 0; i < 20; i++) reportError('error', new Error(`different ${i}`))
    expect(queued()).toHaveLength(10)
    expect(sent).toHaveLength(0)
  })

  it('keeps reports while nobody is signed in, and sends them after', async () => {
    const out = fakeClient({ session: false })
    resetErrorReportingForTests(out.client)
    reportError('crash', new Error('before sign-in'))
    await flushErrorReports()
    expect(queued()).toHaveLength(1)
    expect(out.rpc).not.toHaveBeenCalled()

    const back = fakeClient()
    resetErrorReportingForTests(back.client)
    await flushErrorReports()
    expect(back.sent).toHaveLength(1)
    expect(queued()).toEqual([])
  })

  it('keeps what could not be sent, and does not try again in a loop', async () => {
    const { client, rpc } = fakeClient({ fail: () => ({ message: 'Could not find the function', code: 'PGRST202' }) })
    resetErrorReportingForTests(client)
    reportError('error', new Error('one'))
    reportError('error', new Error('two'))
    await vi.waitFor(() => expect(rpc).toHaveBeenCalled())
    await flushErrorReports()
    expect(queued().map((r) => r.message)).toEqual(['one', 'two'])
    // One try per flush, stopping at the first failure.
    expect(rpc.mock.calls.length).toBeLessThanOrEqual(3)
  })

  it('keeps at most twenty waiting, the newest', () => {
    localStorage.setItem(QUEUE, JSON.stringify(Array.from({ length: 20 }, (_, i) => ({ message: `old ${i}` }))))
    reportError('error', new Error('newest'))
    const q = queued()
    expect(q).toHaveLength(20)
    expect(q[19].message).toBe('newest')
    expect(q[0].message).toBe('old 1')
  })

  it('survives storage that is broken or holds nonsense', () => {
    localStorage.setItem(QUEUE, '{not json')
    expect(() => reportError('error', new Error('still fine'))).not.toThrow()
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('QuotaExceededError') })
    expect(() => reportError('error', new Error('storage full'))).not.toThrow()
  })
})

describe('faults in the database\'s answers', () => {
  it('counts a missing column, function or table, a bad request and a timeout as faults', () => {
    for (const c of ['42703', '42883', '42P01', '21000', 'XX000', '57014', '40P01', '25006', 'P0003',
      'PGRST100', 'PGRST200', 'PGRST202', 'PGRST203', 'PGRST204', 'PGRSTX00']) {
      expect(isServerFault(c), c).toBe(true)
    }
  })

  it('does not count a refusal, a person\'s mistake, a lapsed sign-in or an outage', () => {
    for (const c of ['', '42501', '23505', '23503', 'P0001', '22P02', 'PGRST116', 'PGRST103',
      'PGRST301', 'PGRST303', 'PGRST000', 'PGRST002']) {
      expect(isServerFault(c), c).toBe(false)
    }
  })

  it('reports a fault from any request, leaving the answer untouched for the screen', async () => {
    const { client, sent } = fakeClient()
    resetErrorReportingForTests(client)
    const body = { code: '42703', message: 'column students.nickname does not exist' }
    const base = vi.fn(async () => new Response(JSON.stringify(body), { status: 400 }))
    const f = watchServerErrors(base as unknown as typeof fetch)
    const res = await f('https://x.supabase.co/rest/v1/students?select=nickname')
    expect(res.status).toBe(400)
    expect(await res.json()).toEqual(body)
    await vi.waitFor(() => expect(sent).toHaveLength(1))
    expect((sent[0] as ErrorReport).message).toBe('students: column students.nickname does not exist (42703)')
  })

  it('reports a call that matched two functions, which PostgREST answers with 300', async () => {
    const { client, sent } = fakeClient()
    resetErrorReportingForTests(client)
    const base = async () => new Response(JSON.stringify({ code: 'PGRST203', message: 'Could not choose' }), { status: 300 })
    await watchServerErrors(base as unknown as typeof fetch)('https://x.supabase.co/rest/v1/rpc/fn_fees')
    await vi.waitFor(() => expect(sent).toHaveLength(1))
    expect((sent[0] as ErrorReport).message).toMatch(/^fn_fees: Could not choose/)
  })

  it('leaves refusals, sentences and its own reports alone', async () => {
    const { client, sent } = fakeClient()
    resetErrorReportingForTests(client)
    const answer = (code: string) => async () => new Response(JSON.stringify({ code, message: 'no' }), { status: 400 })
    await watchServerErrors(answer('42501') as unknown as typeof fetch)('https://x/rest/v1/fees')
    await watchServerErrors(answer('P0001') as unknown as typeof fetch)('https://x/rest/v1/rpc/fn_pay')
    await watchServerErrors(answer('42883') as unknown as typeof fetch)('https://x/rest/v1/rpc/fn_report_app_error')
    await watchServerErrors(answer('42883') as unknown as typeof fetch)('https://x/auth/v1/token')
    await new Promise((r) => setTimeout(r, 20))
    expect(sent).toHaveLength(0)
  })
})
