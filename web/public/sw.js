/* School Manager service worker.
 *
 * Strategy:
 *  - Navigations (SPA routes) → network-first, fall back to the cached app
 *    shell, so the app opens offline and the client-side router takes over.
 *  - The build's files under /assets/ (Vite's fingerprinted JS/CSS) →
 *    cache-first and nothing more: a fingerprinted name never changes its
 *    content (see v3, 5).
 *  - Other same-origin static files (icons, the manifest) → cache-first with
 *    a background refresh, so they load instantly and still pick up a change.
 *  - Cross-origin requests (the school's Supabase API) are never touched, so
 *    auth and Row Level Security are unaffected and no user data is ever
 *    cached on the device.
 *
 * WHY THIS FILE WAS REWRITTEN
 *
 * A school reported the sign-in page loading for a minute and then going
 * completely white. Reproduced: a browser holding an OLD index.html asks for
 * an asset name that no longer exists, wrangler.jsonc answers a missing path
 * with index.html at 200 as text/html, and Chrome refuses to execute HTML as a
 * module script. Blank page, 200 in the network tab, one console line nobody
 * opens. See the long comment in web/index.html for the full trace.
 *
 * THIS FILE WAS ONE OF THE THREE WAYS TO BE HANDED THAT OLD index.html, and it
 * was the only one that could hold on to it indefinitely. Three defects:
 *
 *   1. THE CACHE NAME WAS A CONSTANT, so `activate` only ever ran when this
 *      file itself changed, which it had not since August. Every deploy in
 *      between left whatever was in `sm-shell-v1` exactly where it was.
 *   2. IT WOULD SERVE AND CACHE AN HTML RESPONSE FOR A SCRIPT REQUEST. The
 *      SPA fallback answers a missing asset with a page, at 200, and this
 *      treated that as a successful fetch and stored it. So one bad moment
 *      poisoned the cache with a page under a script's name, and every
 *      subsequent load served it from disk, instantly, for ever.
 *   3. respondWith COULD BE HANDED undefined. `return cached || network`,
 *      where network's own catch resolves to `cached`: for an asset that was
 *      not cached and whose fetch failed, that is respondWith(undefined),
 *      which is a TypeError and turns a recoverable hiccup into a hard failure.
 *
 * The version below is bumped as part of this fix, which is what unsticks
 * anybody already holding a poisoned cache: this file has changed, so `install`
 * runs, `activate` deletes every cache that is not the current one, and the
 * next navigation is clean. RAISE IT whenever this file's caching behaviour
 * changes.
 *
 * v3: THE APP IS NOW A FILE PER SCREEN (web/src/screens.ts), and a worker
 * that kept only what passed through it would keep only the screens somebody
 * had opened. Offline, every other screen would fail, and the Windows program,
 * which opens the app offline from this copy, would fail the same way.
 *
 *   1. THE BUILD WRITES EVERY FILE OF THE APP INTO ASSETS BELOW
 *      (web/scripts/worker-assets.mjs). Install fetches all of them, skipping
 *      any already kept, so after one visit with a connection the whole app
 *      is on the device. A file that fails to arrive is fetched again when
 *      the app asks for it.
 *   2. ACTIVATE DELETES THE FILES OF EARLIER BUILDS: anything under /assets/
 *      that the list does not name. Without this every deploy's files stayed
 *      on every device for good. A list that is empty (this file as it sits
 *      in public/, before a build) deletes nothing.
 *   3. EVERY DEPLOY NOW DELIVERS A NEW WORKER, because the list is part of
 *      this file and the browser compares it byte for byte on each visit.
 *   4. THE SHELL IS FETCHED FROM "/" and never kept as a redirect. A host may
 *      answer /index.html with a redirect to /, and Chrome refuses a
 *      redirected response as the answer to a navigation, which would have
 *      made every offline start fail.
 *   5. A FILE UNDER /assets/ IS NEVER FETCHED AGAIN once kept. Its name is a
 *      fingerprint of its content, so a new version is a new name. Every file
 *      served from the cache used to be fetched and stored again behind the
 *      answer: the whole app, rewritten on the device on every page load.
 *
 * Raised from v2 for this, which also clears the single 2.2 MB file of every
 * earlier build out of every device.
 */
const CACHE = 'sm-shell-v3'
const SHELL = '/index.html'

/* Every file of this build, written here by the build. Do not edit the line
 * below by hand: the build refuses a sw.js without it, exactly as written. */
const ASSETS = []

/* A response that is HTML when HTML was not asked for is the SPA fallback
 * standing in for a file that is not there. Believing it is what poisoned the
 * cache, so it is named once and checked in both directions. */
function isHtml(res) {
  const type = res && res.headers && res.headers.get('content-type')
  return !!type && type.indexOf('text/html') !== -1
}

/* respondWith REQUIRES a Response. Returning undefined from any branch below
 * fails the request outright, so every path ends at one of these. */
function offline() {
  return new Response('', {
    status: 503,
    statusText: 'Offline',
    headers: { 'Content-Type': 'text/plain' },
  })
}

/* A response as it will be kept for the shell: never one that was redirected
 * (see v3 above). The body is read into a new Response, which has no redirect
 * in its history. */
function asShell(res) {
  if (!res.redirected) return Promise.resolve(res)
  return res.blob().then((body) => new Response(body, {
    status: res.status, statusText: res.statusText, headers: res.headers,
  }))
}

/* The fingerprinted files a page names: its script, the scripts it preloads,
 * its stylesheet. Kept as well as ASSETS, so a worker whose list is empty
 * still keeps what the shell needs to start. */
