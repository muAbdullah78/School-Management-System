// @vitest-environment jsdom
// What a person sees when this app and the database do not fit, and the
// operator console's line about the database.
import { afterEach, describe, expect, it, vi } from 'vitest'
import { act, cleanup, render, screen } from '@testing-library/react'
import { ServerCompatBanner, ServerCompatContext, ServerCompatProvider, useServerCompat } from './ServerCompat'
import type { Compat, ServerAnswer } from '@/lib/serverInfo'
import { BUNDLES, REQUIRED_SCHEMA } from '@/lib/schemaBundles'
import { SchemaStrip } from '@/pages/platform/PlatformPage'
import type { SchemaState } from '@/lib/platform'

afterEach(() => {
  cleanup()
  delete (window as unknown as { Capacitor?: unknown }).Capacitor
})

function banner(compat: Compat) {
  return render(
    <ServerCompatContext.Provider value={{ compat, recheck: async () => undefined }}>
      <ServerCompatBanner />
    </ServerCompatContext.Provider>,
  )
}

describe('the strip', () => {
  it('says nothing when all is well or the server could not be asked', () => {
    expect(banner({ kind: 'unknown' }).container.textContent).toBe('')
    cleanup()
    expect(banner({ kind: 'ok', info: { schema: REQUIRED_SCHEMA, min_app_version: '1.0.0' } }).container.textContent).toBe('')
  })

  it('sends an out-of-date phone to Google Play, and cannot be hidden', () => {
    ;(window as unknown as { Capacitor: unknown }).Capacitor = { isNativePlatform: () => true }
    banner({ kind: 'app_too_old', have: '1.0.0', need: '1.1.0' })
    expect(screen.getByRole('alert').textContent).toMatch(/out of date/)
    const link = screen.getByRole('link', { name: 'Open Google Play' })
    expect(link.getAttribute('href')).toBe('https://play.google.com/store/apps/details?id=site.theschoolmanager.app')
    expect(screen.queryByRole('button')).toBeNull()
  })

  it('tells a browser or the Windows program to reload', () => {
    banner({ kind: 'app_too_old', have: '1.0.0', need: '1.1.0' })
    expect(screen.getByRole('button', { name: 'Reload now' })).toBeTruthy()
    expect(screen.queryByRole('link')).toBeNull()
  })

  it('tells school staff an update is unfinished and their records are safe, without the plumbing', () => {
    banner({ kind: 'database_behind', have: 157, need: REQUIRED_SCHEMA })
    const text = screen.getByRole('status').textContent ?? ''
    expect(text).toMatch(/not finished/)
    expect(text).toMatch(/records are safe/)
    expect(text).not.toMatch(/migration|bundle|schema/i)
  })
})

describe('keeping the answer fresh', () => {
  function Show() {
    const { compat } = useServerCompat()
    return <span data-testid="kind">{compat.kind}</span>
  }

  it('asks once on start, and keeps what it knew when a later question goes unanswered', async () => {
    const answers: ServerAnswer[] = [{ schema: REQUIRED_SCHEMA - 1, min_app_version: '1.0.0' }, null]
    const ask = vi.fn(async () => answers.shift() ?? null)
    await act(async () => { render(<ServerCompatProvider ask={ask}><Show /></ServerCompatProvider>) })
    expect(screen.getByTestId('kind').textContent).toBe('database_behind')
    expect(ask).toHaveBeenCalledTimes(1)
    // The connection drops and comes back: asked again, no answer, verdict kept.
    await act(async () => { window.dispatchEvent(new Event('online')) })
    expect(ask).toHaveBeenCalledTimes(2)
    expect(screen.getByTestId('kind').textContent).toBe('database_behind')
  })

  it('clears the strip once the database has caught up', async () => {
    const answers: ServerAnswer[] = ['missing', { schema: REQUIRED_SCHEMA, min_app_version: '1.0.0' }]
    const ask = vi.fn(async () => answers.shift() ?? null)
    await act(async () => { render(<ServerCompatProvider ask={ask}><ServerCompatBanner /></ServerCompatProvider>) })
    expect(screen.getByRole('status')).toBeTruthy()
    await act(async () => { window.dispatchEvent(new Event('online')) })
    expect(screen.queryByRole('status')).toBeNull()
  })
})

describe('the operator console\'s line about the database', () => {
  const state = (latest: string, over: Partial<SchemaState> = {}): SchemaState => ({
    applied_count: 150, latest, latest_at: '2026-12-01T00:00:00Z', gaps: [], gaps_total: 0, bundles: [], ...over,
  })
  const [lastFile, lastFirst] = BUNDLES[BUNDLES.length - 1]
  const n = (x: number) => String(x).padStart(4, '0')

  it('calls a database with no gap but without the newest bundles behind, and names what to paste', () => {
    render(<SchemaStrip state={state(`${n(lastFirst - 1)}_something.sql`)} error={null} />)
    expect(document.body.textContent).toMatch(/behind this version of the app/)
    expect(document.body.textContent).not.toMatch(/up to date/)
    expect(screen.getByText(`supabase/bundles/${lastFile}`)).toBeTruthy()
    expect(document.body.textContent).toMatch(/verify\.sql/)
  })

  it('stays quiet when the database has what this page needs', () => {
    render(<SchemaStrip state={state(`${n(REQUIRED_SCHEMA)}_x.sql`)} error={null} />)
    expect(document.body.textContent).toMatch(/Database up to date/)
  })

  it('says when the database is newer than this page: the website has not deployed yet', () => {
    render(<SchemaStrip state={state(`${n(REQUIRED_SCHEMA + 1)}_x.sql`)} error={null} />)
    expect(document.body.textContent).toMatch(/newer than this page/)
    expect(document.body.textContent).toMatch(/Cloudflare build/)
  })

  it('still goes loud for a gap in the middle', () => {
    render(<SchemaStrip state={state(`${n(REQUIRED_SCHEMA)}_x.sql`, { gaps: ['0070_a.sql'], gaps_total: 1 })} error={null} />)
    expect(document.body.textContent).toMatch(/missing in the middle: 0070_a\.sql/)
  })
})
