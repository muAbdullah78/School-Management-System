/// <reference types="vite/client" />

interface ImportMetaEnv {
  readonly VITE_SUPABASE_URL?: string
  readonly VITE_SUPABASE_ANON_KEY?: string
  readonly VITE_SCHOOL_NAME?: string
  readonly VITE_SITE_URL?: string
  readonly VITE_APP_URL?: string
  readonly VITE_SUPPORT_EMAIL?: string
  /** Put in by vite.config.ts: web/package.json "version". */
  readonly VITE_APP_VERSION?: string
  /** Put in by vite.config.ts: the commit the build came from, or "dev". */
  readonly VITE_APP_BUILD?: string
}

interface ImportMeta {
  readonly env: ImportMetaEnv
}
