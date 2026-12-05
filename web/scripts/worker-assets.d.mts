// Types for worker-assets.mjs, so its tests are typechecked like the rest.
export const MARKER: string
export function workerAssets(fileNames: readonly string[]): string[]
export function fillWorkerAssets(source: string, files: readonly string[]): string
export function readWorkerAssets(source: string): string[] | null
