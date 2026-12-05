// Types for check-live-schema.mjs, so its tests are typechecked like the rest.
export type GateMode = 'check' | 'skip' | 'off'
export function gateMode(env: Record<string, string | undefined>): GateMode
export function readSchemaBundles(text: string): { required: number; bundles: [string, number, number][] }
export function readAppVersion(text: string): string
export function compareVersions(a: string, b: string): number
export type DbAnswer = { status: number; body: unknown } | { error: string }
export function decide(
  answer: DbAnswer,
  opts: { required: number; bundles: readonly (readonly [string, number, number])[]; appVersion: string },
): { ok: boolean; message: string }
export function askDatabase(url: string, key: string, fetchFn?: typeof fetch, tries?: number, delayMs?: number): Promise<DbAnswer>
