/**
 * Deployment configuration, read from Vite env vars.
 *
 * There is ONE Supabase project for every school, so these values are the same
 * in every build. A school is identified by who logs in, not by which build it
 * runs. `schoolNameFallback` is only a placeholder shown before the signed-in
 * school's own settings row loads.
 */

import { isNativeApp } from '@/native/native'

export const config = {
  supabaseUrl: import.meta.env.VITE_SUPABASE_URL as string | undefined,
  supabaseAnonKey: import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined,
  /** Fallback school name until the School Settings row is filled in-app. */
  schoolNameFallback: (import.meta.env.VITE_SCHOOL_NAME as string | undefined) ?? 'Your School',
  /**
   * The marketing site. The auth screens are the only place in the app that
   * needs it, and until now they had NO route back out: somebody who reached
   * /login by mistake was stuck on it. The default is the live domain,
   * which is also what the site's canonical tag, robots.txt and sitemap now
   * name. Override it with VITE_SITE_URL if the site ever moves.
   */
  // `||`, not `??`: web/.env.example ships `VITE_SITE_URL=` blank and says blank
  // means the live domain, and Vite reads a blank line as '' rather than as
  // missing. With `??` a build from that file linked to '' instead.
  siteUrl: (import.meta.env.VITE_SITE_URL as string | undefined) || 'https://theschoolmanager.site',
}

const siteBase = config.siteUrl.replace(/\/+$/, '')

/**
 * THE PRIVACY POLICY AND THE ACCOUNT DELETION PAGE, both on the website.
 *
 * Google Play requires the privacy policy to be reachable from inside the app as
 * well as from the store listing, and an app with logins to offer a way to ask
 * for an account to be deleted, both in the app and on a public web page. The
 * sign-in screens link the policy; the Account page links both.
 */
export const privacyUrl = `${siteBase}/privacy`
export const deleteAccountUrl = `${siteBase}/delete-account`

/**
 * Where a request to delete an account goes. The same address as the website's
 * contact page and the store listing. Override with VITE_SUPPORT_EMAIL.
 */
export const supportEmail =
  (import.meta.env.VITE_SUPPORT_EMAIL as string | undefined) || 'muabdullah9987@gmail.com'

/**
 * A mailto: link that opens the person's email app with the request written
 * out: the login it is for and the school, so the request can be checked with
 * the school before anything is removed. Inside the Android app the WebView
 * hands mailto: to Android, which opens Gmail or whichever email app is set.
 */
export function deletionRequestHref(login: string, school: string | null | undefined): string {
  const body = [
    'Please delete my account in The School Manager.',
    '',
    `The email I sign in with: ${login || '(please fill in)'}`,
    `My school: ${(school && school.trim()) || '(please fill in)'}`,
    '',
    'I understand that the school keeps its own records of fees, attendance and marks.',
  ].join('\n')
  return `mailto:${supportEmail}?subject=${encodeURIComponent('Delete my account')}&body=${encodeURIComponent(body)}`
}

/**
 * The handbook, which ships with the marketing site rather than with the app.
 *
 * It was written, generated from the software's own screens, and then linked
 * from nowhere: not the website, not the app. A manual a school cannot reach is
 * a manual nobody reads, and "is there a manual?" is asked in the first meeting
 * every time. Derived from siteUrl so a school that moves its site does not end
 * up with a Help link pointing at somebody else's domain.
 */
export const guideUrl = `${config.siteUrl.replace(/\/+$/, '')}/guide.html`

/**
 * The app's page on Google Play, where a phone takes an update. The package
 * name is fixed for ever once uploaded; mobile/check-versions.mjs checks this
 * line names the same one as the Android project.
 */
export const playStoreUrl = 'https://play.google.com/store/apps/details?id=site.theschoolmanager.app'

/** True only when the app has been pointed at a Supabase project. */
export const isConfigured = Boolean(config.supabaseUrl && config.supabaseAnonKey)

/**
 * WHERE THE WEB APP LIVES, for links that leave this device: the parents' door,
 * the password reset email, the staff check-in poster.
 *
 * In a browser that is simply the page's own origin. Inside the Android app the
 * page is served from https://localhost, which is no address to send a parent or
 * to print on a poster, so the app names the public one instead. Override it
 * with VITE_APP_URL if the app ever moves.
 */
export const publicAppUrl =
  // `||` for the same reason as siteUrl: blank in web/.env.example means the
  // default. With `??` an app built from that file printed '/parents' as the
  // parents' link and sent password reset emails to a link that went nowhere.
  (import.meta.env.VITE_APP_URL as string | undefined) || 'https://app.theschoolmanager.site'

export function appOrigin(): string {
  if (typeof window === 'undefined') return ''
  return (isNativeApp() ? publicAppUrl : window.location.origin).replace(/\/+$/, '')
}

/**
 * THE VENDOR'S BRAND, which is not the same thing as the title inside a school.
 *
 * Decision 1 in docs/09-DECISIONS-LOCKED.md says the title a signed-in school
 * sees is "{School Name} Manager", so a principal opens the software and reads
 * their own school's name. That is deliberate and appTitle below still does it.
 *
 * But there are places where the name of the BUSINESS is what belongs: the
 * marketing site, the browser tab, the desktop program in the Start menu, the
 * handbook, the sign-in screens where no school is known yet, and the small
 * line under the school's name in the sidebar. Those used to read "School
 * Manager" while the domain reads theschoolmanager.site, so search results, the
 * logo and the address all said something slightly different and none of them
 * reinforced the others.
 *
 * One constant, so the two names can never drift apart again.
 */
export const PRODUCT_NAME = 'The School Manager'

/**
 * The title a SIGNED-IN school sees, e.g. "City Public School Manager".
 *
 * Per-school by design, not by accident. See PRODUCT_NAME above for the vendor
 * brand, and use that anywhere no particular school is known.
 */
export function appTitle(schoolName?: string | null): string {
  const name = (schoolName && schoolName.trim()) || config.schoolNameFallback
  return `${name} Manager`
}
