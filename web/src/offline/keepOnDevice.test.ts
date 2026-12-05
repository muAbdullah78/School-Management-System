// Asking the browser to keep unsent work (offline/keepOnDevice.ts).
import { afterEach, describe, expect, it, vi } from 'vitest'
import { forgetKeepWorkOnDevice, keepWorkOnDevice } from './keepOnDevice'

afterEach(() => forgetKeepWorkOnDevice())

const flush = () => new Promise((r) => setTimeout(r, 0))

function storage(o: { persisted?: boolean; persistThrows?: boolean } = {}) {
  const persist = vi.fn(async () => {
    if (o.persistThrows) throw new Error('NotAllowedError')
    return true
  })
  const persisted = vi.fn(async () => o.persisted ?? false)
  return { nav: { storage: { persist, persisted } as unknown as StorageManager }, persist, persisted }
}

describe('keepWorkOnDevice', () => {
  it('asks once, the first time work is saved', async () => {
    const s = storage()
    keepWorkOnDevice(s.nav, () => false)
    keepWorkOnDevice(s.nav, () => false)
    await flush()
    expect(s.persist).toHaveBeenCalledTimes(1)
  })

  it('does not ask again when the browser already keeps it', async () => {
    const s = storage({ persisted: true })
    keepWorkOnDevice(s.nav, () => false)
    await flush()
    expect(s.persisted).toHaveBeenCalledTimes(1)
    expect(s.persist).not.toHaveBeenCalled()
  })

  it('does not ask inside the Android app', async () => {
    const s = storage()
    keepWorkOnDevice(s.nav, () => true)
    await flush()
    expect(s.persist).not.toHaveBeenCalled()
  })

  it('is quiet in a browser that cannot be asked, or says no', async () => {
    expect(() => keepWorkOnDevice({ storage: undefined as unknown as StorageManager }, () => false)).not.toThrow()
    forgetKeepWorkOnDevice()
    const s = storage({ persistThrows: true })
    keepWorkOnDevice(s.nav, () => false)
    await flush()
    expect(s.persist).toHaveBeenCalledTimes(1)
  })
})
