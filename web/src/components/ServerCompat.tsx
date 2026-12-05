// Tells everybody, in one strip, when this app and the database do not fit.
//
// Two cases, and they need different people:
//
//   * THIS APP IS OUT OF DATE. The database no longer accepts this version (its
//     fn__min_app_version is newer). The person holding it can fix it: on a
//     phone, take the update from Google Play; in a browser or the Windows
//     program, reload, which fetches the version the website now serves. Red,
//     and it cannot be hidden, because nothing the old app does is safe to
//     trust until then. The offline engine stops sending for the same reason.
//
//   * THE DATABASE IS BEHIND THIS APP. Only the vendor can fix that (paste the
//     bundles), and the check before every production build exists so that it
//     does not happen. When it does anyway, school staff are told that an
//     update is unfinished and their records are safe, so the errors some
//     screens will show do not read as something they broke. The operator
//     console says exactly what to paste (SchemaStrip).
//
// Silent when the server could not be asked: being offline is the offline
// bar's news, and a phone losing signal for a minute is nobody's.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { fetchServerInfo, judge, type Compat, type ServerAnswer } from '@/lib/serverInfo'
import { playStoreUrl } from '@/lib/config'
import { platform } from '@/offline/device'

/** How often the question is asked again while the app is open and showing. */
const RECHECK_MS = 30 * 60_000

export interface ServerCompatState {
  compat: Compat
  recheck: () => Promise<void>
}

const Ctx = createContext<ServerCompatState>({ compat: { kind: 'unknown' }, recheck: async () => undefined })

/** For tests that draw a screen as if the server had answered a certain way. */
export const ServerCompatContext = Ctx

export function useServerCompat(): ServerCompatState {
  return useContext(Ctx)
}

export function ServerCompatProvider({ children, ask = fetchServerInfo }: {
  children: ReactNode
  ask?: () => Promise<ServerAnswer>
}) {
  const [compat, setCompat] = useState<Compat>({ kind: 'unknown' })
  const lastAsked = useRef(0)
  const running = useRef<Promise<void> | null>(null)

  const recheck = useCallback((): Promise<void> => {
    if (running.current) return running.current
    const run = (async () => {
      const answer = await ask().catch(() => null)
      lastAsked.current = Date.now()
      // No answer keeps what was known. Only an answer changes the verdict.
      if (answer !== null) setCompat(judge(answer))
    })().finally(() => { running.current = null })
    running.current = run
    return run
  }, [ask])

  useEffect(() => {
    void recheck()
    const showing = () => typeof document === 'undefined' || document.visibilityState !== 'hidden'
    const onOnline = () => { void recheck() }
    const onVisible = () => {
      if (showing() && Date.now() - lastAsked.current > RECHECK_MS) void recheck()
    }
    const timer = setInterval(() => { if (showing()) void recheck() }, RECHECK_MS)
    window.addEventListener('online', onOnline)
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      clearInterval(timer)
      window.removeEventListener('online', onOnline)
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [recheck])

  const value = useMemo(() => ({ compat, recheck }), [compat, recheck])
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>
}

const LINK = 'font-medium underline underline-offset-2 hover:no-underline focus:outline-none focus-visible:ring-2 focus-visible:ring-brand-500 focus-visible:ring-offset-1'

/**
 * The strip. Drawn in the staff shell, the parents' portal and the sign-in
 * screens; the operator console has its own, more exact, line (SchemaStrip).
 */
export function ServerCompatBanner() {
  const { compat } = useServerCompat()

  if (compat.kind === 'app_too_old') {
    const onPhone = platform() === 'android'
    return (
      <div role="alert" className="border-b border-danger-200 bg-danger-50 px-4 py-2 text-sm text-danger-900 print:hidden">
        <span className="font-medium">This version of the app is out of date.</span>{' '}
        {onPhone ? (
          <span className="opacity-90">
            Update it from Google Play to keep working.{' '}
            <a href={playStoreUrl} target="_blank" rel="noopener" className={LINK}>Open Google Play</a>
          </span>
        ) : (
          <span className="opacity-90">
            Reload the page to get the new version.{' '}
            <button type="button" onClick={() => window.location.reload()} className={LINK}>Reload now</button>
          </span>
        )}
      </div>
    )
  }

  if (compat.kind === 'database_behind') {
    return (
      <div role="status" className="border-b border-due-200 bg-due-50 px-4 py-2 text-sm text-due-900 print:hidden">
        <span className="font-medium">An update to the system is not finished yet.</span>{' '}
        <span className="opacity-90">Some screens may not work until it is. Your records are safe.</span>
      </div>
    )
  }

  return null
}
