// @vitest-environment jsdom
/**
 * The screens that load on first use (screens.ts): what a person sees when a
 * screen's file cannot be fetched, and the background fetch that waits for the
 * service worker so every file it fetches is kept on the device.
 */
import { afterEach, describe, expect, it, vi } from 'vitest'
import { createElement, type ComponentType } from 'react'
import { cleanup, render, screen as view } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'

const reload = vi.hoisted(() => ({ allowed: true, calls: 0 }))
vi.mock('@/lib/chunks', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/lib/chunks')>()),
  reloadForNewVersion: () => { reload.calls++; return reload.allowed },
}))
vi.mock('@/lib/errorReport', () => ({ reportError: vi.fn() }))

import { screen, loadInTurn, prefetchWhenIdle } from '@/screens'
import { RouteBoundary } from '@/components/ErrorBoundary'

afterEach(() => {
  cleanup()
  vi.restoreAllMocks()
  vi.useRealTimers()
  reload.allowed = true
  reload.calls = 0
})

const STALE = 'Failed to fetch dynamically imported module: https://app.example/assets/FeesPage-old.js'

function open(load: () => Promise<{ Page: ComponentType }>) {
  vi.spyOn(console, 'error').mockImplementation(() => {})
  const Lazy = screen(load, (m) => m.Page)
  render(createElement(MemoryRouter, { initialEntries: ['/fees'] },
    createElement(RouteBoundary, null, createElement(Lazy))))
}

describe('a screen whose file cannot be fetched', () => {
  it('opens normally when the file arrives', async () => {
    open(async () => ({ Page: () => createElement('p', null, 'Fees') }))
    expect(await view.findByText('Fees')).toBeTruthy()
  })

  it('reloads once to fetch a new version, and keeps showing Loading meanwhile', async () => {
    open(() => Promise.reject(new TypeError(STALE)))
    await new Promise((r) => setTimeout(r, 20))
    expect(reload.calls).toBe(1)
    expect(view.getByText('Loading…')).toBeTruthy()
    expect(view.queryByText(/did not finish downloading|not on this device/)).toBeNull()
  })

  it('says so, with a Reload button, when the reload was already tried', async () => {
    reload.allowed = false
    open(() => Promise.reject(new TypeError(STALE)))
    expect(await view.findByText('This screen did not finish downloading')).toBeTruthy()
    expect(view.getByRole('button', { name: 'Reload' })).toBeTruthy()
    // Not the crash screen, which asks the school to send us an error.
    expect(view.queryByText('This screen could not open')).toBeNull()
  })

  it('offline, says the screen is not on this device and does not reload', async () => {
    vi.spyOn(navigator, 'onLine', 'get').mockReturnValue(false)
    open(() => Promise.reject(new TypeError(STALE)))
    expect(await view.findByText('This screen is not on this device yet')).toBeTruthy()
    expect(view.getByText(/Connect to the internet, then press Reload/)).toBeTruthy()
    expect(reload.calls).toBe(0)
  })

  it('treats any other failure as the screen being broken', async () => {
    open(() => Promise.reject(new Error('boom')))
    expect(await view.findByText('This screen could not open')).toBeTruthy()
    expect(view.getByText(/use the menu on the left/)).toBeTruthy()
    expect(reload.calls).toBe(0)
  })

  it('outside the staff shell, does not point at a menu that is not there', async () => {
    vi.spyOn(console, 'error').mockImplementation(() => {})
    const Lazy = screen(() => Promise.reject(new Error('boom')), (m: { Page: ComponentType }) => m.Page)
    render(createElement(MemoryRouter, { initialEntries: ['/portal'] },
      createElement(RouteBoundary, { outsideShell: true, children: createElement(Lazy) })))
    expect(await view.findByText('This screen could not open')).toBeTruthy()
    expect(view.queryByText(/menu on the left/)).toBeNull()
    expect(view.getByText(/Nothing has been lost and nothing has been changed/)).toBeTruthy()
  })
})

