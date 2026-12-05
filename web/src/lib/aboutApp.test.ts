import { describe, expect, it } from 'vitest'
import { aboutThisApp } from './aboutApp'

const base = { version: '1.4.0', build: 'abc123', platform: 'android' as const }

describe('aboutThisApp', () => {
  it('names the version, the app, the build and the database', () => {
    expect(aboutThisApp({ ...base, compat: { kind: 'ok', info: { schema: 158 } as never } }))
      .toBe('Version 1.4.0 · Android app · build abc123 · database 158')
  })

  it('says which of the three apps it is', () => {
    expect(aboutThisApp({ ...base, platform: 'web', compat: { kind: 'unknown' } })).toContain('website')
    expect(aboutThisApp({ ...base, platform: 'windows', compat: { kind: 'unknown' } })).toContain('Windows program')
  })

  it('leaves the database out until it has answered, and says when they do not fit', () => {
    expect(aboutThisApp({ ...base, compat: { kind: 'unknown' } })).toBe('Version 1.4.0 · Android app · build abc123')
    expect(aboutThisApp({ ...base, compat: { kind: 'database_behind', have: 150, need: 158 } }))
      .toContain('database update unfinished')
    expect(aboutThisApp({ ...base, compat: { kind: 'app_too_old', have: '1.4.0', need: '1.5.0' } }))
      .toContain('out of date')
  })
})
