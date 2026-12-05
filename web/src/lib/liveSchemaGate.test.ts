// The check before a production build (web/scripts/check-live-schema.mjs):
// when it runs, what it reads, and what it says to each answer.
import { readFileSync } from 'node:fs'
import { describe, expect, it, vi } from 'vitest'
import {
  askDatabase, compareVersions, decide, gateMode, readAppVersion, readSchemaBundles,
} from '../../scripts/check-live-schema.mjs'
import { BUNDLES, REQUIRED_SCHEMA } from './schemaBundles'
import { APP_VERSION, compareVersions as appCompare } from '@/offline/device'

const files = {
  bundles: readFileSync(new URL('./schemaBundles.ts', import.meta.url), 'utf8'),
  pkg: readFileSync(new URL('../../package.json', import.meta.url), 'utf8'),
}
const opts = { required: REQUIRED_SCHEMA, bundles: BUNDLES, appVersion: '1.0.0' }

describe('when it runs', () => {
  it('checks Cloudflare\'s production build and the Android release, and nothing else', () => {
    expect(gateMode({ WORKERS_CI: '1', WORKERS_CI_BRANCH: 'main' })).toBe('check')
    expect(gateMode({ WORKERS_CI: '1', WORKERS_CI_BRANCH: 'claude/some-branch' })).toBe('skip')
    expect(gateMode({ WORKERS_CI: '1', WORKERS_CI_BRANCH: 'production', SCHEMA_GATE_BRANCH: 'production' })).toBe('check')
    expect(gateMode({ CF_PAGES: '1', CF_PAGES_BRANCH: 'main' })).toBe('check')
    expect(gateMode({ CF_PAGES: '1', CF_PAGES_BRANCH: 'preview' })).toBe('skip')
    expect(gateMode({ SCHEMA_GATE: 'required' })).toBe('check')
    expect(gateMode({})).toBe('skip')
    expect(gateMode({ CI: 'true' })).toBe('skip')
  })

  it('can be switched off, which wins even on the production branch', () => {
    expect(gateMode({ WORKERS_CI: '1', WORKERS_CI_BRANCH: 'main', SCHEMA_GATE: 'off' })).toBe('off')
    expect(gateMode({ SCHEMA_GATE: ' OFF ' })).toBe('off')
  })
})

describe('what it reads', () => {
  it('reads the same migration and bundles the app was built with', () => {
    const got = readSchemaBundles(files.bundles)
    expect(got.required).toBe(REQUIRED_SCHEMA)
    expect(got.bundles).toEqual(BUNDLES.map((b) => [...b]))
  })

  it('reads the same app version the app sends', () => {
    expect(readAppVersion(files.pkg)).toBe(APP_VERSION)
    expect(APP_VERSION).toMatch(/^\d+\.\d+\.\d+$/)
  })

  it('compares versions exactly as the app does', () => {
    for (const [a, b] of [['1.0.0', '1.0.0'], ['1.9.3', '1.10.0'], ['2.0', '1.99.99'], ['1.0.0', '1.0.0.1']]) {
      expect(compareVersions(a, b)).toBe(appCompare(a, b))
    }
  })

  it('refuses to guess when the generated file is not what it expects', () => {
    expect(() => readSchemaBundles('export const NOTHING = 1')).toThrow(/build-bundles/)
    expect(() => readAppVersion('{"name": "x"}')).toThrow(/version/)
    expect(() => readAppVersion('not json')).toThrow(/version/)
  })
})

describe('what it says', () => {
  it('lets a build through when the database is ready', () => {
    const v = decide({ status: 200, body: { schema: REQUIRED_SCHEMA, min_app_version: '1.0.0' } }, opts)
    expect(v.ok).toBe(true)
    expect(v.message).toMatch(/ready/)
  })

  it('stops a build the database is behind, and names the bundles to paste in order', () => {
    const [lastFile, lastFirst] = BUNDLES[BUNDLES.length - 1]
    const v = decide({ status: 200, body: { schema: lastFirst - 1, min_app_version: '1.0.0' } }, opts)
    expect(v.ok).toBe(false)
    expect(v.message).toContain(`supabase/bundles/${lastFile}`)
    expect(v.message).toMatch(/already live stays live/)
    expect(v.message).toMatch(/verify\.sql/)
  })

  it('stops a build for a database older than 0158, pointing at detect.sql', () => {
    const v = decide({ status: 404, body: { code: 'PGRST202', message: 'Could not find the function' } }, opts)
    expect(v.ok).toBe(false)
    expect(v.message).toMatch(/older than migration 0158/)
    expect(v.message).toMatch(/detect\.sql/)
  })

  it('stops a build whose app version the database no longer accepts', () => {
    const v = decide({ status: 200, body: { schema: REQUIRED_SCHEMA, min_app_version: '1.1.0' } }, opts)
    expect(v.ok).toBe(false)
    expect(v.message).toMatch(/no longer accepts app version 1\.0\.0/)
  })

  it('fails closed when the database cannot be reached or answers nonsense, and says how to get past it', () => {
    const down = decide({ error: 'fetch failed' }, opts)
    expect(down.ok).toBe(false)
    expect(down.message).toMatch(/SCHEMA_GATE=off/)
    expect(decide({ status: 200, body: { hello: 1 } }, opts).ok).toBe(false)
    expect(decide({ status: 401, body: { message: 'Invalid API key' } }, opts).message).toMatch(/VITE_SUPABASE_ANON_KEY/)
  })
})

describe('asking', () => {
  const res = (status: number, body: unknown) => new Response(JSON.stringify(body), { status })

  it('asks fn_server_info with the public key', async () => {
    const f = vi.fn(async () => res(200, { schema: 1, min_app_version: '1.0.0' }))
    const got = await askDatabase('https://x.supabase.co/', 'k', f as unknown as typeof fetch, 3, 0)
    expect(got).toEqual({ status: 200, body: { schema: 1, min_app_version: '1.0.0' } })
    const [url, init] = f.mock.calls[0] as unknown as [string, RequestInit]
    expect(url).toBe('https://x.supabase.co/rest/v1/rpc/fn_server_info')
    expect((init.headers as Record<string, string>).apikey).toBe('k')
  })

  it('tries again after a server error or a lost connection, then gives up with the reason', async () => {
    const answers = [() => res(503, {}), () => { throw new TypeError('fetch failed') }, () => res(200, { schema: 2, min_app_version: '1.0.0' })]
    const f = vi.fn(async () => answers.shift()!())
    expect(await askDatabase('https://x', 'k', f as unknown as typeof fetch, 3, 0)).toEqual({ status: 200, body: { schema: 2, min_app_version: '1.0.0' } })
    const never = vi.fn(async () => { throw new TypeError('fetch failed') })
    expect(await askDatabase('https://x', 'k', never as unknown as typeof fetch, 2, 0)).toEqual({ error: 'fetch failed' })
    expect(never).toHaveBeenCalledTimes(2)
  })

  it('takes a 404 as the answer, without trying again', async () => {
    const f = vi.fn(async () => res(404, { code: 'PGRST202' }))
    expect(await askDatabase('https://x', 'k', f as unknown as typeof fetch, 3, 0)).toEqual({ status: 404, body: { code: 'PGRST202' } })
    expect(f).toHaveBeenCalledTimes(1)
  })
})
