// Every file of the build is written into the service worker
// (scripts/worker-assets.mjs, called by vite.config.ts), so the offline copy
// of the app is the whole app and not just the screens somebody has opened.
import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import {
  MARKER,
  fillWorkerAssets,
  readWorkerAssets,
  workerAssets,
} from '../../scripts/worker-assets.mjs'

const SW = readFileSync(new URL('../../public/sw.js', import.meta.url), 'utf8')

describe('workerAssets', () => {
  it('keeps every file under assets/, as a browser asks for it, sorted', () => {
    expect(workerAssets([
      'index.html',
      'assets/index-b2.js',
      'assets/FeesPage-a1.js',
      'assets/index-c3.css',
      'assets/index-b2.js.map',
      'sw.js',
    ])).toEqual(['/assets/FeesPage-a1.js', '/assets/index-b2.js', '/assets/index-c3.css'])
  })
})

describe('fillWorkerAssets', () => {
  const files = ['/assets/a-1.js', '/assets/b-2.css']

  it('writes the list into the real public/sw.js', () => {
    const out = fillWorkerAssets(SW, files)
    expect(readWorkerAssets(out)).toEqual(files)
    expect(out).not.toMatch(/^const ASSETS = \[\]$/m)
    // Everything else is the file as written.
    expect(out.replace(/^const ASSETS = .*$/m, MARKER)).toBe(SW)
  })

  it('refuses a worker without the line, so the build cannot ship a partial offline copy', () => {
    expect(() => fillWorkerAssets(SW.replace(/^const ASSETS = \[\]$/m, 'const ASSETS = [ ]'), files))
      .toThrow(/exactly once \(found 0\)/)
  })

  it('refuses a worker with the line twice', () => {
    expect(() => fillWorkerAssets(`${SW}\n${MARKER}\n`, files)).toThrow(/exactly once \(found 2\)/)
  })

  it('refuses an empty list', () => {
    expect(() => fillWorkerAssets(SW, [])).toThrow(/no files under assets/)
  })

  it('writes a name with a $ in it as it is', () => {
    expect(readWorkerAssets(fillWorkerAssets(SW, ["/assets/x-$&$'.js"]))).toEqual(["/assets/x-$&$'.js"])
  })
})

describe('readWorkerAssets', () => {
  it('reads an empty list in the worker as it sits in public/, before a build', () => {
    expect(readWorkerAssets(SW)).toEqual([])
  })

  it('has nothing to read in a line that is not a list of names', () => {
    expect(readWorkerAssets('const ASSETS = [1, 2]')).toBeNull()
    expect(readWorkerAssets('const ASSETS = [nope]')).toBeNull()
  })
})
