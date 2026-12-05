// The app's half of "do this app and this database fit?" (migration 0158).
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { config } from './config'
import { BUNDLES, REQUIRED_SCHEMA } from './schemaBundles'
import {
  bundlesToPaste, fetchServerInfo, isMissingFunctionAnswer, judge, migrationLabel, type ServerInfo,
} from './serverInfo'

const OK: ServerInfo = { schema: REQUIRED_SCHEMA, min_app_version: '1.0.0' }

describe('judging what the database said', () => {
  it('fits when the database has what this build needs and accepts this version', () => {
    expect(judge(OK, '1.0.0')).toEqual({ kind: 'ok', info: OK })
    expect(judge({ ...OK, schema: REQUIRED_SCHEMA + 3 }, '1.0.0').kind).toBe('ok')
  })

  it('says nothing when the database could not be asked', () => {
    expect(judge(null)).toEqual({ kind: 'unknown' })
  })

  it('calls a database without fn_server_info behind, with no number to give', () => {
    expect(judge('missing')).toEqual({ kind: 'database_behind', have: null, need: REQUIRED_SCHEMA })
  })

  it('calls a database with an older migration behind', () => {
    expect(judge({ ...OK, schema: REQUIRED_SCHEMA - 2 }, '1.0.0'))
      .toEqual({ kind: 'database_behind', have: REQUIRED_SCHEMA - 2, need: REQUIRED_SCHEMA })
  })

  it('puts an app the database no longer accepts first, compared part by part', () => {
    expect(judge({ ...OK, min_app_version: '1.10.0' }, '1.9.3'))
      .toEqual({ kind: 'app_too_old', have: '1.9.3', need: '1.10.0' })
    expect(judge({ schema: 1, min_app_version: '2.0.0' }, '1.0.0').kind).toBe('app_too_old')
    expect(judge({ ...OK, min_app_version: '1.0.0' }, '1.0.0').kind).toBe('ok')
  })
})

describe('which bundles a database still needs', () => {
  it('is generated to end exactly at the migration this build needs, in unbroken runs', () => {
    expect(BUNDLES[BUNDLES.length - 1][2]).toBe(REQUIRED_SCHEMA)
    BUNDLES.forEach(([, first, last], i) => {
      expect(first).toBe(i === 0 ? 1 : BUNDLES[i - 1][2] + 1)
      expect(last).toBeGreaterThanOrEqual(first)
    })
  })

  it('names every bundle that ends after what the database has, oldest first', () => {
    const [lastFile, lastFirst] = BUNDLES[BUNDLES.length - 1]
    expect(bundlesToPaste(REQUIRED_SCHEMA)).toEqual([])
    expect(bundlesToPaste(lastFirst - 1)).toEqual([lastFile])
    // Part-way through a bundle: that bundle again (each migration can be re-run).
    const [prevFile, , prevLast] = BUNDLES[BUNDLES.length - 2]
    expect(bundlesToPaste(prevLast - 1 >= 1 ? prevLast - 1 : 0)[0]).toBe(prevFile)
    expect(bundlesToPaste(0)).toHaveLength(BUNDLES.length)
  })

  it('writes migration numbers as the file names do', () => {
    expect(migrationLabel(157)).toBe('0157')
    expect(migrationLabel(1)).toBe('0001')
  })
})

describe('asking the database', () => {
  const saved = { url: config.supabaseUrl, key: config.supabaseAnonKey }
  beforeEach(() => {
    config.supabaseUrl = 'https://example.supabase.co/'
    config.supabaseAnonKey = 'public-anon-key'
  })
  afterEach(() => {
    config.supabaseUrl = saved.url
    config.supabaseAnonKey = saved.key
  })

  const answer = (status: number, body: unknown) =>
    vi.fn(async () => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } }))

  it('asks fn_server_info directly, with the public key, past any saved copy', async () => {
    const f = answer(200, OK)
    expect(await fetchServerInfo(f as unknown as typeof fetch)).toEqual(OK)
    const [url, init] = f.mock.calls[0] as unknown as [string, RequestInit]
    expect(url).toBe('https://example.supabase.co/rest/v1/rpc/fn_server_info')
    expect(init.method).toBe('POST')
    expect((init.headers as Record<string, string>).apikey).toBe('public-anon-key')
    expect((init.headers as Record<string, string>).Authorization).toBe('Bearer public-anon-key')
    expect(init.cache).toBe('no-store')
  })

  it('reads PostgREST\'s "no such function" as a database older than 0158', async () => {
    const f = answer(404, { code: 'PGRST202', message: 'Could not find the function public.fn_server_info without parameters in the schema cache' })
    expect(await fetchServerInfo(f as unknown as typeof fetch)).toBe('missing')
  })

  it('reads anything else that is not an answer as "could not ask"', async () => {
    expect(await fetchServerInfo(answer(404, { error: 'not found' }) as unknown as typeof fetch)).toBeNull()
    expect(await fetchServerInfo(answer(503, { message: 'down' }) as unknown as typeof fetch)).toBeNull()
    expect(await fetchServerInfo(answer(200, { schema: 'x' }) as unknown as typeof fetch)).toBeNull()
    const offline = vi.fn(async () => { throw new TypeError('Failed to fetch') })
    expect(await fetchServerInfo(offline as unknown as typeof fetch)).toBeNull()
  })

  it('gives up on a server that does not answer in time', async () => {
    const hangs = vi.fn((_u: string, init: RequestInit) => new Promise<Response>((_, reject) => {
      init.signal?.addEventListener('abort', () => reject(new DOMException('aborted', 'AbortError')))
    }))
    expect(await fetchServerInfo(hangs as unknown as typeof fetch, 20)).toBeNull()
  })

  it('does not ask at all when the app has no database configured', async () => {
    config.supabaseUrl = undefined
    const f = answer(200, OK)
    expect(await fetchServerInfo(f as unknown as typeof fetch)).toBeNull()
    expect(f).not.toHaveBeenCalled()
  })

  it('tells "no such function" from any other 404', () => {
    expect(isMissingFunctionAnswer(404, { code: 'PGRST202' })).toBe(true)
    expect(isMissingFunctionAnswer(404, { code: 'PGRST125' })).toBe(false)
    expect(isMissingFunctionAnswer(400, { code: 'PGRST202' })).toBe(false)
    expect(isMissingFunctionAnswer(404, null)).toBe(false)
  })
})
