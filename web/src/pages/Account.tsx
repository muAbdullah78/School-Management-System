import { useState, type FormEvent } from 'react'
import { useNavigate } from 'react-router-dom'
import { useAuth } from '@/auth/AuthProvider'
import { supabase } from '@/lib/supabase'
import { config, deleteAccountUrl, deletionRequestHref, privacyUrl, supportEmail } from '@/lib/config'
import { useSchoolName } from '@/hooks/useSchoolName'
import { useServerCompat } from '@/components/ServerCompat'
import { aboutThisApp } from '@/lib/aboutApp'
import { APP_BUILD, APP_VERSION, platform } from '@/offline/device'

/**
 * Change my own password.
 *
 * Every role reaches this page: owner, principal, clerk, teacher, parent, so
 * it deliberately lives OUTSIDE both the staff shell and the portal rather than
 * being a tab in Settings. Settings is staff-only, and a parent who wants to
 * change their password after sharing it with a relative is the commonest case
 * of all.
 *
 * IT RE-CHECKS THE CURRENT PASSWORD FIRST, which Supabase's updateUser() does
 * not. Without that, an unattended browser at a school office. The machine at
 * the fee counter, logged in all day: is a machine on which anybody walking
 * past can lock out the account whose session is open. Re-authenticating with
 * signInWithPassword before the change costs one round trip and removes that.
 *
 * On success it signs out. The new password is not proven until it has been used
 * once, and a session left open on the old credential is a session the user
 * believes is protected by the new one.
 *
 * YOUR ACCOUNT, the second card: the privacy policy, and how to have this login
 * deleted. Google Play requires both inside the app (the policy, and a way to
 * ask for an account to be deleted that is easy to find), and this is the one
 * page every role reaches. The request is an email, written out for them,
 * because a login belongs to a school: the school is asked before anything is
 * removed, and a login with history is switched off rather than deleted (0094).
 *
 * UNDER BOTH, WHICH APP THIS IS: version, website / Android / Windows, build
 * and database (lib/aboutApp.ts), for support to ask for.
 */
