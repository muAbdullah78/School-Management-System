// Starting the service worker (lib/serviceWorker.ts): a new worker is asked to
// take over once it has installed, the app asks for new versions, and the
// background fetch of screens is told when the worker has settled.
import { afterEach, describe, expect, it, vi } from 'vitest'
import { CHECK_EVERY_MS, SETTLE_GIVE_UP_MS, SETTLE_LOOK_MS, startServiceWorker } from './serviceWorker'

afterEach(() => { vi.useRealTimers() })

/** A worker whose state the test moves along. */
function worker(state: ServiceWorkerState) {
  const listeners = new Set<() => void>()
  const w = {
    state,
    postMessage: vi.fn(),
    addEventListener: (_t: string, f: () => void) => { listeners.add(f) },
    become(s: ServiceWorkerState) { w.state = s; for (const f of listeners) f() },
  }
  return w
}
type FakeWorker = ReturnType<typeof worker>

function registration(o: { waiting?: FakeWorker; installing?: FakeWorker; active?: FakeWorker | null } = {}) {
  const found = new Set<() => void>()
  const reg = {
    waiting: o.waiting ?? null as FakeWorker | null,
    installing: o.installing ?? null as FakeWorker | null,
    active: o.active === undefined ? worker('activated') : o.active,
    update: vi.fn(async () => undefined),
    addEventListener: (_t: string, f: () => void) => { found.add(f) },
    find(w: FakeWorker) { reg.installing = w; for (const f of found) f() },
  }
  return reg
}

function windowFake() {
  const online = new Set<() => void>()
  return {
    addEventListener: (_t: string, f: () => void) => { online.add(f) },
    setInterval: (f: () => void, ms: number) => setInterval(f, ms),
    setTimeout: (f: () => void, ms: number) => setTimeout(f, ms),
    goOnline: () => { for (const f of online) f() },
  }
}

/** navigator.serviceWorker, as much of it as the code reads. */
function container(reg: ReturnType<typeof registration>, controller: object | null = {}) {
  return { register: vi.fn(async () => reg), controller }
}

async function start(reg: ReturnType<typeof registration>, o: { win?: ReturnType<typeof windowFake>; controller?: object | null } = {}) {
  const win = o.win ?? windowFake()
  const sw = container(reg, o.controller === undefined ? {} : o.controller)
  const state = await startServiceWorker(sw as never, win as never)
  return { win, sw, state }
}

describe('a new worker takes over once it has installed', () => {
  it('asks one that is already waiting, at once', async () => {
    const w = worker('installed')
    await start(registration({ waiting: w }))
    expect(w.postMessage).toHaveBeenCalledWith('sm-take-over')
  })

  it('asks one the browser was already installing, once it has installed, and only once', async () => {
    const w = worker('installing')
    await start(registration({ installing: w }))
    expect(w.postMessage).not.toHaveBeenCalled()
    w.become('installed')
    w.become('installed')
    w.become('activating')
    expect(w.postMessage).toHaveBeenCalledTimes(1)
  })

  it('asks one found later, once it has installed', async () => {
    const reg = registration()
    await start(reg)
    const w = worker('installing')
    reg.find(w)
    expect(w.postMessage).not.toHaveBeenCalled()
    w.become('installed')
    expect(w.postMessage).toHaveBeenCalledWith('sm-take-over')
  })

  it('never asks one that failed to install', async () => {
    const w = worker('installing')
    await start(registration({ installing: w }))
    w.become('redundant')
    expect(w.postMessage).not.toHaveBeenCalled()
  })
})

