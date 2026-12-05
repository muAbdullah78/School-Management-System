// @vitest-environment jsdom
/**
 * The operator's "App errors" tab (0159): what the app reported from schools'
 * screens, and "Mark fixed".
 *
 * Every call is asserted with its arguments, because a payload key nobody
 * reads is dropped without a sound.
 */
import { afterEach, describe, expect, it, vi } from 'vitest'
import { createElement } from 'react'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { QueryClient, QueryClientProvider } from '@tanstack/react-query'
import { fakeSupabase, type FakeOptions } from './fakeSupabase'
import type { AppError } from '@/lib/platform'
import { AppErrors } from '@/pages/platform/AppErrors'

const current: { opts: FakeOptions } = { opts: {} }
vi.mock('@/lib/config', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/lib/config')>()),
  isConfigured: true,
}))
vi.mock('@/lib/supabase', () => ({
  get supabase() { return fakeSupabase(current.opts) },
  isConfigured: true,
  requireSupabase: () => fakeSupabase(current.opts),
}))

afterEach(() => cleanup())

const row = (over: Partial<AppError> = {}): AppError => ({
  id: 7, fingerprint: 'f1', kind: 'crash', platform: 'android', app_version: '1.0.2', build: 'a1b2c3d4e5f6',
  message: "Cannot read properties of undefined (reading 'amount')",
  stack: 'TypeError: Cannot read properties of undefined\n    at FeeScreen (index.js:1:2)',
  route: '/fees/:id', school_id: 's1', school_name: 'Bright Future School', role: 'accountant',
  user_agent: 'Mozilla/5.0 (Linux; Android 14)', occurrences: 12,
  first_seen: '2026-12-01T05:00:00Z', last_seen: '2026-12-04T09:30:00Z', resolved_at: null,
  ...over,
})

function mount(rows: AppError[]) {
  const calls: { name: string; args: Record<string, unknown> }[] = []
  current.opts = { rpc: { fn_platform_app_errors: rows, fn_platform_resolve_app_error: 3 }, calls }
  const qc = new QueryClient({ defaultOptions: { queries: { retry: false } } })
  render(createElement(QueryClientProvider, { client: qc }, createElement(AppErrors)))
  return calls
}

describe('the App errors tab', () => {
  it('shows what broke, where, in which build, and how often', async () => {
    const calls = mount([row()])
    expect(await screen.findByText("Cannot read properties of undefined (reading 'amount')")).toBeTruthy()
    expect(screen.getByText('A screen could not open')).toBeTruthy()
    expect(screen.getByText('Bright Future School')).toBeTruthy()
    expect(screen.getByText('accountant')).toBeTruthy()
    expect(screen.getByText(/Android, version 1\.0\.2/)).toBeTruthy()
    expect(screen.getByText(/a1b2c3d4e5f6/)).toBeTruthy()
    expect(screen.getByText('12 times')).toBeTruthy()
    expect(screen.getByText('On /fees/:id')).toBeTruthy()
    expect(calls).toContainEqual({ name: 'fn_platform_app_errors', args: { p_include_resolved: false } })
  })

  it('marks an error fixed by its id, and asks again', async () => {
    const calls = mount([row()])
    fireEvent.click(await screen.findByRole('button', { name: 'Mark fixed' }))
    await waitFor(() =>
      expect(calls).toContainEqual({ name: 'fn_platform_resolve_app_error', args: { p_error_id: 7 } }))
    await waitFor(() =>
      expect(calls.filter((c) => c.name === 'fn_platform_app_errors').length).toBeGreaterThan(1))
  })

  it('says so when nothing is open', async () => {
    mount([])
    expect(await screen.findByText(/Nothing open/)).toBeTruthy()
    expect(screen.queryByRole('table')).toBeNull()
  })

  it('shows the fixed ones only when asked, and does not offer to fix them again', async () => {
    const calls = mount([row({ id: 9, resolved_at: '2026-12-03T10:00:00Z' })])
    fireEvent.click(await screen.findByLabelText(/Show the ones marked fixed/))
    await waitFor(() =>
      expect(calls).toContainEqual({ name: 'fn_platform_app_errors', args: { p_include_resolved: true } }))
    expect(await screen.findByText(/Marked fixed/)).toBeTruthy()
    expect(screen.queryByRole('button', { name: 'Mark fixed' })).toBeNull()
  })

  it('names the operator and a login with no school, which have no school name', async () => {
    mount([
      row({ id: 1, school_id: null, school_name: null, role: 'operator', message: 'one' }),
      row({ id: 2, school_id: null, school_name: null, role: null, message: 'two' }),
    ])
    expect(await screen.findByText('The operator (no school)')).toBeTruthy()
    expect(screen.getByText('A login with no school')).toBeTruthy()
  })
})
