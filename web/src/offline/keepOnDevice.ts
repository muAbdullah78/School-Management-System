// ASK THE BROWSER TO KEEP THIS DEVICE'S UNSENT WORK.
//
// Work saved without a connection (a fee taken, a register marked, a pupil
// admitted) is in this browser's storage and nowhere else until it is sent. A
// browser treats a website's storage as "best effort": when the disk runs low
// it may delete a site's storage whole, unsent work included, and say nothing.
// navigator.storage.persist() asks for this site's storage to be kept until
// the person clears it themselves.
//
// ASKED THE FIRST TIME WORK IS SAVED in a page's life, because that is when it
// matters and when the question makes sense. Chrome and Edge decide by
// themselves (a site that is installed or used every day is kept) and ask
// nobody. Firefox asks the person, and "keep this site's data?" is a fair
// question while they are saving work offline. A "no" leaves everything as it
// was, so asking can only help.
//
// NOT INSIDE THE ANDROID APP, whose storage belongs to the app and is not a
// website's to lose.
import { isNativeApp } from '@/native/native'

let asked = false

export function keepWorkOnDevice(
  nav: Pick<Navigator, 'storage'> | undefined = typeof navigator === 'undefined' ? undefined : navigator,
  native: () => boolean = isNativeApp,
): void {
  if (asked) return
  asked = true
  if (native()) return
  const storage = nav?.storage as Partial<StorageManager> | undefined
  if (!storage || typeof storage.persist !== 'function') return
  const persist = storage.persist.bind(storage)
  const persisted = typeof storage.persisted === 'function' ? storage.persisted.bind(storage) : null
  void (async () => {
    try {
      if (persisted && (await persisted())) return
      await persist()
    } catch {
      /* a refusal changes nothing */
    }
  })()
}

/** For tests: forget that the question was asked. */
export function forgetKeepWorkOnDevice(): void {
  asked = false
}