/** Just enough of a window for prefetchWhenIdle. */
function fakeWindow(o: { complete?: boolean; idle?: boolean } = {}) {
  const winListeners = new Set<() => void>()
  const win = {
    document: { readyState: o.complete === false ? 'loading' : 'complete' },
    addEventListener: (_t: string, f: () => void) => { winListeners.add(f) },
    setTimeout: (f: () => void, ms: number) => setTimeout(f, ms),
    requestIdleCallback: o.idle === false ? undefined : (f: () => void) => setTimeout(f, 1),
  }
  return {
    win: win as unknown as Window,
    load: () => { for (const f of [...winListeners]) f() },
  }
}

/** A promise the test settles by hand. */
function later<T>() {
  let resolve!: (v: T) => void
  let reject!: (e: unknown) => void
  const promise = new Promise<T>((res, rej) => { resolve = res; reject = rej })
  return { promise, resolve, reject }
}

describe('prefetchWhenIdle', () => {
  it('waits for the page to load, then for ready(), then for a quiet moment', async () => {
    vi.useFakeTimers()
    const w = fakeWindow({ complete: false })
    const ready = later<boolean>()
    const run = vi.fn()
    prefetchWhenIdle(w.win, { ready: () => ready.promise, run })
    await vi.advanceTimersByTimeAsync(5_000)
    expect(run).not.toHaveBeenCalled()
    w.load()
    await vi.advanceTimersByTimeAsync(2_000)
    expect(run).not.toHaveBeenCalled()
    ready.resolve(true)
    await vi.advanceTimersByTimeAsync(5)
    expect(run).toHaveBeenCalledTimes(1)
  })

  it('hands run() the stop question it was given', async () => {
    vi.useFakeTimers()
    const stop = () => true
    const run = vi.fn()
    prefetchWhenIdle(fakeWindow().win, { ready: async () => true, stop, run })
    await vi.advanceTimersByTimeAsync(5)
    expect(run).toHaveBeenCalledWith(stop)
  })

  it('does not fetch in the background when ready() says no, or fails', async () => {
    vi.useFakeTimers()
    const run = vi.fn()
    prefetchWhenIdle(fakeWindow().win, { ready: async () => false, run })
    prefetchWhenIdle(fakeWindow().win, { ready: async () => { throw new Error('no') }, run })
    await vi.advanceTimersByTimeAsync(10_000)
    expect(run).not.toHaveBeenCalled()
  })

  it('without ready() (the Android app), starts at the first quiet moment', async () => {
    vi.useFakeTimers()
    const run = vi.fn()
    prefetchWhenIdle(fakeWindow().win, { run })
    await vi.advanceTimersByTimeAsync(5)
    expect(run).toHaveBeenCalledTimes(1)
  })

  it('without requestIdleCallback (Safari), starts after a short delay', async () => {
    vi.useFakeTimers()
    const w = fakeWindow({ idle: false })
    const run = vi.fn()
    prefetchWhenIdle(w.win, { run })
    await vi.advanceTimersByTimeAsync(1_999)
    expect(run).not.toHaveBeenCalled()
    await vi.advanceTimersByTimeAsync(1)
    expect(run).toHaveBeenCalledTimes(1)
  })
})

describe('loadInTurn (the background fetch of every screen)', () => {
  it('loads one at a time, each after the one before has settled', async () => {
    const first = later<unknown>()
    const loads = [vi.fn(() => first.promise), vi.fn(async () => 'b')]
    const done = loadInTurn(loads, () => false)
    await Promise.resolve()
    expect(loads[0]).toHaveBeenCalledTimes(1)
    expect(loads[1]).not.toHaveBeenCalled()
    first.resolve('a')
    await done
    expect(loads[1]).toHaveBeenCalledTimes(1)
  })

  it('carries on past a file that fails', async () => {
    const loads = [vi.fn(async () => { throw new Error('offline') }), vi.fn(async () => 'b')]
    await loadInTurn(loads, () => false)
    expect(loads[1]).toHaveBeenCalledTimes(1)
  })

  it('stops, before the next file, as soon as stop() says so (a new worker is arriving)', async () => {
    let arriving = false
    const loads = [
      vi.fn(async () => { arriving = true }),
      vi.fn(async () => 'never'),
      vi.fn(async () => 'never'),
    ]
    await loadInTurn(loads, () => arriving)
    expect(loads[0]).toHaveBeenCalledTimes(1)
    expect(loads[1]).not.toHaveBeenCalled()
    expect(loads[2]).not.toHaveBeenCalled()
  })
})
