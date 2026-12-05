import { useState } from 'react'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { platformAppErrors, resolveAppError, type AppError } from '@/lib/platform'
import { fmtDateTime } from '@/lib/format'

/**
 * What broke on schools' screens, as the app itself reported it (0159).
 *
 * WHY THIS PANEL EXISTS
 *
 * Before it, an error on a phone or in a browser was seen by the one person it
 * happened to, who usually closed the message and carried on. The vendor heard
 * of it only if somebody rang, and then without the one line that says what
 * went wrong. Google Play reports a native crash of the Android app, but the
 * app is a web page inside that app, so none of its errors ever reached Play.
 *
 * WHAT A ROW IS
 *
 * One error, from one build, at one school, with a count. The same broken
 * screen opened a thousand times is one row reading 1,000. Nothing a person
 * typed is in it (lib/errorReport.ts says what is sent, and the database takes
 * out anything shaped like an email address, a phone or CNIC number or a login
 * token again on arrival).
 *
 * "MARK FIXED"
 *
 * Closes the same error from the same build at every school, since it is one
 * bug wherever it happened. Press it when the fix has shipped. That build is
 * still on somebody's phone until they update, so a repeat from it keeps
 * counting under the closed row; the same error from a NEW build opens a new
 * row, which is exactly the regression worth seeing.
 *
 * The tab appears only while something is open, the rule every queue in this
 * console follows: a permanently empty tab teaches people to stop reading the
 * nav.
 */
export function AppErrors() {
  const qc = useQueryClient()
  const [showFixed, setShowFixed] = useState(false)
  const q = useQuery({
    queryKey: ['appErrors', showFixed],
    queryFn: () => platformAppErrors(showFixed),
    retry: false,
  })

  const rows = q.data ?? []
  const open = rows.filter((r) => !r.resolved_at).length

  if (q.isLoading) return <p className="text-sm text-slate-500">Checking…</p>
  if (q.error) {
    return (
      <p className="rounded border border-rose-200 bg-rose-50 p-3 text-sm text-rose-800">
        {(q.error as Error).message}
      </p>
    )
  }

  return (
    <div className="space-y-3">
      <div className="rounded-lg border border-slate-200 bg-white p-3">
        <h2 className="text-sm font-semibold text-slate-800">Errors in the app</h2>
        <p className="mt-1 text-sm text-slate-600">
          What broke on a school's screen, sent by the app itself on the web,
          Android and Windows. One line per error per build, with how many times
          it happened. Nothing anybody typed is in these: no names, no amounts,
          no form contents.
        </p>
        <p className="mt-2 text-sm text-slate-600">
          Mark one fixed once the fix has shipped. It closes that error from that
          build at every school. If it comes back from a newer build, it opens
          again as a new line.
        </p>
        <label className="mt-2 flex items-center gap-2 text-sm text-slate-600">
          <input type="checkbox" checked={showFixed} onChange={(e) => setShowFixed(e.target.checked)} />
          Show the ones marked fixed as well
        </label>
        {open === 0 && (
          <p className="mt-2 rounded bg-emerald-50 px-2 py-1.5 text-sm text-emerald-800">
            Nothing open. No error has been reported since the last ones were
            marked fixed.
          </p>
        )}
      </div>

      {rows.length > 0 && (
        <div className="overflow-x-auto rounded-lg border border-slate-200 bg-white">
          <table className="w-full text-sm">
            <thead className="border-b border-slate-200 bg-slate-50 text-left text-xs uppercase tracking-wide text-slate-500">
              <tr>
                <th className="px-3 py-2 font-medium">What broke</th>
                <th className="px-3 py-2 font-medium">Where</th>
                <th className="px-3 py-2 font-medium">How often</th>
                <th className="px-3 py-2" />
              </tr>
            </thead>
            <tbody>
              {rows.map((r) => (
                <Row key={r.id} row={r}
                  onDone={() => void qc.invalidateQueries({ queryKey: ['appErrors'] })} />
              ))}
            </tbody>
          </table>
        </div>
      )}
      {rows.length >= 300 && (
        <p className="text-xs text-slate-500">
          Showing the newest 300. Mark the fixed ones to see older ones.
        </p>
      )}
    </div>
  )
}

/** What kind of failure, in the operator's words. */
export const KIND_LABEL: Record<AppError['kind'], string> = {
  crash: 'A screen could not open',
  error: 'Error',
  rejection: 'Failure nothing caught',
  sync: 'Offline work',
}

const PLATFORM_LABEL: Record<AppError['platform'], string> = {
  web: 'Web', android: 'Android', windows: 'Windows',
}

function Row({ row, onDone }: { row: AppError; onDone: () => void }) {
  const fix = useMutation({
    mutationFn: () => resolveAppError(row.id),
    onSuccess: onDone,
  })
  const fixed = !!row.resolved_at

  return (
    <tr className={`border-b border-slate-100 last:border-0 align-top ${fixed ? 'text-slate-400' : ''}`}>
      <td className="max-w-md px-3 py-2">
        <p className="text-xs font-medium uppercase tracking-wide text-slate-500">{KIND_LABEL[row.kind]}</p>
        <p className={`mt-0.5 break-words font-mono text-xs ${fixed ? '' : 'text-slate-800'}`}>{row.message}</p>
        {row.route && <p className="mt-1 text-xs text-slate-500">On {row.route}</p>}
        {(row.stack || row.user_agent) && (
          <details className="mt-1">
            <summary className="cursor-pointer text-xs text-brand-700">Details</summary>
            {row.stack && (
              <pre className="mt-1 max-h-60 overflow-auto whitespace-pre-wrap break-words rounded bg-slate-50 p-2 text-[11px] text-slate-700">{row.stack}</pre>
            )}
            {row.user_agent && <p className="mt-1 break-words text-[11px] text-slate-500">{row.user_agent}</p>}
          </details>
        )}
      </td>
      <td className="px-3 py-2 text-slate-700">
        <p>{row.school_name ?? (row.role === 'operator' ? 'The operator (no school)' : 'A login with no school')}</p>
        {row.role && row.role !== 'operator' && <p className="text-xs text-slate-500">{row.role.replace(/_/g, ' ')}</p>}
        <p className="mt-1 text-xs text-slate-500">
          {PLATFORM_LABEL[row.platform]}, version {row.app_version}
          <span className="font-mono"> ({row.build})</span>
        </p>
      </td>
      <td className="px-3 py-2 text-slate-600">
        <p className="font-medium tabular-nums">
          {row.occurrences.toLocaleString('en-PK')} {row.occurrences === 1 ? 'time' : 'times'}
        </p>
        <p className="text-xs text-slate-500">Last {fmtDateTime(row.last_seen)}</p>
        {row.occurrences > 1 && <p className="text-xs text-slate-500">First {fmtDateTime(row.first_seen)}</p>}
      </td>
      <td className="px-3 py-2 text-right">
        {fixed ? (
          <span className="text-xs">Marked fixed {fmtDateTime(row.resolved_at)}</span>
        ) : (
          <button
            onClick={() => fix.mutate()}
            disabled={fix.isPending}
            className="whitespace-nowrap rounded bg-brand-600 px-3 py-1.5 text-xs font-medium text-white hover:bg-brand-700 disabled:opacity-60"
          >
            {fix.isPending ? 'Marking…' : 'Mark fixed'}
          </button>
        )}
        {fix.error && (
          <p className="mt-1 text-xs text-rose-700">{(fix.error as Error).message}</p>
        )}
      </td>
    </tr>
  )
}