function assetsNamedIn(html) {
  const out = []
  const re = /(?:src|href)="(\/assets\/[^"?#]+)"/g
  let m
  while ((m = re.exec(html))) if (out.indexOf(m[1]) === -1) out.push(m[1])
  return out
}

/* The shell, from "/" (see v3, 4), and the files it names. */
function keepShell(c) {
  return fetch('/', { cache: 'no-cache' }).then((res) => {
    // Only a real page is worth keeping as the shell: the same rule as a
    // navigation below.
    if (!res || res.status !== 200 || !isHtml(res)) return []
    return res.clone().text().then((html) => asShell(res)
      .then((shell) => c.put(SHELL, shell))
      .then(() => assetsNamedIn(html)))
  }).catch(() => [])
}

/* Fetch and keep every file not already kept, four at a time so the page in
 * front of the person keeps most of the connection. A file is kept only if it
 * really is one: a page answered for a script's name is never kept. A file
 * that fails is left for the app to fetch when it needs it. */
function keepFiles(c, urls) {
  const queue = urls.slice()
  function next() {
    const url = queue.shift()
    if (!url) return Promise.resolve()
    return c.match(url)
      .then((hit) => {
        if (hit && !isHtml(hit)) return
        return fetch(url).then((res) => {
          if (res && res.status === 200 && !isHtml(res)) return c.put(url, res)
        })
      })
      .catch(() => {})
      .then(next)
  }
  return Promise.all([next(), next(), next(), next()])
}

/* Delete the files of earlier builds (see v3, 2). */
function dropOldFiles(c) {
  if (ASSETS.length === 0) return Promise.resolve()
  return c.keys().then((reqs) => Promise.all(reqs.map((req) => {
    const path = new URL(req.url).pathname
    if (path.indexOf('/assets/') === 0 && ASSETS.indexOf(path) === -1) return c.delete(req)
  })))
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE)
      .then((c) => keepShell(c).then((named) =>
        keepFiles(c, ASSETS.concat(named.filter((u) => ASSETS.indexOf(u) === -1)))))
      .catch(() => {})
      .then(() => self.skipWaiting()),
  )
})

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(
        keys.filter((k) => k !== CACHE).map((k) => caches.delete(k)),
      ))
      .then(() => caches.open(CACHE).then(dropOldFiles))
      // Whatever went wrong above, this worker still takes over: a stale file
      // left behind costs some space, a worker that never takes over costs
      // every fix that comes after it.
      .catch(() => {})
      .then(() => self.clients.claim()),
  )
})

/* The page can ask to be let out. index.html's rescue path clears the caches
 * and unregisters directly; this is the gentler route for the app itself.
 *
 * And the page asks a worker that has installed to take over
 * (src/lib/serviceWorker.ts). The skipWaiting at the end of install is the
 * real request: Chrome grants it once the worker being replaced has nothing in
 * hand. Asking again once installed costs nothing. What the page must not do
 * meanwhile, and why, is in that file. */
self.addEventListener('message', (event) => {
  if (event.data === 'sm-drop-caches') {
    caches.keys()
      .then((keys) => Promise.all(keys.map((k) => caches.delete(k))))
      .catch(() => {})
  } else if (event.data === 'sm-take-over') {
    event.waitUntil(self.skipWaiting())
  }
})

self.addEventListener('fetch', (event) => {
  const req = event.request
  if (req.method !== 'GET') return
  let url
  try { url = new URL(req.url) } catch (e) { return }
  if (url.origin !== self.location.origin) return // never cache the Supabase API

  if (req.mode === 'navigate') {
    event.respondWith(
      fetch(req)
        .then((res) => {
          // Only a real page is worth keeping as the shell, and never as a
          // redirect (see v3 at the top).
          if (res && res.status === 200 && isHtml(res)) {
            const copy = res.clone()
            asShell(copy).then((shell) => caches.open(CACHE).then((c) => c.put(SHELL, shell)))
              .catch(() => {})
          }
          return res
        })
        .catch(() => caches.match(SHELL).then((c) => c || offline())),
    )
    return
  }

  event.respondWith(
    caches.match(req)
      .then((cached) => {
        // A cached HTML response under a non-navigation URL is the poisoned
        // entry described at the top of this file. Never serve it, and take it
        // out of the cache on the way past.
        if (cached && isHtml(cached)) {
          caches.open(CACHE).then((c) => c.delete(req)).catch(() => {})
          cached = undefined
        }
        // A fingerprinted file is exactly what was kept (see v3, 5).
        if (cached && url.pathname.indexOf('/assets/') === 0) return cached
        if (cached) {
          // Refresh in the background. Failures are ignored: the caller
          // already has a good answer.
          fetch(req)
            .then((res) => {
              if (res && res.status === 200 && !isHtml(res)) {
                const copy = res.clone()
                caches.open(CACHE).then((c) => c.put(req, copy)).catch(() => {})
              }
            })
            .catch(() => {})
          return cached
        }
        return fetch(req)
          .then((res) => {
            // THE LINE THAT STOPS THE BLANK PAGE BECOMING PERMANENT. A script
            // or stylesheet request answered with a page is a missing file, so
            // it is passed straight through to the browser (whose MIME check
            // fires the error event index.html is listening for) and NOT
            // written to the cache.
            if (res && res.status === 200 && !isHtml(res)) {
              const copy = res.clone()
              caches.open(CACHE).then((c) => c.put(req, copy)).catch(() => {})
            }
            return res
          })
          .catch(() => offline())
      })
      .catch(() => fetch(req).catch(() => offline())),
  )
})
