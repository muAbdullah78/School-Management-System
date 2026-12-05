import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import { fileURLToPath, URL } from 'node:url'
import { readFileSync } from 'node:fs'
import { execSync } from 'node:child_process'

/**
 * WHICH APP THIS IS, stamped into every build.
 *
 * VERSION: "version" in web/package.json, the one product version. The website,
 * the Android app (android.yml takes its versionName from the same line, and
 * refuses a release tag that disagrees) and the database's oldest accepted
 * version (fn__min_app_version) all speak this number, so "which version is
 * that phone on?" has one answer everywhere: the offline hello, the operator's
 * device list, error reports and Google Play.
 *
 * BUILD: the commit it was built from, so two deploys of the same version can
 * be told apart in an error report. Cloudflare and GitHub say which commit;
 * elsewhere git is asked, and a copy with no git is "dev".
 */
const version: string = JSON.parse(readFileSync(new URL('./package.json', import.meta.url), 'utf8')).version

function buildId(): string {
  const sha = process.env.WORKERS_CI_COMMIT_SHA || process.env.CF_PAGES_COMMIT_SHA || process.env.GITHUB_SHA
  let id = sha ? sha.slice(0, 12) : ''
  if (!id) {
    try {
      id = execSync('git rev-parse --short=12 HEAD', { stdio: ['ignore', 'pipe', 'ignore'] }).toString().trim()
    } catch { /* not a git checkout */ }
  }
  return /^[0-9A-Za-z._-]{1,40}$/.test(id) ? id : 'dev'
}

// https://vitejs.dev/config/
export default defineConfig({
  plugins: [react()],
  define: {
    'import.meta.env.VITE_APP_VERSION': JSON.stringify(version),
    'import.meta.env.VITE_APP_BUILD': JSON.stringify(buildId()),
  },
  resolve: {
    alias: {
      '@': fileURLToPath(new URL('./src', import.meta.url)),
    },
  },
  server: {
    host: true, // expose on the LAN so teacher phones can reach the dev server
    port: 5173,
  },
  test: {
    // `npm test` runs the unit tests under src/ only.
    //
    // web/tools/ holds RENDERING HARNESSES, not tests: they render a printable
    // to an HTML file so it can be looked at in a browser. They assert nothing,
    // they write files, and they need `npm run build` to have run first for the
    // stylesheet — so they must never run in CI. Run one deliberately with:
    //
    //   npm run harness                    (all of them)
    //   npm run harness -- balance-sheet   (just one)
    //
    // A bare `vitest run tools/...` does NOT work: a CLI file argument filters
    // `include` rather than adding to it, so it matches nothing. That is what
    // vitest.harness.config.ts exists for.
    //
    // The challan harness earned its keep immediately: it showed a fully paid
    // slip printing "PAST DUE — PAY IMMEDIATELY", which no assertion about
    // markup would have caught.
    include: ['src/**/*.{test,spec}.{ts,tsx}'],
  },
})
