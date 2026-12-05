/**
 * web/.env.example ships VITE_SITE_URL, VITE_APP_URL and VITE_SUPPORT_EMAIL
 * blank and says blank means the default. Vite reads a blank line as '', and
 * with `??` an app built from that file printed '/parents' as the parents' link
 * and sent password reset emails to a link that went nowhere.
 */
import { afterEach, describe, expect, it, vi } from 'vitest'

afterEach(() => { vi.unstubAllEnvs(); vi.resetModules() })

async function fresh() {
  vi.resetModules()
  return import('./config')
}

describe('addresses left blank in .env mean the defaults', () => {
  it('blank values fall back to the live addresses', async () => {
    vi.stubEnv('VITE_SITE_URL', '')
    vi.stubEnv('VITE_APP_URL', '')
    vi.stubEnv('VITE_SUPPORT_EMAIL', '')
    const c = await fresh()
    expect(c.config.siteUrl).toBe('https://theschoolmanager.site')
    expect(c.publicAppUrl).toBe('https://app.theschoolmanager.site')
    expect(c.privacyUrl).toBe('https://theschoolmanager.site/privacy')
    expect(c.deleteAccountUrl).toBe('https://theschoolmanager.site/delete-account')
    expect(c.supportEmail).toMatch(/^[^@\s]+@[^@\s]+\.[a-z]+$/)
  })

  it('a value that is set wins, and a trailing slash is dropped', async () => {
    vi.stubEnv('VITE_SITE_URL', 'https://example.pk/')
    vi.stubEnv('VITE_SUPPORT_EMAIL', 'help@example.pk')
    const c = await fresh()
    expect(c.privacyUrl).toBe('https://example.pk/privacy')
    expect(c.supportEmail).toBe('help@example.pk')
  })
})

describe('the deletion request email', () => {
  it('names the login and the school, encoded so an & or a space survives', async () => {
    const c = await fresh()
    const href = c.deletionRequestHref('ali@school.pk', 'Al-Huda School & College')
    expect(href.startsWith(`mailto:${c.supportEmail}?subject=Delete%20my%20account&body=`)).toBe(true)
    const body = decodeURIComponent(href.split('body=')[1])
    expect(body).toContain('The email I sign in with: ali@school.pk')
    expect(body).toContain('My school: Al-Huda School & College')
  })

  it('asks for what it does not know rather than guessing', async () => {
    const c = await fresh()
    const body = decodeURIComponent(c.deletionRequestHref('', null).split('body=')[1])
    expect(body).toContain('The email I sign in with: (please fill in)')
    expect(body).toContain('My school: (please fill in)')
  })
})
