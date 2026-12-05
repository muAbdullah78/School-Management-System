// THE OFFLINE APP IS EVERY FILE OF THE BUILD, and the service worker is told
// which they are.
//
// public/sw.js keeps a copy of the app on the device, so it opens with no
// connection; the Windows program opens it offline from that same copy
// (desktop/ui/index.html). Since the app was split into a file per screen
// (src/screens.ts), the worker cannot learn the whole app from the files a
// page happens to fetch: a screen nobody has opened was never fetched. So the
// build writes the list of every file into the worker (vite.config.ts), the
// worker fetches them all when it installs, and when it takes over it deletes
// the files of earlier builds that the list no longer names, so a device does
// not keep every build it has ever run.
//
// THE LIST IS ALSO WHAT DELIVERS A NEW WORKER. A browser compares the worker
// script byte for byte on each visit, and every deploy that changes a file
// changes the list, so the new worker installs on every device's next visit.
//
// Checked after each build by scripts/check-offline-files.mjs; the browser
// behaviour by scripts/check-offline-screens.mjs at the repository root.

/** The line in public/sw.js that the build replaces. */
export const MARKER = 'const ASSETS = []'
const MARKER_LINE = /^const ASSETS = \[\]$/gm
const FILLED_LINE = /^const ASSETS = (\[.*\])$/m

/** The files the worker keeps: everything the build wrote under assets/, as the paths a browser asks for. */
export function workerAssets(fileNames) {
  return fileNames
    .filter((f) => f.startsWith('assets/') && !f.endsWith('.map'))
    .map((f) => `/${f}`)
    .sort()
}

/** sw.js with the list written in. Throws unless the marker line is there exactly once. */
export function fillWorkerAssets(source, files) {
  const found = (source.match(MARKER_LINE) ?? []).length
  if (found !== 1) {
    throw new Error(
      `public/sw.js must have the line "${MARKER}" exactly once (found ${found}). ` +
      'The build writes the list of every file of the app there, and without it ' +
      'the worker keeps only the screens somebody has already opened.',
    )
  }
  if (files.length === 0) {
    throw new Error('the build wrote no files under assets/, so there is nothing for the worker to keep')
  }
  // A function, so nothing in a file name is read as a replacement pattern ($&).
  return source.replace(MARKER_LINE, () => `const ASSETS = ${JSON.stringify(files)}`)
}

/** The list a built sw.js carries, or null when it carries none. */
export function readWorkerAssets(source) {
  const m = FILLED_LINE.exec(source)
  if (!m) return null
  try {
    const list = JSON.parse(m[1])
    return Array.isArray(list) && list.every((x) => typeof x === 'string') ? list : null
  } catch {
    return null
  }
}
