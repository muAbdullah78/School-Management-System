#!/usr/bin/env node
// The first load stays small: run after `npm run build`.
//
// The app was one 2.2 MB script, and nothing at all could be drawn, not even
// the sign-in page, until every byte had arrived. It is split now (src/screens.ts):
// the sign-in page, the shell, the offline engine and the framework come
// first, and every screen is a file of its own, fetched in the background once
// the app is idle.
//
// What undoes that is quiet: one ordinary `import { X } from '@/pages/...'` in
// any file the shell loads pulls that screen, and everything it uses, back
// into the first load, and nothing breaks, so nothing says so. This does. It
// reads dist/index.html the way a browser does, adds up the scripts it is told
// to fetch before anything can run (the entry and every modulepreload), and
// fails above the limit below.
//
// When it fails: find the import that made the first load grow (usually a page
// or a large library imported by the shell, AppShell, a gate or main.tsx) and
// take it through src/screens.ts instead. Raise the limit only for growth the
// first screen really needs, and say why here.
//
//   cd web && npm run build && node scripts/check-first-load.mjs
import { readFileSync, statSync } from 'node:fs'

// 800 kB (kB of 1024 bytes, as below): the first load was 735 kB when this
// was written (the framework 421 kB, the app's own first file 314 kB). Any one
// of the larger screens (the operator console 263 kB, Settings 222 kB,
// Students 157 kB, Exams 116 kB, Fees 104 kB, Reports 84 kB, Staff 72 kB)
// pulled back into it breaks the limit on its own.
export const LIMIT_KB = 800

/** The scripts a browser fetches before the app can run, from the built index.html. */
export function firstLoadScripts(html) {
  const out = new Set()
  for (const m of html.matchAll(/<script\b[^>]*\btype="module"[^>]*\bsrc="([^"]+)"/g)) out.add(m[1])
  for (const m of html.matchAll(/<link\b[^>]*\brel="modulepreload"[^>]*\bhref="([^"]+)"/g)) out.add(m[1])
  return [...out]
}

function main() {
  const dist = new URL('../dist/', import.meta.url)
  let html
  try {
    html = readFileSync(new URL('index.html', dist), 'utf8')
  } catch {
    console.error('::error::dist/index.html is missing: run npm run build first')
    process.exit(1)
  }
  const scripts = firstLoadScripts(html)
  if (scripts.length === 0) {
    console.error('::error::dist/index.html names no module script, so this check cannot measure anything')
    process.exit(1)
  }
  let total = 0
  const rows = []
  for (const src of scripts) {
    const bytes = statSync(new URL(src.replace(/^\//, ''), dist)).size
    total += bytes
    rows.push(`  ${(bytes / 1024).toFixed(0).padStart(5)} kB  ${src}`)
  }
  const kb = total / 1024
  if (kb > LIMIT_KB) {
    console.error(`::error::The first load is ${kb.toFixed(0)} kB, over the ${LIMIT_KB} kB limit. A screen or a large library is being loaded before the sign-in page can draw. See the top of web/scripts/check-first-load.mjs.`)
    console.error(rows.join('\n'))
    process.exit(1)
  }
  console.log(`first load: ${kb.toFixed(0)} kB of script in ${scripts.length} file(s), within ${LIMIT_KB} kB`)
  console.log(rows.join('\n'))
}

if (import.meta.url === `file://${process.argv[1]}`) main()
