// Starting the service worker (public/sw.js), which keeps the whole app on the
// device so it opens offline; the Windows program opens it offline from that
// copy. main.tsx calls this on the website and in the Windows program, never
// inside the Android app, whose files are already on the phone.

/** How often a window left open asks whether a new version is out. */
export const CHECK_EVERY_MS = 30 * 60_000

/** settled(): how often it looks, and when it stops waiting. */
export const SETTLE_LOOK_MS = 250
export const SETTLE_GIVE_UP_MS = 60_000

/** What the rest of the app may ask about the worker. */
export interface WorkerState {
  /** True while a new version of the worker is installing or waiting to take over. */
  updating(): boolean
  /**
   * Resolves true once the worker is in control of this page (or has none to
   * be: its install failed) and no new version is on its way in. False if that
   * has not happened within SETTLE_GIVE_UP_MS.
   */
  settled(): Promise<boolean>
}

type Win = Pick<Window, 'addEventListener' | 'setInterval' | 'setTimeout'>

/**
 * Registers the worker and keeps it up to date. Resolves with what the rest of
 * the app may ask about it, or null when this browser refuses a worker.
 */
export function startServiceWorker(
  sw: Pick<ServiceWorkerContainer, 'register' | 'controller'>,
  win: Win = window,
): Promise<WorkerState | null> {
  return sw.register('/sw.js').then((reg): WorkerState => {
    // A NEW WORKER TAKES OVER AS SOON AS IT HAS INSTALLED: it asks to at the
    // end of its install (skipWaiting). Chrome lets it once the worker it
    // replaces has nothing in hand, and checks again whenever that worker
    // finishes something. The page asks once more when the new one has
    // installed (sw.js, 'sm-take-over'), which costs nothing. The browser may
    // have begun installing it before this code ran, so a worker already
    // waiting or already installing is watched as well as one found later.
    const takeOverWhenInstalled = (w: ServiceWorker | null) => {
      if (!w) return
      let asked = false
      const ask = () => {
        if (asked || w.state !== 'installed') return
        asked = true
        w.postMessage('sm-take-over')
      }
      ask()
      w.addEventListener('statechange', ask)
    }
    takeOverWhenInstalled(reg.waiting)
    takeOverWhenInstalled(reg.installing)
    reg.addEventListener('updatefound', () => takeOverWhenInstalled(reg.installing))

    // EVERY DEPLOY IS A NEW WORKER (it carries the name of every file of the
    // build), and it is what deletes the old files and fetches any the device
    // is missing. A browser looks for a new one by itself only once the page
    // has gone quiet, which a Windows window left open all week rarely is. So
    // the app asks: now, whenever the connection comes back, and every 30
    // minutes. Each ask is one small request when nothing has changed.
    const firstCheck = reg.update().then(() => undefined, () => undefined)
    const check = () => { reg.update().catch(() => { /* asked again later */ }) }
    win.addEventListener('online', check)
    win.setInterval(check, CHECK_EVERY_MS)

    // WHAT MUST NOT GO THROUGH A WORKER THAT IS BEING REPLACED. Chrome holds
    // the takeover back while the old worker is answering the page. Answering
    // a long run of requests, as the background fetch of every screen is,
    // holds it back the whole time, and the page that ends the run by opening
    // another page is then opened at the very moment the workers change over.
    // Chrome can lose that page load: it hung for good, every time, in
    // scripts/check-offline-screens.mjs, until something else was opened. So
    // the background fetch waits for settled() and stops when updating()
    // says a new version has started to arrive (main.tsx, screens.ts).
    const updating = () => !!(reg.installing || reg.waiting)
    const quiet = () => !updating() && (sw.controller !== null || reg.active === null)
    const settled = () => firstCheck.then(() => new Promise<boolean>((resolve) => {
      let waited = 0
      const look = () => {
        if (quiet()) return resolve(true)
        if (waited >= SETTLE_GIVE_UP_MS) return resolve(false)
        waited += SETTLE_LOOK_MS
        win.setTimeout(look, SETTLE_LOOK_MS)
      }
      look()
    }))
    return { updating, settled }
  }).catch(() => {
    /* offline support is a progressive enhancement; ignore failures */
    return null
  })
}