describe('the app asks whether a new version is out', () => {
  it('at start, when the connection returns, and every 30 minutes', async () => {
    vi.useFakeTimers()
    const reg = registration()
    const { win } = await start(reg)
    expect(reg.update).toHaveBeenCalledTimes(1)
    win.goOnline()
    expect(reg.update).toHaveBeenCalledTimes(2)
    await vi.advanceTimersByTimeAsync(CHECK_EVERY_MS)
    expect(reg.update).toHaveBeenCalledTimes(3)
  })

  it('is quiet when the browser refuses the worker, or a check fails', async () => {
    const refused = { register: async () => { throw new Error('SecurityError') }, controller: null }
    await expect(startServiceWorker(refused as never, windowFake() as never)).resolves.toBeNull()
    const reg = registration()
    reg.update.mockRejectedValue(new Error('offline'))
    const { state } = await start(reg)
    expect(state).not.toBeNull()
    await expect(state!.settled()).resolves.toBe(true)
  })
})

describe('updating() and settled(), which hold the background fetch of screens back', () => {
  it('settles at once when the worker is in control and nothing new is arriving', async () => {
    const { state } = await start(registration())
    expect(state!.updating()).toBe(false)
    await expect(state!.settled()).resolves.toBe(true)
  })

  it('waits for the first check for a new version to finish', async () => {
    vi.useFakeTimers()
    const reg = registration()
    let answer!: () => void
    reg.update.mockImplementationOnce(() => new Promise<undefined>((r) => { answer = () => r(undefined) }))
    const { state } = await start(reg)
    let settled: boolean | null = null
    void state!.settled().then((v) => { settled = v })
    await vi.advanceTimersByTimeAsync(5 * SETTLE_LOOK_MS)
    expect(settled).toBeNull()
    answer()
    await vi.advanceTimersByTimeAsync(0)
    expect(settled).toBe(true)
  })

  it('while a new version installs and waits, says updating, and settles once it has taken over', async () => {
    vi.useFakeTimers()
    const next = worker('installing')
    const reg = registration({ installing: next })
    const { state } = await start(reg)
    let settled: boolean | null = null
    void state!.settled().then((v) => { settled = v })
    expect(state!.updating()).toBe(true)
    // Installed, waiting for the old worker to let go.
    reg.installing = null
    reg.waiting = next
    next.become('installed')
    await vi.advanceTimersByTimeAsync(10 * SETTLE_LOOK_MS)
    expect(state!.updating()).toBe(true)
    expect(settled).toBeNull()
    // It takes over.
    reg.waiting = null
    reg.active = next
    next.become('activated')
    await vi.advanceTimersByTimeAsync(SETTLE_LOOK_MS)
    expect(state!.updating()).toBe(false)
    expect(settled).toBe(true)
  })

  it('on the first visit, settles once the new worker controls the page', async () => {
    vi.useFakeTimers()
    const first = worker('installing')
    const reg = registration({ installing: first, active: null })
    const { sw, state } = await start(reg, { controller: null })
    let settled: boolean | null = null
    void state!.settled().then((v) => { settled = v })
    reg.installing = null
    reg.active = first
    first.become('activated')
    await vi.advanceTimersByTimeAsync(4 * SETTLE_LOOK_MS)
    expect(settled).toBeNull() // active, but not yet in control of this page
    sw.controller = {}
    await vi.advanceTimersByTimeAsync(SETTLE_LOOK_MS)
    expect(settled).toBe(true)
  })

  it('settles when the first install failed, as there is no worker to wait for', async () => {
    vi.useFakeTimers()
    const first = worker('installing')
    const reg = registration({ installing: first, active: null })
    const { state } = await start(reg, { controller: null })
    let settled: boolean | null = null
    void state!.settled().then((v) => { settled = v })
    reg.installing = null
    first.become('redundant')
    await vi.advanceTimersByTimeAsync(SETTLE_LOOK_MS)
    expect(settled).toBe(true)
  })

  it('gives up, saying no, when a new version never takes over', async () => {
    vi.useFakeTimers()
    const { state } = await start(registration({ waiting: worker('installed') }))
    let settled: boolean | null = null
    void state!.settled().then((v) => { settled = v })
    await vi.advanceTimersByTimeAsync(SETTLE_GIVE_UP_MS - SETTLE_LOOK_MS)
    expect(settled).toBeNull()
    await vi.advanceTimersByTimeAsync(SETTLE_LOOK_MS)
    expect(settled).toBe(false)
  })
})
