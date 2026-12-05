// One line on the Account page that says exactly which app this is: the
// version, which of the three apps (website, Android, Windows), the build,
// and which database it is talking to. When a school rings with "it does not
// work on my phone", this is what to ask them to read out: the error reports
// carry the same facts (lib/errorReport.ts), so the two can be matched.
import type { Compat } from './serverInfo'
import type { Platform } from '@/offline/server'

const APP: Record<Platform, string> = {
  web: 'website',
  android: 'Android app',
  windows: 'Windows program',
}

export function aboutThisApp(o: { version: string; build: string; platform: Platform; compat: Compat }): string {
  const parts = [`Version ${o.version}`, APP[o.platform], `build ${o.build}`]
  if (o.compat.kind === 'ok') parts.push(`database ${o.compat.info.schema}`)
  else if (o.compat.kind === 'database_behind') parts.push('database update unfinished')
  else if (o.compat.kind === 'app_too_old') parts.push('this version is out of date')
  return parts.join(' · ')
}
