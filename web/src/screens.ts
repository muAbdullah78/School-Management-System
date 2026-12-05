// The screens that load on first use, and the background fetch that makes
// them instant anyway.
//
// WHY THE APP IS SPLIT. It used to be one 2.2 MB script. Nothing could be
// drawn, not even the sign-in page, until all of it had arrived, which on a
// Pakistani mobile connection is the better part of a minute for the first
// visit and again after every update. Now the sign-in page, the shell and the
// offline engine arrive first, and each screen below is a separate file.
//
// WHY THAT DOES NOT COST THE OFFLINE APP ANYTHING. The service worker is
// told every file of the build and fetches them all when it installs
// (public/sw.js, scripts/worker-assets.mjs), so a school that loads the app
// once with a connection has every screen on the device, exactly as it did
// when everything was one file. Inside the Android app the files are on the
// phone already.
//
// AND WHY EVERY SCREEN IS STILL FETCHED IN THE BACKGROUND. Once the first
// screen has drawn and the browser is idle, prefetchScreens() loads every
// screen, one after another, so opening one later is instant rather than a
// moment of "Loading…". It also catches any file the worker's install failed
// to fetch (this fetch passes through the worker, which keeps it), and a page
// left open across a deploy already holds every screen it can open.
//
// NEVER WHILE A NEW VERSION OF THE WORKER IS ARRIVING. A long run of requests
// through the old worker holds back the new one's takeover, and a page opened
// at the moment the run ends can hang for good (lib/serviceWorker.ts). On the
// website and in the Windows program it starts once the worker has settled,
// and stops when a new version starts to arrive (main.tsx).
//
// WHEN A SCREEN'S FILE CANNOT BE FETCHED: see lib/chunks.ts. After a new
// version is deployed the page reloads itself once; with no connection the
// screen's error boundary says so.
import { lazy, type ComponentType, type LazyExoticComponent } from 'react'
import { isChunkLoadError, reloadForNewVersion } from '@/lib/chunks'

const loaders: Array<() => Promise<unknown>> = []

/** A screen that loads on first use. Exported for its tests. */
export function screen<M, P extends object>(
  load: () => Promise<M>,
  pick: (m: M) => ComponentType<P>,
): LazyExoticComponent<ComponentType<P>> {
  loaders.push(load)
  return lazy(() => load().then(
    (m) => ({ default: pick(m) }),
    (e: unknown) => {
      if (isChunkLoadError(e) && navigator.onLine !== false && reloadForNewVersion()) {
        return new Promise<never>(() => { /* the page is reloading */ })
      }
      throw e
    },
  ))
}

// In the order prefetchScreens fetches them: what most people open first.
export const Dashboard = screen(() => import('@/pages/Dashboard'), (m) => m.Dashboard)
export const FeesPage = screen(() => import('@/pages/fees/FeesPage'), (m) => m.FeesPage)
export const AttendancePage = screen(() => import('@/pages/attendance/AttendancePage'), (m) => m.AttendancePage)
export const PortalPage = screen(() => import('@/pages/portal/PortalPage'), (m) => m.PortalPage)
export const StudentsPage = screen(() => import('@/pages/students/StudentsPage'), (m) => m.StudentsPage)
export const AdmissionsPage = screen(() => import('@/pages/admissions/AdmissionsPage'), (m) => m.AdmissionsPage)
export const ExamsPage = screen(() => import('@/pages/exams/ExamsPage'), (m) => m.ExamsPage)
export const TestsPage = screen(() => import('@/pages/assessments/TestsPage'), (m) => m.TestsPage)
export const AccountsPage = screen(() => import('@/pages/accounts/AccountsPage'), (m) => m.AccountsPage)
export const StaffPage = screen(() => import('@/pages/staff/StaffPage'), (m) => m.StaffPage)
export const ReportsPage = screen(() => import('@/pages/reports/ReportsPage'), (m) => m.ReportsPage)
export const CertificatesPage = screen(() => import('@/pages/certificates/CertificatesPage'), (m) => m.CertificatesPage)
export const EnquiriesPage = screen(() => import('@/pages/admissions/EnquiriesPage'), (m) => m.EnquiriesPage)
export const BirthdaysPage = screen(() => import('@/pages/people/BirthdaysPage'), (m) => m.BirthdaysPage)
export const SettingsPage = screen(() => import('@/pages/SettingsPage'), (m) => m.SettingsPage)
export const OfflineWorkPage = screen(() => import('@/pages/OfflineWorkPage'), (m) => m.OfflineWorkPage)
export const Account = screen(() => import('@/pages/Account'), (m) => m.Account)
export const CheckIn = screen(() => import('@/pages/CheckIn'), (m) => m.CheckIn)
export const FeedbackPage = screen(() => import('@/pages/FeedbackPage'), (m) => m.FeedbackPage)
export const ChoosePlan = screen(() => import('@/pages/ChoosePlan'), (m) => m.ChoosePlan)
export const InAppSubscription = screen(() => import('@/native/InAppSubscription'), (m) => m.InAppSubscription)
export const Signup = screen(() => import('@/pages/Signup'), (m) => m.Signup)
export const PlatformPage = screen(() => import('@/pages/platform/PlatformPage'), (m) => m.PlatformPage)

let started: Promise<void> | null = null

/**
 * Fetch every screen's file, one after another, once. One at a time, so the
 * background fetch never crowds out what the person is actually waiting for.
 * A file that fails is left: the screen fetches it again when it is opened.
 * Before each file it asks stop(), and gives up for good when that says so.
 */
export function prefetchScreens(stop: () => boolean = () => false): Promise<void> {
  started ??= loadInTurn(loaders, stop)
  return started
}

/** Each load after the one before has settled, asking stop() first. Exported for its tests. */
export async function loadInTurn(loads: Array<() => Promise<unknown>>, stop: () => boolean): Promise<void> {
  for (const load of loads) {
    if (stop()) return
    await load().then(() => undefined, () => undefined)
  }
}

/**
 * Start prefetchScreens once the page has loaded, ready() (when given) has
 * said yes, and the browser has a quiet moment. ready() saying no, or
 * failing, means no background fetch for this page: every screen still
 * opens, fetched when it is first opened.
 */
export function prefetchWhenIdle(
  win: Window = window,
  opts: {
    ready?: () => Promise<boolean>
    stop?: () => boolean
    run?: (stop: () => boolean) => unknown
  } = {},
): void {
  const run = opts.run ?? prefetchScreens
  const stop = opts.stop ?? (() => false)
  const idle = () => {
    const ric = (win as Window & {
      requestIdleCallback?: (cb: () => void, o?: { timeout: number }) => number
    }).requestIdleCallback
    if (ric) ric.call(win, () => { void run(stop) }, { timeout: 5_000 })
    else win.setTimeout(() => { void run(stop) }, 2_000)
  }
  const begin = () => {
    if (opts.ready) void opts.ready().then((yes) => { if (yes) idle() }, () => undefined)
    else idle()
  }
  if (win.document.readyState === 'complete') begin()
  else win.addEventListener('load', begin, { once: true })
}

/** How many screens load on first use (for the test that keeps this list whole). */
export const SCREEN_COUNT = (): number => loaders.length
