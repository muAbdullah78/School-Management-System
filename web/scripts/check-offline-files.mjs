#!/usr/bin/env node
// The offline copy is the whole app: run after `npm run build`.
//
// The service worker keeps the files of the build on the device so the app
// opens with no connection, and the Windows program opens it offline from that
// copy. Since the app became a file per screen, the worker knows which files
// those are only because the build writes the list into dist/sw.js
// (scripts/worker-assets.mjs, called from vite.config.ts).
//
// What breaks that is quiet. Remove the plugin, rename the line in sw.js, or
// emit files somewhere the list does not look, and the build still passes and
// the app still works online. Offline, every screen nobody had opened yet says
// it is not on this device. This compares the list with the files on disk and
// fails on any difference.
//
//   cd web && npm run build && node scripts/check-offline-files.mjs
import { readFileSync, readdirSync } from 'node:fs'
import { readWorkerAssets, workerAssets } from './worker-assets.mjs'

/** Every file the worker should keep, from what the build wrote to disk. */
function filesOnDisk(dist) {
  const out = []
  const walk = (dir, rel) => {
    for (const e of readdirSync(new URL(dir, dist), { withFileTypes: true })) {
      if (e.isDirectory()) walk(`${dir}${e.name}/`, `${rel}${e.name}/`)
      else out.push(`${rel}${e.name}`)
    }
  }
  walk('assets/', 'assets/')
  return workerAssets(out)
}

function main() {
  const dist = new URL('../dist/', import.meta.url)
  let sw, html
  try {
    sw = readFileSync(new URL('sw.js', dist), 'utf8')
    html = readFileSync(new URL('index.html', dist), 'utf8')
  } catch {
    console.error('::error::dist/sw.js or dist/index.html is missing: run npm run build first')
    process.exit(1)
  }
  const list = readWorkerAssets(sw)
  const problems = []
  if (!list || list.length === 0) {
    problems.push('dist/sw.js carries no list of the files to keep. The build should have written it (vite.config.ts, workerAssetList).')
  } else {
    const disk = filesOnDisk(dist)
    const missing = disk.filter((f) => !list.includes(f))
    const extra = list.filter((f) => !disk.includes(f))
    if (missing.length) problems.push(`the worker's list leaves out ${missing.length} file(s) of the build: ${missing.slice(0, 5).join(', ')}`)
    if (extra.length) problems.push(`the worker's list names ${extra.length} file(s) the build did not write: ${extra.slice(0, 5).join(', ')}`)
    const named = [...html.matchAll(/(?:src|href)="(\/assets\/[^"?#]+)"/g)].map((m) => m[1])
    const unnamed = named.filter((f) => !list.includes(f))
    if (unnamed.length) problems.push(`index.html starts the app from file(s) the worker's list leaves out: ${unnamed.join(', ')}`)
  }
  if (problems.length) {
    for (const p of problems) console.error(`::error::${p}`)
    console.error('Offline, the screens in those files would say they are not on this device. See the top of web/scripts/check-offline-files.mjs.')
    process.exit(1)
  }
  console.log(`offline copy: the service worker keeps all ${list.length} files of the build`)
}

if (import.meta.url === `file://${process.argv[1]}`) main()
