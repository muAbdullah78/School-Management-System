import { defineConfig, type Plugin } from 'vite'
import react from '@vitejs/plugin-react'
import { fileURLToPath, URL } from 'node:url'
import { readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { execSync } from 'node:child_process'
import { fillWorkerAssets, workerAssets } from './scripts/worker-assets.mjs'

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

/**
 * THE FRAMEWORK IN A FILE OF ITS OWN. React, the router, the query cache and
 * the Supabase client change only when a dependency is upgraded, so in a file
 * apart from the app's own code they keep the same name from one deploy to the
 * next. A phone that already has them fetches only the screens that changed,
 * where it used to fetch all 2.2 MB again after every deploy.
 */
const FRAMEWORK = /[\\/]node_modules[\\/](react|react-dom|scheduler|react-router|react-router-dom|@remix-run[\\/]router|@tanstack[\\/][^\\/]+|@supabase[\\/][^\\/]+)[\\/]/

/**
 * EVERY FILE OF THE BUILD, WRITTEN INTO THE SERVICE WORKER. Vite has copied
 * public/sw.js into dist/ by the time the bundle is written; this replaces its
 * empty ASSETS line with the list, so the worker keeps the whole app on the
 * device and not just the screens somebody has opened. Why, in full:
 * scripts/worker-assets.mjs. A sw.js without the line stops the build.
 */
function workerAssetList(): Plugin {
  return {
    name: 'sm-worker-asset-list',
    apply: 'build',
    writeBundle(options, bundle) {
      const file = join(options.dir ?? 'dist', 'sw.js')
      writeFileSync(file, fillWorkerAssets(readFileSync(file, 'utf8'), workerAssets(Object.keys(bundle))))
    },
  }
}

// https://vitejs.dev/config/
export default defineConfig({
  plugins: [react(), workerAssetList()],
  build: {
    rollupOptions: {
      output: {
        manualChunks: (id) => (FRAMEWORK.test(id) ? 'framework' : undefined),
      },
    },
  },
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
