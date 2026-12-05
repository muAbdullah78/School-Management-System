// When a part of the app could not be fetched (lib/chunks.ts): which errors
// count, and the reload that may happen at most once a minute.
import { afterEach, describe, expect, it, vi } from 'vitest'
import { CHUNK_ERROR, isChunkLoadError, reloadForNewVersion } from './chunks'

describe('isChunkLoadError', () => {
  it.each([
    // Chrome and Edge, including inside the Android app's WebView
    'Failed to fetch dynamically imported module: https://app.example/assets/FeesPage-abc123.js',
    // Firefox
    'error loading dynamically imported module: https://app.example/assets/FeesPage-abc123.js',
    // Safari
    'Importing a module script failed.',
    // Vite's preload helper, when a screen's stylesheet is the part that failed
    'Unable to preload CSS for /assets/FeesPage-abc123.css',
    // The webpack-era name, which some libraries still throw
    'ChunkLoadError: Loading chunk 42 failed.',
  ])('counts %s', (message) => {
    expect(isChunkLoadError(new TypeError(message))).toBe(true)
  })

  it.each([
    // An ordinary request that failed is the network, not a missing file: the
    // offline engine and the error reporter treat those on their own terms.
    'Failed to fetch',
    'NetworkError when attempting to fetch resource.',
    "Cannot read properties of undefined (reading 'length')",
    '',
  ])('does not count %j', (message) => {
    expect(isChunkLoadError(new Error(message))).toBe(false)
  })

  it('does not count something that is not an error', () => {
    expect(isChunkLoadError(null)).toBe(false)
    expect(isChunkLoadError(undefined)).toBe(false)
    expect(isChunkLoadError('Importing a module script failed.')).toBe(false)
    expect(isChunkLoadError({ message: 42 })).toBe(false)
  })

  it('is one pattern, shared with the error reporter', () => {
    expect(CHUNK_ERROR.flags).toContain('i')
  })
})

describe('reloadForNewVersion', () => {
  afterEach(() => {
    vi.unstubAllGlobals()
  })

  function store(): Storage {
    const m = new Map<string, string>()
    return {
      getItem: (k: string) => m.get(k) ?? null,
      setItem: (k: string, v: string) => { m.set(k, v) },
      removeItem: (k: string) => { m.delete(k) },
      clear: () => m.clear(),
      key: () => null,
      get length() { return m.size },
    } as Storage
  }

  it('reloads once, then not again within the minute, then again after it', () => {
    vi.stubGlobal('sessionStorage', store())
    const reload = vi.fn()
    const t0 = 1_000_000

    expect(reloadForNewVersion(t0, reload)).toBe(true)
    expect(reload).toHaveBeenCalledTimes(1)

    // The same file failing again straight after the reload is not a new
    // version: it is broken, and a second reload would be a loop.
    expect(reloadForNewVersion(t0 + 59_000, reload)).toBe(false)
    expect(reload).toHaveBeenCalledTimes(1)

    expect(reloadForNewVersion(t0 + 61_000, reload)).toBe(true)
    expect(reload).toHaveBeenCalledTimes(2)
  })

  it('never reloads when there is nowhere to remember the last reload', () => {
    vi.stubGlobal('sessionStorage', {
      getItem: () => { throw new Error('SecurityError') },
      setItem: () => { throw new Error('SecurityError') },
    })
    const reload = vi.fn()
    expect(reloadForNewVersion(Date.now(), reload)).toBe(false)
    expect(reload).not.toHaveBeenCalled()
  })
})
