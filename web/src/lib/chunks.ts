// When a part of the app could not be fetched.
//
// The app is split into parts (src/screens.ts): the sign-in page and the shell
// arrive first, and each screen's code when it is first opened, or sooner,
// fetched in the background once the app is idle. A part fails to arrive for
// two reasons only, and they want different answers:
//
//   * A NEW VERSION WAS DEPLOYED since this page loaded. Every file name holds
//     a fingerprint of its contents, so the old page asks for names that no
//     longer exist, and the server answers with the sign-in page instead of
//     the script. Reloading fetches the new page and its new parts, and that
//     is the whole fix. Browsers remember a failed import for the life of the
//     page, so nothing short of a reload can fetch it again.
//   * THERE IS NO CONNECTION and this part was never fetched on this device.
//     A reload would only fail the same way; the person is told to connect.
//
// A reload is done at most once a minute, so a part that is genuinely broken
// cannot put the page into a reload loop: the second failure reaches the
// screen's error boundary, which says what happened.

/** What browsers say when a script part could not be fetched or run as one. */
export const CHUNK_ERROR =
  /dynamically imported module|importing a module script failed|error loading dynamically imported module|unable to preload css|chunkloaderror|loading chunk [\w-]+ failed/i

export function isChunkLoadError(e: unknown): boolean {
  const m = (e as { message?: unknown } | null)?.message
  return typeof m === 'string' && CHUNK_ERROR.test(m)
}

const RELOADED_AT = 'sm_chunk_reload_at'
const ONCE_PER_MS = 60_000

/**
 * Reload to pick up the new version, unless that was already tried in the last
 * minute. True when a reload has been started.
 */
export function reloadForNewVersion(now = Date.now(), reload = () => location.reload()): boolean {
  try {
    const last = Number(sessionStorage.getItem(RELOADED_AT) ?? 0)
    if (now - last < ONCE_PER_MS) return false
    sessionStorage.setItem(RELOADED_AT, String(now))
  } catch {
    // No sessionStorage (private mode): reloading without a guard could loop.
    return false
  }
  reload()
  return true
}