export function Account() {
  const { session, profile, setPassword, signOut } = useAuth()
  const navigate = useNavigate()
  const [current, setCurrent] = useState('')
  const [pw, setPw] = useState('')
  const [pw2, setPw2] = useState('')
  const [error, setError] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [done, setDone] = useState(false)

  const email = session?.user?.email ?? ''
  const schoolName = useSchoolName()
  const { compat } = useServerCompat()
  // The build-time placeholder is not the school's name; the email asks for it instead.
  const knownSchool = schoolName === config.schoolNameFallback ? null : schoolName
  // A parent has no profile row (they are not staff), so this is how the Back
  // button knows where "back" is. Getting it wrong would send a parent to a
  // dashboard they are not allowed to see and bounce them to the portal anyway.
  const home = profile ? '/' : '/portal'

  async function onSubmit(e: FormEvent) {
    e.preventDefault()
    setError(null)
    if (pw !== pw2) {
      setError('The two new passwords do not match.')
      return
    }
    if (pw.length < 8) {
      setError('Use at least 8 characters.')
      return
    }
    if (pw === current) {
      setError('That is the password you already have.')
      return
    }
    setBusy(true)
    // Re-authenticate. On the wrong password this returns an error and, on
    // Supabase, leaves the existing session intact, so a passer-by guessing
    // gets nowhere and the real user is not signed out of their own session.
    if (supabase && email) {
      const { error: reauth } = await supabase.auth.signInWithPassword({
        email,
        password: current,
      })
      if (reauth) {
        setBusy(false)
        setError('That current password is not right.')
        return
      }
    }
    const { error } = await setPassword(pw)
    setBusy(false)
    if (error) {
      setError(error)
      return
    }
    setDone(true)
    await signOut()
  }

  return (
    <div className="flex min-h-full items-start justify-center bg-slate-100 p-4 sm:items-center">
      <div className="w-full max-w-sm space-y-4">
        <div className="rounded-lg bg-white p-6 shadow">
          <h1 className="text-lg font-semibold text-slate-800">Change your password</h1>

          {done ? (
            <>
              <p className="mt-3 rounded bg-money-50 px-3 py-2 text-sm text-money-800 ring-1 ring-money-100">
                Done. Sign in again with the new password.
              </p>
              <button
                onClick={() => navigate('/login', { replace: true })}
                className="mt-5 w-full rounded bg-brand-600 px-3 py-2 text-sm font-medium text-white hover:bg-brand-700"
              >
                Sign in
              </button>
            </>
          ) : (
            <>
              <p className="mt-1 truncate text-sm text-slate-500">{email || 'Signed in'}</p>
              <form onSubmit={onSubmit} className="mt-5 space-y-3">
                <label className="block">
                  <span className="text-sm text-slate-600">Current password</span>
                  <input
                    type="password"
                    autoComplete="current-password"
                    autoFocus
                    required
                    value={current}
                    onChange={(e) => setCurrent(e.target.value)}
                    className="mt-1 w-full rounded border border-slate-300 px-3 py-2 text-sm focus:border-brand-500 focus:outline-none focus:ring-1 focus:ring-brand-500"
                  />
                </label>
                <label className="block">
                  <span className="text-sm text-slate-600">New password</span>
                  <input
                    type="password"
                    autoComplete="new-password"
                    required
                    value={pw}
                    onChange={(e) => setPw(e.target.value)}
                    className="mt-1 w-full rounded border border-slate-300 px-3 py-2 text-sm focus:border-brand-500 focus:outline-none focus:ring-1 focus:ring-brand-500"
                  />
                </label>
                <label className="block">
                  <span className="text-sm text-slate-600">Type it again</span>
                  <input
                    type="password"
                    autoComplete="new-password"
                    required
                    value={pw2}
                    onChange={(e) => setPw2(e.target.value)}
                    className="mt-1 w-full rounded border border-slate-300 px-3 py-2 text-sm focus:border-brand-500 focus:outline-none focus:ring-1 focus:ring-brand-500"
                  />
                </label>
                <p className="text-xs text-slate-500">
                  At least 8 characters. You will be signed out and asked to sign in with the
                  new one.
                </p>
                {error && <p className="text-sm text-red-600">{error}</p>}
                <button
                  type="submit"
                  disabled={busy}
                  className="w-full rounded bg-brand-600 px-3 py-2 text-sm font-medium text-white hover:bg-brand-700 disabled:opacity-60"
                >
                  {busy ? 'Saving…' : 'Change password'}
                </button>
                <button
                  type="button"
                  onClick={() => navigate(home)}
                  className="w-full rounded border border-slate-300 px-3 py-2 text-sm hover:bg-slate-50"
                >
                  Cancel
                </button>
              </form>
            </>
          )}
        </div>

        {!done && (
          <section aria-labelledby="account-head" className="rounded-lg bg-white p-6 shadow">
            <h2 id="account-head" className="text-base font-semibold text-slate-800">Your account</h2>
            <a
              href={privacyUrl}
              target="_blank"
              rel="noopener"
              className="mt-2 inline-block text-sm font-medium text-brand-700 hover:underline"
            >
              Privacy policy
            </a>

            <h3 className="mt-5 text-sm font-semibold text-slate-800">Delete my account</h3>
            <p className="mt-1 text-sm text-slate-600">
              Your school gave you this login. To have it deleted, ask your school office, or ask
              us below. We check with your school, then delete it within 30 days and tell you.
            </p>
            <p className="mt-2 text-sm text-slate-600">
              A login that has never recorded anything is deleted completely. One that has, such as
              a fee taken or a register marked, is switched off for good instead, and its name stays
              on those records. The school keeps its own records of pupils, fees, attendance and
              marks.
            </p>
            <a
              href={deletionRequestHref(email, knownSchool)}
              className="mt-4 block w-full rounded border border-slate-300 px-3 py-2 text-center text-sm font-medium text-slate-800 hover:bg-slate-50"
            >
              Ask for my account to be deleted
            </a>
            <p className="mt-2 text-xs text-slate-500">
              This opens an email to {supportEmail} with your login filled in. If no email app opens,
              write to that address from any email.{' '}
              <a href={deleteAccountUrl} target="_blank" rel="noopener" className="text-brand-700 hover:underline">
                How deleting an account works
              </a>
            </p>
          </section>
        )}

        <p className="px-1 text-center text-xs text-slate-500">
          {aboutThisApp({ version: APP_VERSION, build: APP_BUILD, platform: platform(), compat })}
        </p>
      </div>
    </div>
  )
}
