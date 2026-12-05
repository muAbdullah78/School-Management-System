/**
 * Platform administration. The product owner's view across all schools.
 *
 * Everything here calls SECURITY DEFINER functions that check
 * `is_platform_admin()` themselves, so the browser never needs (and never has)
 * the service_role key. The one exception is creating a school's owner LOGIN,
 * which requires minting an auth user and therefore an Edge Function.
 */
import { requireSupabase } from './supabase'
import { isMissingFunction } from './notInstalled'
import type { RaisedInvoice, SubscriptionView, Term } from './subscription'

/** 0155 removed the hidden 10% margin: a roll is within its limit or over it. */
export type LimitState = 'ok' | 'over'

export interface PlatformSchool {
  school_id: string
  school_name: string
  city: string | null
  contact_name: string | null
  contact_phone: string | null
  plan_code: string
  status: 'trialing' | 'active' | 'grace' | 'locked' | 'cancelled'
  expires_on: string | null
  days_left: number | null
  student_count: number
  student_limit: number | null
  limit_state: LimitState
  suggested_plan: string
  needs_upgrade: boolean
  /** Everything ever invoiced to this school minus everything it ever paid.
   *  This is the column that makes an expiry date and a debt two different
   *  things: before it existed, a school that renewed on trust and never paid
   *  looked identical to one that paid in full. */
  outstanding: number
  last_paid_on: string | null
  /** `status` reads 'locked' for a suspended school AND for an expired one.
   *  These two are what tell them apart, which is why 0079 did not add an enum
   *  value it could not add inside a transaction anyway. */
  suspended: boolean
  suspend_reason: string | null
  archived: boolean
  // ---- 0155, from fn_platform_school_billing_states, merged by school ----
  /** Enterprise with no price agreed: it locks the day its trial ends. */
  needs_price?: boolean
  /** The last day covered by invoices paid in full. */
  paid_through?: string | null
  trial_ends_on?: string | null
  in_trial?: boolean
  /** Money paid in and not yet against any invoice. */
  credit?: number
  /** When extra room we granted ends, while it runs. */
  extra_until?: string | null
}

/** What fn_platform_school_billing_states says about one school. */
interface SchoolBillingState {
  school_id: string
  needs_price: boolean
  trial_ends_on: string | null
  paid_through: string | null
  in_trial: boolean
  credit: number
  extra_until: string | null
}

export interface LedgerEntry {
  /** The invoice or the payment row itself, so a line can be opened. Before
   *  0077 a ledger line could not be pointed at: "the Rs 38,000 one" was the
   *  only way to refer to it, and two renewals of the same plan in a year made
   *  that ambiguous. */
  entry_id: string
  entry_date: string
  kind: 'invoice' | 'credit_note' | 'payment'
  /** Null on a payment: only documents carry a number. */
  doc_no: string | null
  description: string
  /** Signed: negative for a credit note, zero for a voided document. */
  charged: number | null
  /** Cash plus any tax the school withheld and paid to the FBR in our name. */
  paid: number | null
  voided: boolean
  /** 0155, from fn_platform_invoice_states: what the invoice was for. */
  purpose?: 'term' | 'plan_change' | null
  /** 0155: still owed on it; under one rupee counts as nothing. */
  owed?: number | null
  note: string | null
  reference: string | null
}

export interface PlatformRevenue {
  from: string
  to: string
  invoiced: number
  collected: number
  /** List price minus what was actually charged, over the period. A figure
   *  nothing could produce before: discounts left no trace. */
  discounted: number
  /** Credit notes raised in the period. NOT a discount. A refund and a
   *  discount are different facts and 0077 keeps them apart. */
  credited: number
  /** Invoices cancelled in the period. Reported rather than silently dropped: a
   *  month where three invoices were voided is a month to look at. */
  voided: number
  net_invoiced: number
  /** Money that actually reached the bank: collected minus withheld tax. */
  cash_received: number
  /** Income tax the schools deducted at source and paid on our behalf. It is
   *  settled, but it is not cash. */
  tax_withheld: number
  /** Withheld tax with no CPR on record yet. Each rupee here is a deduction we
   *  cannot claim until the certificate arrives. */
  tax_certificates_awaited: number
  /** Everything ever invoiced minus everything ever paid. Not period-scoped: a
   *  receivable does not belong to the month it was raised in. */
  outstanding_total: number
  by_plan: { plan_code: string; invoices: number; amount: number }[]
  schools_owing: { school_id: string; school_name: string; outstanding: number }[]
}

export interface Plan {
  code: string
  name: string
  student_limit: number | null
  price_monthly: number
  price_yearly: number
  sort_order: number
  active: boolean
}

/** True if the signed-in user is a platform admin. Safe to call for anyone. */
export async function amPlatformAdmin(): Promise<boolean> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('is_platform_admin')
  if (error) return false
  return Boolean(data)
}

/**
 * Every school, with what 0155 knows about its subscription merged in.
 *
 * fn_platform_schools returns a fixed set of columns that an older bundle
 * pasted again would expect, so the newer facts (no price agreed, paid through,
 * credit) come from fn_platform_school_billing_states beside it and are joined
 * here by school. On a database without 0155 the second call does not exist
 * and the list reads exactly as it did.
 */
export async function listPlatformSchools(
  includeArchived = false,
): Promise<PlatformSchool[]> {
  const sb = requireSupabase()
  const [list, states] = await Promise.all([
    sb.rpc('fn_platform_schools', { p_include_archived: includeArchived }),
    sb.rpc('fn_platform_school_billing_states'),
  ])
  if (list.error) throw new Error(list.error.message)
  const rows = (list.data ?? []) as PlatformSchool[]
  if (states.error) {
    if (isMissingFunction(states.error)) return rows
    throw new Error(states.error.message)
  }
  const bySchool = new Map(
    ((states.data ?? []) as SchoolBillingState[]).map((x) => [x.school_id, x]))
  return rows.map((r) => {
    const x = bySchool.get(r.school_id)
    return x
      ? { ...r, needs_price: x.needs_price, paid_through: x.paid_through,
          trial_ends_on: x.trial_ends_on, in_trial: x.in_trial,
          credit: x.credit, extra_until: x.extra_until }
      : r
  })
}

export async function listPlans(): Promise<Plan[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.from('plans').select('*').eq('active', true).order('sort_order')
  if (error) throw new Error(error.message)
  return (data ?? []) as Plan[]
}

export interface ActivationResult {
  invoice_id: string
  doc_no: string | null
  amount: number
  /** What the term costs before any code (the 3-month or yearly saving taken). */
  list_amount: number
  term_price: number
  discount_code: string | null
  discount_amount: number
  /** True when a typed price replaced the code's: the code is used up on it. */
  overridden: boolean
  owed: number
  months: number
  period_start: string
  period_end: string
  due_on: string
  status: string
}

/**
 * RAISE THE NEXT TERM INVOICE. Priced by the same quote the school sees: the
 * plan's price (or the agreed Enterprise price) for the term, the school's
 * live code taken off. `amount` replaces that price and then needs a reason,
 * which is printed on the invoice; a typed price uses the school's code up so
 * it cannot come off again. Raising never opens the school: paying does.
 */
export async function raisePlatformInvoice(
  schoolId: string, opts: { months?: Term | null; amount?: number | null; reason?: string | null } = {},
): Promise<ActivationResult> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_raise_invoice', {
    p_school_id: schoolId, p_months: opts.months ?? null,
    p_amount: opts.amount ?? null, p_reason: opts.reason?.trim() || null,
  })
  if (error) throw new Error(error.message)
  return data as ActivationResult
}

/** What recording a payment did: where the money went and what it opened. */
export interface PaymentSettled {
  payment_id: string
  outstanding: number
  tax_withheld: number
  settled: number
  awaiting_certificate: boolean
  /** Rupees allocated to invoices by this payment. */
  allocated: number
  /** The next term invoice, raised because money was left over and nothing was open. */
  raised: ActivationResult | null
  not_raised_because: string | null
  /** Invoices voided because they lapsed unpaid and the school is starting again. */
  lapsed_voided: number
  /** Money paid in and not yet against any invoice. */
  credit: number
  status: string
  paid_through: string | null
}

/**
 * Record what a school paid us, and what it withheld.
 *
 * `taxWithheld` is not an optional nicety. Under section 153(1)(b) a Pakistani
 * buyer of services must deduct income tax at source, so a school invoiced
 * Rs 38,000 transfers Rs 34,960 and sends a CPR for the Rs 3,040 it paid to the
 * FBR on our behalf. Recording only the 34,960 leaves Rs 3,040 outstanding
 * forever and has the operator chasing a school for money it has already paid.
 */
export async function recordPlatformPayment(input: {
  schoolId: string; amount: number; paidOn?: string | null
  method?: string; reference?: string | null; invoiceId?: string | null; note?: string | null
  taxWithheld?: number | null; taxCertificate?: string | null
}): Promise<PaymentSettled> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_record_payment', {
    p_school_id: input.schoolId, p_amount: input.amount,
    p_paid_on: input.paidOn ?? null, p_method: input.method ?? 'bank',
    p_reference: input.reference ?? null, p_invoice_id: input.invoiceId ?? null,
    p_note: input.note ?? null,
    p_tax_withheld: input.taxWithheld ?? 0,
    p_tax_certificate: input.taxCertificate ?? null,
  })
  if (error) throw new Error(error.message)
  return data as PaymentSettled
}

/** The CPR usually arrives weeks after the transfer, so it can be attached later. */
export async function attachTaxCertificate(
  paymentId: string, certificate: string,
): Promise<void> {
  const sb = requireSupabase()
  const { error } = await sb.rpc('fn_platform_attach_tax_certificate', {
    p_payment_id: paymentId, p_certificate: certificate,
  })
  if (error) throw new Error(error.message)
}

/** One school's invoices and payments, interleaved, oldest first. */
/**
 * The statement, with each invoice's purpose and what is still owed on it.
 *
 * fn_platform_ledger's columns are fixed (0077), so fn_platform_invoice_states
 * (0155) sits beside it and is joined here by invoice. Without 0155 the second
 * call does not exist and the statement reads as it did.
 */
export async function platformLedger(schoolId: string): Promise<LedgerEntry[]> {
  const sb = requireSupabase()
  const [ledger, states] = await Promise.all([
    sb.rpc('fn_platform_ledger', { p_school_id: schoolId }),
    sb.rpc('fn_platform_invoice_states', { p_school_id: schoolId }),
  ])
  if (ledger.error) throw new Error(ledger.error.message)
  const rows = (ledger.data ?? []) as LedgerEntry[]
  if (states.error) {
    if (isMissingFunction(states.error)) return rows
    throw new Error(states.error.message)
  }
  const byInvoice = new Map(
    ((states.data ?? []) as Array<{ invoice_id: string; purpose: 'term' | 'plan_change'; owed: number }>)
      .map((x) => [x.invoice_id, x]))
  return rows.map((r) => {
    const x = r.kind === 'payment' ? undefined : byInvoice.get(r.entry_id)
    return x ? { ...r, purpose: x.purpose, owed: x.owed } : r
  })
}

/** What we invoiced and collected over a period, and who owes us. */
export async function platformRevenue(from: string, to: string): Promise<PlatformRevenue> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_revenue', { p_from: from, p_to: to })
  if (error) throw new Error(error.message)
  return data as PlatformRevenue
}

/** What one school owes right now. */
export async function platformOutstanding(schoolId: string): Promise<number> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_outstanding', { p_school_id: schoolId })
  if (error) throw new Error(error.message)
  return Number(data ?? 0)
}

// extendTrial is GONE, and its absence is the point. fn_extend_trial capped one
// call at 30 days and capped nothing else, so the console's "+14d trial" button
// was fourteen free days per press with no confirmation and no ceiling. A school
// that needs more time is activated on a plan instead, which is an invoice and a
// conversation. 0106 makes the database refuse the call outright, so nothing
// here can quietly bring it back by calling the RPC directly.

/**
 * How far has the production database actually got?
 *
 * Until 0069 nothing recorded it. Twice the answer had to be guessed from an
 * error message a school reported: once wrongly, and the repair built on that
 * guess failed on its own first statement. With fifty schools behind one
 * hand-pasted Postgres, "what is applied?" has to be a question with an answer.
 *
 * `gaps` is the one to read: a bundle is applied as ONE transaction, so a bundle
 * that dies halfway rolls back entirely and its migrations never arrive. That
 * leaves a hole in the middle of the sequence, and a human scrolling seventy
 * filenames does not see it. The list is capped at 25 with `gaps_total` holding
 * the real number, because one badly-named row can open a range of thousands.
 */
export interface SchemaState {
  applied_count: number
  latest: string | null
  latest_at: string | null
  gaps: string[]
  gaps_total: number
  bundles: { bundle: string; files: number; applied_at: string }[]
}

export async function platformSchemaState(): Promise<SchemaState> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_schema_state')
  if (error) throw new Error(error.message)
  return data as SchemaState
}

/**
 * Read-only support access into one school.
 *
 * The owner chose full permanent read over consented, time-boxed access: see
 * docs/SUPER-ADMIN-DESIGN.md §2.1 for the argument they overrode. What is fixed
 * is the read-only half: entering a school grants the reach of the `readonly`
 * observer role and nothing more, refused at the database rather than hidden in
 * this file. A UI check would be a suggestion.
 *
 * The reason is required by the database, not by this form. Every visit is
 * logged, and the SCHOOL can read that log under Settings → Support visits,
 * which is what turns permanent access into something to volunteer rather than
 * hope is never asked about.
 */
export interface OperatorSession {
  session_id: string
  school_id: string
  school_name: string
  reason: string
  started_at: string
  expires_at: string
  read_only: true
}

export async function operatorEnter(
  schoolId: string, reason: string, minutes = 60,
): Promise<OperatorSession> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_operator_enter', {
    p_school_id: schoolId, p_reason: reason, p_minutes: minutes,
  })
  if (error) throw new Error(error.message)
  return data as OperatorSession
}

export async function operatorLeave(): Promise<number> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_operator_leave')
  if (error) throw new Error(error.message)
  return Number(data ?? 0)
}

/** The caller's own active session, or null. Drives the banner. */
export async function operatorCurrent(): Promise<OperatorSession | null> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_operator_current')
  if (error) return null
  return (data ?? null) as OperatorSession | null
}

export interface OperatorAction {
  at: string
  actor_email: string | null
  action: string
  detail: Record<string, unknown>
  /**
   * Whether WE did this, or the school did.
   *
   * fn_delete_student, fn_delete_staff and fn_delete_login are granted to
   * `authenticated` and are called from the school's own screens, yet they log
   * into operator_actions - the table this reads, under a heading that used to
   * say "what we have done to this school". A principal deleting a duplicate
   * pupil record appeared in the vendor's audit feed as something the vendor
   * had done, with no actor beside it.
   *
   * Answered by 0109 from platform_admins, not from actor_email being null:
   * null there means EITHER a school clerk OR a cron action, and those are
   * different sentences.
   */
  by_operator: boolean
}

/** Everything that has happened to this school, ours and theirs, newest first. */
export interface PlanQuote {
  plan_code: string
  plan_name: string
  months: number
  amount: number
  list_amount: number
  saving: number
  per_month: number
  /** False for the custom plan, which is priced in a conversation, not at zero. */
  sold_at_list: boolean
  student_limit: number | null
}

/**
 * What a term costs, ASKED rather than calculated.
 *
 * This dialog used to do the arithmetic itself:
 *
 *     months >= 12 ? plan.price_yearly * (months / 12) : plan.price_monthly * months
 *
 * which is a copy of fn__plan_price's ladder, in TypeScript, in the browser.
 * The two agreed for as long as the ladder had two steps. 0111 added a third
 * (three months, about five percent off) and the copy would have quoted
 * Rs 6,000 for a quarter while the database charged Rs 5,700 - a disagreement
 * nothing in this repository could have caught, because each side is correct
 * about its own rule and neither knows the other exists.
 *
 * It also would not have known about the cap that stops eleven months costing
 * more than twelve.
 *
 * So the price now has exactly one home. This is one indexed lookup, cached by
 * React Query on the plan and the term, and it is the number that goes on the
 * invoice.
 */
export async function planQuote(planCode: string, months: number): Promise<PlanQuote> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_plan_quote', {
    p_plan_code: planCode, p_months: months,
  })
  if (error) throw new Error(error.message)
  return data as PlanQuote
}

export interface RenewalAttempt {
  school_id?: string
  school_name: string
  due_on?: string | null
  plan_code?: string
  term_months?: number
  amount: number | null
  outcome: 'would_invoice' | 'invoiced' | 'already_invoiced' | 'needs_decision'
         | 'trial_never_said_yes' | 'failed'
         /** 0155: a trial is listed, never invoiced by the run. */
         | 'trial_ending'
         /** 0155: an Enterprise school with no price agreed. */
         | 'needs_price'
  message: string | null
}

export interface RenewalRun {
  run_id: string
  dry_run: boolean
  as_at: string
  considered: number
  invoiced: number
  skipped: number
  failed: number
  note: string
  attempts: RenewalAttempt[]
}

/**
 * Raise the invoices for every school whose payment has fallen due.
 *
 * DRY RUN BY DEFAULT, and the parameter is required here on purpose: a caller
 * that has to type `false` has decided to bill people. A money-moving batch job
 * whose default is "go" is one somebody runs by accident while exploring, and
 * exploring is what a new operator does first.
 *
 * Safe to run twice. 0078's duplicate-invoice trigger refuses a second invoice
 * for the same period, and the runner records that as `already_invoiced` rather
 * than treating it as a failure.
 */
export async function runRenewals(dryRun: boolean): Promise<RenewalRun> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_run_renewals', {
    p_dry_run: dryRun, p_as_at: null,
  })
  if (error) throw new Error(error.message)
  return data as RenewalRun
}

export interface RenewalRunRecord {
  id: string
  started_at: string
  finished_at: string | null
  dry_run: boolean
  as_at: string
  considered: number
  invoiced: number
  skipped: number
  failed: number
  triggered_by_email: string | null
  attempts: Array<{ school_name: string; outcome: string; amount: number | null; message: string | null }>
}

/** What the last runs did, so "why was this school not billed" has an answer. */
export async function renewalRuns(limit = 20): Promise<RenewalRunRecord[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_renewal_runs', { p_limit: limit })
  if (error) throw new Error(error.message)
  return (data ?? []) as RenewalRunRecord[]
}

export interface SchoolPaymentMethod {
  school_id: string
  kind: 'card' | 'wallet' | 'manual'
  brand: string | null
  last4: string | null
  label: string | null
}

/**
 * How each school intends to pay, for the renewal worklist.
 *
 * READ FROM THE TABLE RATHER THAN ADDED TO fn_platform_due_soon, and that is
 * the whole reason this function exists separately. Adding an OUT column to
 * that function means DROP and CREATE, and 0078 lives in bundle 7, which is
 * frozen and already pasted into a live school. 0109 tried exactly that on a
 * different function and the cost was bundle 7 refusing to re-paste - which in
 * turn was the only thing restoring a write gate that bundle 6 rewrites. One
 * column is not worth reopening that.
 *
 * payment_methods carries an is_platform_admin() read policy, so this is a
 * plain scoped select. The gateway credential is in a different table with no
 * policies at all and cannot be reached from here.
 */
export async function schoolPaymentMethods(): Promise<SchoolPaymentMethod[]> {
  const sb = requireSupabase()
  const { data, error } = await sb
    .from('payment_methods')
    .select('school_id,kind,brand,last4,label')
    .eq('is_default', true)
    .eq('status', 'active')
  if (error) throw new Error(error.message)
  return (data ?? []) as SchoolPaymentMethod[]
}

export async function schoolActions(schoolId: string, limit = 100): Promise<OperatorAction[]> {
  const sb = requireSupabase()
  // fn_platform_school_activity, NOT fn_platform_school_actions. The by_operator
  // column needed a new OUT parameter, and `create or replace` cannot change a
  // return type - so altering the original would have made bundle 7 fail to
  // re-paste, which in turn stopped it restoring a write gate that bundle 6
  // wrongly rewrites. 0109 explains it; the old function is left exactly as it
  // was so that bundle stays re-pastable.
  const { data, error } = await sb.rpc('fn_platform_school_activity', {
    p_school_id: schoolId, p_limit: limit,
  })
  if (error) throw new Error(error.message)
  return (data ?? []) as OperatorAction[]
}

/** Plain English for one logged action, for a list a human reads down. */
export function describeAction(a: OperatorAction): string {
  const d = a.detail ?? {}
  const pkr = (v: unknown) => `Rs ${Number(v ?? 0).toLocaleString('en-PK')}`
  // THE THREE ACTIONS IN 0094 WERE NAMED WITH A DOT while every other action in
  // this schema is entity_verb with an underscore, so the fallback at the foot
  // of this switch - replace(/_/g, ' ') - left them exactly as stored and the
  // history feed printed the literal string "login.deleted" at the operator.
  // 0109 renamed them going forward; rows already written keep the old spelling
  // forever, because an audit table whose past is edited to look tidier is an
  // audit table nobody can rely on. So one case covers both spellings.
  switch (a.action.replace(/\./g, '_')) {
    case 'school_created':
      return `School added${d.city ? ` (${String(d.city)})` : ''}`
    case 'licence_changed': {
      const to = (d.to ?? {}) as Record<string, unknown>
      const from = (d.from ?? {}) as Record<string, unknown>
      const bits: string[] = []
      if (to.plan_code && to.plan_code !== from.plan_code) {
        bits.push(`plan ${from.plan_code ? `${String(from.plan_code)} → ` : ''}${String(to.plan_code)}`)
      }
      if (to.status && to.status !== from.status) bits.push(`status ${String(to.status)}`)
      if (to.period_end && to.period_end !== from.period_end) bits.push(`paid until ${String(to.period_end)}`)
      if (to.trial_ends_on && to.trial_ends_on !== from.trial_ends_on) bits.push(`trial until ${String(to.trial_ends_on)}`)
      // 0155 logs more of the row: the term, extra room and an agreed price.
      if (to.term_months && to.term_months !== from.term_months) bits.push(`pays every ${String(to.term_months)} month(s)`)
      if (to.extra_room !== from.extra_room) {
        bits.push(to.extra_room
          ? `extra room for ${String(to.extra_room)} pupils until ${String(to.extra_until ?? '?')}`
          : 'extra room ended')
      }
      if (to.agreed_monthly && to.agreed_monthly !== from.agreed_monthly) bits.push(`price ${pkr(to.agreed_monthly)} a month`)
      if (to.oldest_unpaid_due_on !== from.oldest_unpaid_due_on) {
        bits.push(to.oldest_unpaid_due_on ? `owing since ${String(to.oldest_unpaid_due_on)}` : 'nothing owed')
      }
      return `Licence changed: ${bits.length ? bits.join(', ') : 'no visible change'}`
    }
    // --- 0155: prices and plans are ours to move ---------------------------
    case 'price_agreed': {
      const after = (d.after ?? {}) as Record<string, unknown>
      const before = (d.before ?? {}) as Record<string, unknown>
      return `Price agreed: ${pkr(after.monthly)} a month`
        + (before.monthly ? ` (was ${pkr(before.monthly)})` : '')
        + (after.reason ? `: ${String(after.reason)}` : '')
    }
    case 'plan_changed':
      return `Moved from ${String(d.from ?? '?')} to ${String(d.to ?? '?')}`
        + (Number(d.charge ?? 0) > 0 ? `, charged ${pkr(d.charge)} for the rest of the period` : ', nothing charged')
        + (d.reason ? `: ${String(d.reason)}` : '')
    case 'student_limit_granted':
      return `Extra room for ${String(d.limit ?? '?')} pupils until ${String(d.until ?? '?')}`
        + (d.reason ? `: ${String(d.reason)}` : '')
    case 'student_limit_cleared':
      return 'Extra room taken back' + (d.reason ? `: ${String(d.reason)}` : '')
    case 'invoice_raised': {
      const disc = Number(d.discount ?? 0)
      // The discount is the figure worth surfacing: it is the one thing an
      // invoice row alone cannot explain six months later.
      return `Invoiced ${pkr(d.amount)} for ${String(d.months ?? '?')} month(s) on ${String(d.plan_code ?? '?')}`
        + (disc > 0 ? `: ${pkr(disc)} off list${d.note ? `: ${String(d.note)}` : ''}` : '')
    }
    case 'payment_recorded':
      return `Payment ${pkr(d.amount)} by ${String(d.method ?? 'bank')}`
        + (d.reference ? ` · ${String(d.reference)}` : '')
    case 'school_entered':
      return `Entered the school (read only): ${String(d.reason ?? 'no reason given')}`
    case 'school_left':
      return 'Left the school'
    // --- 0076-0078 ---------------------------------------------------------
    case 'credit_note_raised':
      return `Credit note ${String(d.doc_no ?? '')} for ${pkr(d.total ?? d.amount)}`
        + (d.note ? `: ${String(d.note)}` : '')
    case 'invoice_voided':
    case 'credit_note_voided':
      return `${String(d.doc_no ?? 'A document')} voided: ${String(d.reason ?? 'no reason recorded')}`
        + (d.licence_untouched ? ' (the licence was left running)' : '')
    case 'invoice_tax_set':
      return `Tax on ${String(d.doc_no ?? 'the invoice')} set to ${String(d.tax_pct ?? 0)}% (${pkr(d.tax_amount)})`
    case 'tax_certificate_attached':
      return `Withholding certificate ${String(d.certificate ?? '')} recorded for ${pkr(d.tax_withheld)}`
    case 'renewal_reminder':
      return `Renewal reminder sent by ${String(d.channel ?? 'WhatsApp')} (${String(d.stage ?? '?')} stage)`
        + (d.note ? `: ${String(d.note)}` : '')
    case 'payment_claim_confirmed': {
      // The gap between the two figures is the interesting part: it is usually
      // the withholding tax, and it is what the school will ask about.
      const said = Number(d.claimed_amount ?? 0)
      const got = Number(d.confirmed_amount ?? 0)
      return `Reported payment confirmed: ${pkr(got)}`
        + (said && said !== got ? ` (the school reported ${pkr(said)})` : '')
        + (d.reference ? ` · ${String(d.reference)}` : '')
    }
    case 'payment_claim_rejected':
      return `Reported payment of ${pkr(d.amount)} rejected: ${String(d.reason ?? 'no reason recorded')}`
    case 'settings_changed': {
      const f = Array.isArray(d.fields) ? (d.fields as unknown[]).map(String) : []
      // The KEYS, never the values: a bank account number does not belong in an
      // activity feed, and "who changed the bank details, and when" is the
      // question this answers.
      return `Our own billing details changed${f.length ? `: ${f.join(', ')}` : ''}`
    }
    // --- 0079-0080 and 0108 ------------------------------------------------
    // THE SIX HEAVIEST THINGS ANYBODY CAN DO TO A CUSTOMER FELL THROUGH TO THE
    // DEFAULT and rendered as their own slug with the reason dropped on the
    // floor. This screen's whole purpose, in its own words, is "who chose it,
    // and the reason somebody typed at the time" - and for suspending a school,
    // cancelling it, archiving it and destroying its records it showed neither.
    // 0079 calls the cancellation reason "the only churn data this business will
    // ever have" and then never displayed it anywhere.
    case 'subscription_cancelled': {
      const gave = Number(d.days_given_up ?? 0)
      return `Subscription cancelled: ${String(d.reason ?? 'no reason recorded')}`
        + (Number(d.outstanding_at_cancellation ?? 0) > 0
            ? ` (${pkr(d.outstanding_at_cancellation)} still owed)` : '')
        + (gave > 0 ? `, giving up ${gave} paid day(s) to ${String(d.paid_until ?? '')}` : '')
    }
    case 'subscription_reinstated':
      return `Subscription reinstated: back to ${String(d.effective_status ?? d.status ?? '?')}`
        + (d.reason ? ` (${String(d.reason)})` : '')
    case 'school_suspended':
      return `Suspended: ${String(d.reason ?? 'no reason recorded')}`
        + ' (the school is shown this)'
    case 'school_unsuspended':
      return 'Suspension lifted'
        + (d.note ?? d.reason ? `: ${String(d.note ?? d.reason)}` : '')
    case 'school_archived':
      return `Archived: ${String(d.reason ?? 'no reason recorded')}`
        + (Number(d.outstanding ?? 0) > 0 ? ` (${pkr(d.outstanding)} still owed)` : '')
    case 'school_unarchived':
      return 'Brought back into the list'
        + (d.was_reason ? ` (was archived: ${String(d.was_reason)})` : '')
    case 'grace_changed':
      return d.days === null || d.days === undefined
        ? `Grace period put back to the standard ${String(d.standard ?? '?')} days`
        : `Grace period set to ${String(d.days)} days instead of ${String(d.standard ?? '?')}`
          + (d.reason ? `: ${String(d.reason)}` : '')
    case 'renewal_run':
      return `Renewal run${d.dry_run === true ? ' (dry run, nothing changed)' : ''}: `
        + `${String(d.considered ?? 0)} due, ${String(d.invoiced ?? 0)} invoiced`
        + (Number(d.failed ?? 0) > 0 ? `, ${String(d.failed)} failed` : '')
    case 'school_exported':
      return 'Their whole record was exported'
        + (d.reason ? `: ${String(d.reason)}` : '')
    case 'school_purged':
      // The only entry on this list describing something that cannot be undone.
      return `RECORDS DESTROYED: ${String(d.reason ?? 'no reason recorded')}`
        + (d.rows ? ` (${String(d.rows)} rows)` : '')
    case 'orphan_data_purged':
      return `Rows belonging to no school deleted${d.rows ? ` (${String(d.rows)})` : ''}`
    // 0115. Rare by design, and worth reading when it does appear: it means a
    // login inside this school existed for a while with nothing attaching it,
    // so somebody could sign in and see nothing at all.
    case 'login_attached':
      return 'A login with no school was attached to this school'
        + (d.role ? ` as ${String(d.role).replace(/_/g, ' ')}` : '')
    case 'announcement_posted':
      return `Announcement posted${d.title ? `: ${String(d.title)}` : ''}`
    case 'announcement_ended':
      return `Announcement taken down${d.title ? `: ${String(d.title)}` : ''}`
    case 'release_published':
      return `Release ${String(d.version ?? '')} published`
    case 'release_pulled':
      return `Release ${String(d.version ?? '')} pulled`
        + (d.reason ? `: ${String(d.reason)}` : '')
    // --- 0094, and done BY THE SCHOOL rather than by us -----------------------
    // The office deleting its own records. Worth keeping and worth reading: a
    // school that deleted forty pupils last week is a phone call, and "who
    // removed this child's records" is a question that gets asked in disputes.
    // The name is included because the row it points at no longer exists, so
    // without it the entry names nothing at all.
    case 'student_deleted':
      return `Pupil record deleted${d.name ? `: ${String(d.name)}` : ''}`
    case 'staff_deleted':
      return `Staff record deleted${d.name ? `: ${String(d.name)}` : ''}`
        + (d.profile_id ? ' (their login went with it)' : '')
    case 'login_deleted':
      return `Login deleted${d.name ? `: ${String(d.name)}` : ''}`
        + (d.role ? ` (${String(d.role).replace(/_/g, ' ')})` : '')
    default:
      return a.action.replace(/[._]/g, ' ')
  }
}

/**
 * Everything about one school, in one call.
 *
 * The console listed eight fields per school and that was every fact it held
 * about a customer. This is the screen that answers "what is going on at Al Qalam
 * School?"
 *
 * `readiness` is the part worth reading first. A school that paid and never used
 * the software looks identical, in a list, to one that runs on it daily, until
 * it does not renew. And the commonest reason a school stalls is being stuck one
 * step in: until 0066 no school could create a fee head at all, so every one of
 * them was stuck at the same place with no way to say so. The first unfinished
 * row is the phone call worth making.
 *
 * WHAT IT DELIBERATELY DOES NOT CONTAIN: any child, guardian, family or parent
 * phone number. Counts and dates only. For anything about an individual there is
 * a support visit: read-only, logged, and shown to the school. "How many pupils"
 * is business information; "which pupils" is the school's own affair, and wanting
 * the second should cost you a record saying why.
 */
export interface ReadinessItem {
  key: string
  label: string
  done: boolean
  detail: string
}

export interface SchoolDetail {
  school: {
    id: string; name: string; city: string | null
    contact_name: string | null; contact_phone: string | null; contact_email: string | null
    notes: string | null; active: boolean; created_at: string
    display_name: string | null; address: string | null; phone: string | null
    principal_name: string | null; has_logo: boolean
  }
  licence: {
    plan_code: string; plan_name: string; status: string; cycle: string
    expires_on: string | null; days_left: number | null
    student_count: number
    /** What the school is ALLOWED, which is the plan's number unless an
     *  operator granted an allowance. 0128. */
    student_limit: number | null
    margin_limit: number | null
    counted_at: string | null; over_limit_since: string | null
    limit_state: LimitState; suggested_plan: string | null
    // ---- 0128: the allowance, and any request waiting ----
    /** The plan's own limit, beside `student_limit`. Optional so the console
     *  still renders against a database without the migration. */
    plan_student_limit?: number | null
    limit_override?: number | null
    limit_override_reason?: string | null
    limit_override_at?: string | null
    /** The name of whoever granted it. "Who agreed to this?" is the first
     *  question asked about an exception six months later. */
    limit_override_by?: string | null
    /** 0155: extra room ends after this day. */
    limit_override_until?: string | null
    limit_request?: {
      id: string; requested_limit: number; reason: string
      wants: 'more_room' | 'move_up'; requested_at: string
    } | null
  } | null
  money: {
    invoiced: number; paid: number; outstanding: number
    last_paid_on: string | null; invoice_count: number
  }
  people: {
    name: string; role: string; active: boolean; added_on: string
    ever_signed_in: boolean; last_sign_in: string | null
  }[]
  counts: {
    classes: number; sections: number; fee_heads: number; classes_priced: number
    students: number; staff: number; families: number; parents_linked: number
  }
  readiness: ReadinessItem[]
  activity: {
    last_payment: string | null; last_invoice: string | null
    last_attendance: string | null; last_mark: string | null
    last_certificate: string | null; last_till_close: string | null
    last_message: string | null
  }
  /** 0155: the one description of the subscription, with what only we see. */
  subscription?: SubscriptionView | null
  /** The school's live discount, or null. From the frozen redemption (0156). */
  discount?: {
    code: string
    label: string
    description: string
    kind: DiscountKind
    value: number
    duration: DiscountDuration
    ends_on: string | null
    months_left: number | null
    months_total: number | null
    times_applied: number
    total_saved: number
    granted_by_kind: 'school' | 'platform'
    grant_reason: string | null
    redeemed_at: string
    summary: string
  } | null
  not_recorded: string[]
}

export async function schoolDetail(schoolId: string): Promise<SchoolDetail> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_school_detail', { p_school_id: schoolId })
  if (error) throw new Error(error.message)
  return data as SchoolDetail
}

export async function refreshAllCounts(): Promise<number> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_refresh_counts')
  if (error) throw new Error(error.message)
  return (data as number) ?? 0
}

/**
 * Sort so the work comes first: schools that need action at the top, quiet ones
 * at the bottom. Locked and expiring schools are money on the table; over-limit
 * schools are a phone call worth making.
 */
export function actionRank(s: PlatformSchool): number {
  // ARCHIVED IS ALWAYS LAST. They used to rank 0 - the very top of the morning
  // worklist - because archiving sets the subscription to 'cancelled' and this
  // function tested `status === 'cancelled'` first. So a departed customer
  // filed away last year sorted above a trial ending tomorrow.
  if (s.archived) return 9
  // CANCELLED IS NOT A CHASE EITHER. It is an ending somebody decided on
  // deliberately, with a reason recorded at the time. It shared rank 0 with
  // 'locked' and so sat above every school that actually owed money.
  if (s.status === 'cancelled') return 8
  // SUSPENDED BY US IS NOT A CHASE. fn_effective_status reports 'locked' for a
  // suspension exactly as it does for an expiry, so a school we switched off
  // ourselves sorted to the top of the list of people to phone about money.
  // Still visible, because a suspension nobody revisits is a customer quietly
  // lost, but below everything that is actually owed.
  if (s.suspended) return 7
  // Locked WITH money owed is the first call of the day: the software has
  // stopped and there is an invoice to point at.
  if (s.status === 'locked' && s.outstanding > 0) return 0
  // AN ENTERPRISE SCHOOL WITH NO PRICE IS OUR MOVE, NOT THEIRS (0155). There
  // is nothing to invoice until we agree a price, and it locks the day its
  // trial ends with no grace. Read through a cast because the school list does
  // not carry the flag yet; until it does this line simply never fires.
  if ((s as PlatformSchool & { needs_price?: boolean }).needs_price) return 0.5
  if (s.status === 'grace') return 1
  if (s.days_left !== null && s.days_left <= 7) return 2
  // Locked with nothing owed is a sale to make rather than a debt to chase,
  // so it sits below the deadlines and above the rest.
  if (s.status === 'locked') return 3
  // Money already invoiced and not paid outranks an over-limit school: one is a
  // debt, the other is a conversation. Before `outstanding` existed this
  // ranking could not tell the two apart at all.
  if (s.outstanding > 0) return 4
  if (s.limit_state === 'over') return 5
  if (s.status === 'trialing') return 6
  return 6.5
}

export function sortByAction(list: PlatformSchool[]): PlatformSchool[] {
  return [...list].sort((a, b) => {
    const r = actionRank(a) - actionRank(b)
    if (r !== 0) return r
    const da = a.days_left ?? 9999
    const db = b.days_left ?? 9999
    if (da !== db) return da - db
    return a.school_name.localeCompare(b.school_name)
  })
}

/** One short line saying what to do about this school, or null if nothing. */
export function actionNeeded(s: PlatformSchool): string | null {
  // AN ARCHIVED SCHOOL IS NOT A TO-DO. They are a departed customer, off the
  // renewal worklist by design, and telling the operator to chase them is how
  // last year's churn gets worked as this year's pipeline.
  if (s.archived) return null
  // SUSPENDED BY US IS NOT THE SAME AS LOCKED OUT BY THE CALENDAR, and it
  // reached this function looking identical because fn_effective_status returns
  // 'locked' for both. So a school WE switched off was labelled "chase payment
  // or reactivate" - advice to phone a principal about money when the reason
  // their software stopped is a decision somebody here made, and the reason is
  // recorded two fields away.
  if (s.suspended) {
    return `We suspended them${s.suspend_reason ? `: ${s.suspend_reason}` : ''}`
  }
  // NO PRICE AGREED (0155). Before anything about money, because there is no
  // money to ask for: an Enterprise school is priced by us, one school at a
  // time, and without that price it cannot be invoiced and it locks the day its
  // trial ends, with no grace. Optional on the row until the list carries it.
  if ((s as PlatformSchool & { needs_price?: boolean }).needs_price && s.status !== 'cancelled') {
    return s.status === 'locked'
      ? 'Locked: no price agreed yet. Set their price'
      : `No price agreed: set it${s.days_left !== null && s.days_left >= 0
          ? ` before the trial ends in ${s.days_left} day(s)` : ''}`
  }
  // An unpaid invoice is worth saying whatever the licence status is: a school
  // can be comfortably active and still owe for the year it is halfway through.
  if (s.outstanding > 0 && s.status !== 'locked' && s.status !== 'cancelled') {
    return `Owes ${s.outstanding.toLocaleString('en-PK')}: unpaid invoice`
  }
  switch (s.status) {
    case 'locked':
      // Named with the money on it, because "locked" alone does not say whether
      // this is a phone call about an invoice or a sale to make. Since 0155 a
      // school opens when it PAYS, not when we invoice it, so the advice for a
      // school owing nothing is to invoice them and take the money.
      return s.outstanding > 0
        ? `Locked and owes ${s.outstanding.toLocaleString('en-PK')}: chase the payment`
        : 'Locked: nothing paid covers today. Invoice them; paying opens them'
    case 'cancelled':
      // NOT A TO-DO. It used to return the bare word "Cancelled", which the
      // status column already says, in colour, one cell to the right. A to-do
      // line that repeats the status trains the operator to stop reading the
      // to-do line.
      return null
    case 'grace': {
      // days_left counts to the end of what covers the school, so in grace it
      // is NEGATIVE: this used to print "In grace: -4 day(s) before it locks".
      const ago = s.days_left !== null && s.days_left < 0 ? ` ${-s.days_left} day(s) ago` : ''
      const over = s.needs_upgrade && s.limit_state === 'over'
        ? `; over its limit, so move it to ${s.suggested_plan} with Change plan before invoicing` : ''
      return `In grace: paid time ran out${ago}, locks unless they pay${over}`
    }
    case 'trialing':
      if ((s.days_left ?? 0) <= 3) return `Trial ends in ${s.days_left} day(s): call them`
      return null
    case 'active':
      if ((s.days_left ?? 999) <= 7) return `Paid time ends in ${s.days_left} day(s)`
      // THE LIMIT IS THE LIMIT (0155): no margin, and nothing waits for a
      // renewal. A school over it is refusing admissions today, and only we can
      // move it, with Change plan on its page.
      if (s.needs_upgrade && s.limit_state === 'over') {
        return `Over its limit: move it to ${s.suggested_plan} with Change plan`
      }
      return null
    default:
      return null
  }
}

// ===========================================================================
// Phase 3: billing documents, corrections, renewals and the claim queue.
// Migrations 0076, 0077, 0078.
// ===========================================================================

/**
 * The vendor's own registered details.
 *
 * `missing` is the field the screen exists for. An invoice printed with a blank
 * NTN is useless to the school receiving it and they will not tell us. They
 * will simply fail to claim the expense, or phone about it three weeks later.
 */
export interface PlatformSettings {
  business_name: string
  ntn: string | null
  strn: string | null
  address: string | null
  city: string | null
  phone: string | null
  email: string | null
  website: string | null
  bank_name: string | null
  bank_title: string | null
  bank_account: string | null
  bank_iban: string | null
  invoice_prefix: string
  credit_prefix: string
  payment_terms_days: number
  default_withholding_pct: number
  invoice_footer: string | null
  gateway_enabled: boolean
  gateway_provider: string | null
  updated_at: string
  /** Required fields still blank. Empty means ready to invoice. */
  missing: string[]
}

export async function platformSettings(): Promise<PlatformSettings> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_settings')
  if (error) throw new Error(error.message)
  return data as PlatformSettings
}

/**
 * Save only the keys given.
 *
 * A patch rather than the whole row, so saving one field cannot overwrite the
 * other nineteen with whatever the form last rendered. The database refuses a
 * key it does not know, so a typo is an error rather than a value that appears
 * saved and was not.
 */
export async function savePlatformSettings(
  patch: Partial<Record<keyof PlatformSettings, unknown>>,
): Promise<PlatformSettings> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_save_settings', { p: patch })
  if (error) throw new Error(error.message)
  return data as PlatformSettings
}

/** Everything needed to render one invoice or credit note. */
export interface InvoiceDocument {
  id: string
  kind: 'invoice' | 'credit_note'
  doc_no: string
  title: string
  issued_on: string
  due_on: string | null
  voided: boolean
  voided_at: string | null
  void_reason: string | null
  credits_doc_no: string | null
  seller: {
    name: string | null; ntn: string | null; strn: string | null
    address: string | null; city: string | null
    phone: string | null; email: string | null; website: string | null
  }
  /** Repeated from Settings on purpose: the moment somebody is about to print
   *  is the moment a blank NTN matters. */
  seller_missing: string[]
  buyer: {
    school_id: string; name: string; address: string | null; city: string | null
    phone: string | null; email: string | null; attention: string | null
  }
  lines: {
    description: string
    /** Raw dates. Formatted by the document component so every date on the page
     *  reads the same way: see the note in fn__invoice_document. */
    period_start: string; period_end: string
    months: number; cycle: string
    amount: number; list_amount: number | null
  }[]
  tax: { pct: number; amount: number; label: string | null }
  totals: {
    subtotal: number; tax: number; total: number
    credited: number; paid: number
    /** This DOCUMENT's balance, not the school's. Putting the school balance
     *  here makes one invoice look unpaid because another one is. */
    balance: number
  }
  amount_in_words: string
  bank: { bank_name: string | null; title: string | null; account: string | null; iban: string | null } | null
  withholding_note: string | null
  note: string | null
  footer: string | null
  payments: {
    paid_on: string; amount: number; method: string; reference: string | null
    tax_withheld: number; tax_certificate: string | null; settled: number
  }[]
  credit_notes: {
    id: string; doc_no: string; issued_on: string
    amount: number; tax_amount: number; total: number
    note: string | null; voided: boolean
  }[]
}

export async function platformInvoice(invoiceId: string): Promise<InvoiceDocument> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_invoice', { p_invoice_id: invoiceId })
  if (error) throw new Error(error.message)
  return data as InvoiceDocument
}

/**
 * Cancel a document that should never have existed.
 *
 * Refused once anything is attached to it. A payment or a credit note, which
 * is exactly the case a credit note exists for. `warning` is returned when the
 * licence the invoice paid for is still running: voiding the charge is a
 * correction to the books, not a repossession of the year.
 */
export async function voidInvoice(
  invoiceId: string, reason: string,
): Promise<{ doc_no: string; warning: string | null; outstanding: number }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_void_invoice', {
    p_invoice_id: invoiceId, p_reason: reason,
  })
  if (error) throw new Error(error.message)
  return data as { doc_no: string; warning: string | null; outstanding: number }
}

/**
 * Give part of a correct invoice back.
 *
 * The invoice stands; a second document reduces what is due. `taxAmount` null
 * credits the tax in proportion, which is right in every ordinary case.
 */
export async function creditNote(input: {
  invoiceId: string; amount: number; reason: string; taxAmount?: number | null
}): Promise<{
  credit_note_id: string; doc_no: string; credits_doc_no: string
  amount: number; tax_amount: number; total: number; outstanding: number
}> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_credit_note', {
    p_invoice_id: input.invoiceId, p_amount: input.amount,
    p_reason: input.reason, p_tax_amount: input.taxAmount ?? null,
  })
  if (error) throw new Error(error.message)
  return data as {
    credit_note_id: string; doc_no: string; credits_doc_no: string
    amount: number; tax_amount: number; total: number; outstanding: number
  }
}

/**
 * Set the sales-tax line on an invoice.
 *
 * Separate from raising it, because the operator often does not know the rate at
 * the moment the licence is granted, and a renewal must not wait on a tax
 * question. Refused once the invoice has been paid or credited: the total on a
 * document the customer is holding must not change under them.
 */
export async function setInvoiceTax(
  invoiceId: string, pct: number, amount?: number | null,
): Promise<{ doc_no: string; tax_pct: number; tax_amount: number; total: number }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_set_invoice_tax', {
    p_invoice_id: invoiceId, p_tax_pct: pct, p_tax_amount: amount ?? null,
  })
  if (error) throw new Error(error.message)
  return data as { doc_no: string; tax_pct: number; tax_amount: number; total: number }
}

export type RenewalBucket =
  | 'cancelled' | 'locked' | 'grace' | 'overdue' | 'today'
  | 'week' | 'fortnight' | 'month' | 'later' | 'unknown'

/**
 * The renewal worklist, worst first.
 *
 * With three schools you know them. With fifty, a licence that expired eleven
 * days ago is row 34 of an alphabetical list and the first anyone hears of it is
 * the principal phoning to say the software has locked, which is the worst
 * possible moment for a renewal conversation.
 */
export interface DueSoonRow {
  school_id: string
  school_name: string
  city: string | null
  contact_name: string | null
  contact_phone: string | null
  plan_code: string
  status: string
  expires_on: string | null
  days_left: number | null
  bucket: RenewalBucket
  student_count: number
  student_limit: number | null
  suggested_plan: string | null
  needs_upgrade: boolean
  /** Priced on the plan the student count fits, not the plan they are sitting
   *  on: quoting the old price to a school that has outgrown it is how a
   *  renewal becomes an argument. */
  renewal_amount: number | null
  outstanding: number
  /** How far the live invoices reach. Null means never invoiced at all. */
  invoiced_to: string | null
  /** Licence time nobody billed for. Null on a school with no invoices, because
   *  a trial is unbilled on purpose. */
  unbilled_days: number | null
  never_invoiced: boolean
  last_reminded_at: string | null
  last_reminded_stage: string | null
}

export async function dueSoon(days = 45): Promise<DueSoonRow[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_due_soon', { p_days: days })
  if (error) throw new Error(error.message)
  return (data ?? []) as DueSoonRow[]
}

export type ReminderStage = 'ahead' | 'due' | 'today' | 'grace' | 'locked'

export interface RenewalMessage {
  school_id: string
  school_name: string
  stage: ReminderStage
  contact_name: string | null
  phone: string | null
  expires_on: string | null
  days_left: number | null
  stops_on: string | null
  renewal_amount: number | null
  outstanding: number
  text: string
  /** Digits with Pakistan's country code, ready for whatsappLink(). Null when
   *  the school has no number on record. A wa.me link built on an empty string
   *  opens a blank contact picker, which reads as the software losing the
   *  message. */
  phone_intl: string | null
  no_phone_reason: string | null
}

/** Composes the message. Does NOT record anything: see markReminded. */
export async function renewalMessage(
  schoolId: string, stage?: ReminderStage,
): Promise<RenewalMessage> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_renewal_message', {
    p_school_id: schoolId, p_stage: stage ?? null,
  })
  if (error) throw new Error(error.message)
  return data as RenewalMessage
}

/**
 * Records that WhatsApp was opened for this school, which is the honest claim:
 * we know a message was composed and the chat opened, and we do not know it was
 * read. The worklist shows it so nobody nags the same school twice in a morning.
 */
export async function markReminded(
  schoolId: string, stage: ReminderStage, note?: string | null,
): Promise<void> {
  const sb = requireSupabase()
  const { error } = await sb.rpc('fn_platform_mark_reminded', {
    p_school_id: schoolId, p_stage: stage, p_note: note ?? null,
  })
  if (error) throw new Error(error.message)
}

/**
 * A school saying it has transferred money.
 *
 * A REQUEST, not a receipt. It changes no total and appears in no revenue
 * figure until the operator has seen the transfer on the bank statement. A
 * school-writable payment would let a school clear its own balance by typing a
 * number.
 */
export interface PaymentClaim {
  id: string
  school_id: string
  school_name: string
  amount: number
  paid_on: string
  method: string
  reference: string | null
  from_bank: string | null
  note: string | null
  claimed_at: string
  /** Who at the school reported it, who to ask when a reference does not match. */
  claimed_by_name: string | null
  status: 'pending' | 'confirmed' | 'rejected'
  decided_at: string | null
  decision_note: string | null
  payment_id: string | null
  outstanding: number
}

/**
 * A school asking for more room than its plan covers, and what we said.
 *
 * WHY THIS QUEUE EXISTS. Migration 0128 made the plan's student limit a limit:
 * an admission past it is refused, for everyone including the owner. A block
 * with no way out is a school on the phone, so the refusal names two ways out
 * and one of them is this: the owner or principal asks, and it lands here.
 *
 * `students_now` AND `count_at_request` ARE BOTH HERE ON PURPOSE. A request is
 * decided days or weeks after it is made and the school carries on admitting
 * in between, so "they asked for room for 200 when they had 148, and they have
 * 161 today" is the sentence an operator needs. One figure would hide it.
 *
 * `suggested_plan` is the cheapest plan on sale that would cover the request,
 * and it is null when nothing does. Most of these requests are a school that
 * has simply outgrown its plan, and the right answer is usually to move them
 * up rather than to grant an exception; a null is the case that genuinely
 * needs a conversation.
 */
export interface LimitRequest {
  id: string
  school_id: string
  school_name: string
  contact_name: string | null
  contact_phone: string | null
  plan_code: string
  requested_limit: number
  reason: string
  /**
   * Which of the two things they asked for. An exception on their current plan,
   * or to be moved up to the one that covers it. The operator's answer is a
   * completely different act in each case, which is why it is a value on the
   * row and not something to read out of `reason`.
   */
  wants: 'more_room' | 'move_up'
  requested_at: string
  count_at_request: number
  students_now: number
  plan_covers: number | null
  effective_limit: number | null
  suggested_plan: string | null
  suggested_plan_covers: number | null
  status: 'pending' | 'granted' | 'declined' | 'withdrawn'
  decided_at: string | null
  granted_limit: number | null
  decision_note: string | null
}

export async function limitRequests(
  status: 'pending' | 'granted' | 'declined' | 'withdrawn' | 'all' = 'pending',
): Promise<LimitRequest[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_limit_requests', { p_status: status })
  if (error) throw new Error(error.message)
  return (data ?? []) as LimitRequest[]
}

/**
 * Grant a school room, and answer its request in the same breath.
 *
 * The database does both in one transaction, so there is never a state where a
 * school has the room and no record of being given it, or a request marked
 * granted and no room. A note below the plan's own limit is mandatory: that is
 * a REDUCTION, it is legitimate (a school moved down a plan and we are holding
 * them to it), and it is also how somebody cuts a school off at fifteen pupils
 * by mistyping.
 */
export async function grantStudentLimit(
  schoolId: string, limit: number, note: string,
): Promise<{ limit: number; until: string; was: number | null; partial: boolean }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_grant_student_limit', {
    p_school_id: schoolId, p_limit: limit, p_note: note.trim() || null,
  })
  if (error) throw new Error(error.message)
  return data as { limit: number; until: string; was: number | null; partial: boolean }
}

/* ------------------------------------------------- plans move only by us --
   0155. A school asks; we move it. Enterprise is priced here, one school at a
   time. Every call needs a reason and is logged with before and after. */

/** Set (or change) the price agreed with an Enterprise school. Quarterly and
 *  yearly left empty follow from the monthly figure: three months less 10%,
 *  a year as ten months. */
export async function setSchoolPrice(input: {
  schoolId: string; monthly: number; quarterly?: number | null; yearly?: number | null; reason: string
}): Promise<{
  monthly: number; quarterly: number; yearly: number
  quarterly_is_derived: boolean; yearly_is_derived: boolean
  invoice: { voided?: string; raised?: ActivationResult; kept?: string; why?: string } | null
  status: string
}> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_set_price', {
    p_school_id: input.schoolId, p_monthly: input.monthly,
    p_quarterly: input.quarterly ?? null, p_yearly: input.yearly ?? null,
    p_reason: input.reason.trim() || null,
  })
  if (error) throw new Error(error.message)
  return data as {
    monthly: number; quarterly: number; yearly: number
    quarterly_is_derived: boolean; yearly_is_derived: boolean
    invoice: { voided?: string; raised?: ActivationResult; kept?: string; why?: string } | null
    status: string
  }
}

export interface PlanChangeQuote {
  from: { code: string; name: string; limit: number | null; term_price: number | null }
  to: { code: string; name: string; limit: number | null; term_price: number | null; by_arrangement: boolean }
  term_months: number
  students: number
  /** False when the roll is over the new plan's limit: the move is refused. */
  fits: boolean
  in_trial: boolean
  paid_from: string | null
  paid_to: string | null
  days_left: number
  days_in_period: number
  /** One per paid term invoice still running or ahead: the running one pro
   *  rata, any paid after it in full. Absent from a database before the fix. */
  lines?: Array<{
    doc_no: string | null; months: number; period_start: string; period_end: string
    old_price: number; new_price: number; days_left: number; days_in_period: number; charge: number
  }>
  /** The difference for what is paid and not yet used, the sum of `lines`. We decide. */
  suggested_charge: number
  explain: string
}

export async function planChangeQuote(
  schoolId: string, planCode: string, agreedMonthly?: number | null,
): Promise<PlanChangeQuote> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_plan_change_quote', {
    p_school_id: schoolId, p_plan_code: planCode, p_agreed_monthly: agreedMonthly ?? null,
  })
  if (error) throw new Error(error.message)
  return data as PlanChangeQuote
}

export interface PlanChanged {
  from: string
  to: string
  student_limit: number | null
  charge: number
  invoice_id: string | null
  doc_no: string | null
  suggested_charge: number
  status: string
  /** An open invoice with nothing paid on it, reissued on the new plan; or
   *  kept, with why, when money had been paid on it. */
  reissued: { voided?: string; raised?: RaisedInvoice | { not_raised: string }; kept?: string; why?: string } | null
}

/** Move a school to another plan now. A charge we choose is invoiced for the
 *  rest of the paid period, due today. Extra room on the old plan ends. */
export async function changeSchoolPlan(input: {
  schoolId: string; planCode: string; reason: string
  charge?: number | null; agreedMonthly?: number | null
}): Promise<PlanChanged> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_change_plan', {
    p_school_id: input.schoolId, p_plan_code: input.planCode,
    p_reason: input.reason.trim() || null,
    p_charge: input.charge ?? null, p_agreed_monthly: input.agreedMonthly ?? null,
  })
  if (error) throw new Error(error.message)
  return data as PlanChanged
}

export interface PriceList {
  plans: Array<{
    code: string; name: string; active: boolean; student_limit: number | null
    min_students: number; by_arrangement: boolean
    month: number; quarter: number; year: number; schools: number
  }>
  changes: Array<{
    code: string; op: 'INSERT' | 'UPDATE' | 'DELETE'
    before: Record<string, unknown> | null; after: Record<string, unknown> | null
    by: string | null; as: string; at: string
  }>
}

/** The price list and every change made to it. Prices move only by migration. */
export async function priceList(): Promise<PriceList> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_price_list')
  if (error) throw new Error(error.message)
  return data as PriceList
}

/** Decline one. The reason is mandatory: it is what the school reads. */
export async function declineStudentLimit(
  requestId: string, note: string,
): Promise<void> {
  const sb = requireSupabase()
  const { error } = await sb.rpc('fn_platform_decline_student_limit', {
    p_request_id: requestId, p_note: note,
  })
  if (error) throw new Error(error.message)
}

/**
 * Take an allowance back, for the school that shrank or the exception that has
 * run its course. Separate from granting so it cannot happen by passing a null
 * limit, and the reason is mandatory because it may stop them admitting a
 * pupil tomorrow.
 */
export async function clearStudentLimit(
  schoolId: string, note: string,
): Promise<{ was: number | null; limit: number | null }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_clear_student_limit', {
    p_school_id: schoolId, p_note: note,
  })
  if (error) throw new Error(error.message)
  return data as { was: number | null; limit: number | null }
}

export async function paymentClaims(
  status: 'pending' | 'confirmed' | 'rejected' | 'all' = 'pending',
): Promise<PaymentClaim[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_payment_claims', { p_status: status })
  if (error) throw new Error(error.message)
  return (data ?? []) as PaymentClaim[]
}

/**
 * Turn a report into money.
 *
 * Goes through the ordinary receipt path, so a confirmed report and a payment
 * the operator typed in are indistinguishable afterwards. `amount` null accepts
 * what the school said; an explicit amount is for when the bank statement
 * disagrees, which happens when a school transfers net of withholding tax and
 * reports the gross.
 */
/** What confirming a school's report did: the payment, and what it opened. */
export interface ClaimConfirmed {
  claim_id: string
  status: 'confirmed'
  payment_id: string
  amount: number
  outstanding: number
  /** The school's licence status after the money was applied. */
  licence_status: string
  paid_through: string | null
  /** The next term invoice, raised because the money arrived before it. */
  raised: ActivationResult | null
  credit: number
}

export async function confirmClaim(input: {
  claimId: string; amount?: number | null; invoiceId?: string | null
  taxWithheld?: number | null; taxCertificate?: string | null; note?: string | null
}): Promise<ClaimConfirmed> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_confirm_claim', {
    p_claim_id: input.claimId, p_amount: input.amount ?? null,
    p_invoice_id: input.invoiceId ?? null,
    p_tax_withheld: input.taxWithheld ?? 0,
    p_tax_certificate: input.taxCertificate ?? null,
    p_note: input.note ?? null,
  })
  if (error) throw new Error(error.message)
  return data as ClaimConfirmed
}

/** The reason is shown to the school. "Rejected" with nothing else is how a
 *  customer relationship breaks over a typo in a reference number. */
export async function rejectClaim(claimId: string, reason: string): Promise<void> {
  const sb = requireSupabase()
  const { error } = await sb.rpc('fn_platform_reject_claim', {
    p_claim_id: claimId, p_reason: reason,
  })
  if (error) throw new Error(error.message)
}

// ===========================================================================
// Phase 4: lifecycle: start a school, suspend it, and end it.
// Migrations 0079, 0080.
// ===========================================================================

/**
 * Stop a school working, immediately, whatever its licence dates say.
 *
 * The reason is NOT an operator note. fn_my_licence returns it and the school's
 * own banner shows it, because a school whose software stops with no explanation
 * phones in a panic, and the person answering is the person who suspended it.
 * The database refuses a blank reason for exactly that reason.
 */
export async function suspendSchool(
  schoolId: string, reason: string,
): Promise<{ suspended: boolean; reason: string; what_still_works: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_suspend_school', {
    p_school_id: schoolId, p_reason: reason,
  })
  if (error) throw new Error(error.message)
  return data as { suspended: boolean; reason: string; what_still_works: string }
}

export async function unsuspendSchool(
  schoolId: string, note?: string | null,
): Promise<{ suspended: boolean; status: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_unsuspend_school', {
    p_school_id: schoolId, p_note: note ?? null,
  })
  if (error) throw new Error(error.message)
  return data as { suspended: boolean; status: string }
}

/**
 * End the commercial relationship. NOT archive (which hides them) and NOT purge
 * (which destroys them). A school that cancels in June and comes back in August
 * finds everything as it was, which happens more often than not.
 *
 * `note` in the response says whether money is still owed, because cancelling
 * does not write a debt off and the console must not imply that it does.
 */
export async function cancelSubscription(
  schoolId: string, reason: string,
): Promise<{
  status: string; outstanding: number; note: string; data: string
  paid_until: string | null; days_given_up: number
  gave_up: string | null; reversible: string
}> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_cancel_subscription', {
    p_school_id: schoolId, p_reason: reason,
  })
  if (error) throw new Error(error.message)
  return data as {
    status: string; outstanding: number; note: string; data: string
    paid_until: string | null; days_given_up: number
    gave_up: string | null; reversible: string
  }
}

/**
 * A different grace window for one school. Null restores the standard one and
 * needs no reason; anything else is a favour or a squeeze and needs one.
 */
export async function setGrace(
  schoolId: string, days: number | null, reason?: string | null,
): Promise<{ grace_days: number; is_override: boolean; status: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_set_grace', {
    p_school_id: schoolId, p_days: days, p_reason: reason ?? null,
  })
  if (error) throw new Error(error.message)
  return data as { grace_days: number; is_override: boolean; status: string }
}

/** Out of the console, licence dead, data completely intact. Reversible. */
export async function archiveSchool(
  schoolId: string, reason: string,
): Promise<{ archived: boolean; outstanding: number; what_this_did: string[]; reversible: boolean }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_archive_school', {
    p_school_id: schoolId, p_reason: reason,
  })
  if (error) throw new Error(error.message)
  return data as {
    archived: boolean; outstanding: number; what_this_did: string[]; reversible: boolean
  }
}

/**
 * The opposite of cancelling, which until 0108 did not exist.
 *
 * Suspend had unsuspend and archive had unarchive; cancel had nothing, so a
 * mis-click could only be undone by raising an invoice against a school that
 * had already paid. It restores the status the DATES imply and never invents a
 * licence: a school whose paid period ran out in March comes back locked.
 */
export async function reinstateSubscription(
  schoolId: string, reason: string | null,
): Promise<{ status: string; back_in: boolean; note: string; invoiced: boolean }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_reinstate_subscription', {
    p_school_id: schoolId, p_reason: reason,
  })
  if (error) throw new Error(error.message)
  return data as { status: string; back_in: boolean; note: string; invoiced: boolean }
}

export async function unarchiveSchool(
  schoolId: string,
): Promise<{ archived: boolean; note: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_unarchive_school', {
    p_school_id: schoolId,
  })
  if (error) throw new Error(error.message)
  return data as { archived: boolean; note: string }
}

export async function createSchool(input: {
  name: string; city?: string | null; contactName?: string | null
  contactPhone?: string | null; contactEmail?: string | null
  /** Leave empty to let the number of pupils pick the plan. */
  planCode?: string | null; students?: number | null; termMonths?: Term
  trialDays?: number; notes?: string | null
  /** Enterprise only: the monthly price, if already agreed. */
  agreedMonthly?: number | null; agreedReason?: string | null
}): Promise<{
  school_id: string; name: string; plan_code: string
  trial_ends_on: string; trial_days: number; still_needed: string
}> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_create_school', {
    p: {
      name: input.name, city: input.city ?? null,
      contact_name: input.contactName ?? null,
      contact_phone: input.contactPhone ?? null,
      contact_email: input.contactEmail ?? null,
      plan_code: input.planCode ?? null,
      students: input.students ?? null,
      term_months: input.termMonths ?? 1,
      trial_days: input.trialDays ?? 14,
      notes: input.notes ?? null,
      agreed_monthly: input.agreedMonthly ?? null,
      agreed_reason: input.agreedReason ?? null,
    },
  })
  if (error) throw new Error(error.message)
  return data as {
    school_id: string; name: string; plan_code: string
    trial_ends_on: string; trial_days: number; still_needed: string
  }
}

// --- offboarding -----------------------------------------------------------

export interface ExportManifest {
  school_id: string
  school_name: string
  archived_at: string
  /** Every data table, INCLUDING the empty ones. A manifest that omits what has
   *  no rows makes "they never used marks" and "marks were left out of the
   *  export" look identical. */
  tables: { name: string; rows: number }[]
  total_rows: number
  previous_exports: { taken_at: string; total_rows: number; by: string | null }[]
}

/** Refuses unless the school is ARCHIVED. A full export of every child's name
 *  and every guardian's phone number is an offboarding step, not a way to pull a
 *  live customer's records, and archiving is reversible, logged and reasoned. */
export async function exportManifest(schoolId: string): Promise<ExportManifest> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_export_manifest', {
    p_school_id: schoolId,
  })
  if (error) throw new Error(error.message)
  return data as ExportManifest
}

/** One table, one page. A school with three years of daily attendance for 600
 *  children is over a million rows in that table alone, and a truncated export
 *  that reported success is how "we gave you everything" becomes untrue. */
export async function exportTable(
  schoolId: string, table: string, offset = 0, limit = 1000,
): Promise<{ table: string; offset: number; limit: number; rows: unknown[]; count: number }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_export_table', {
    p_school_id: schoolId, p_table: table, p_offset: offset, p_limit: limit,
  })
  if (error) throw new Error(error.message)
  return data as {
    table: string; offset: number; limit: number; rows: unknown[]; count: number
  }
}

/** The row that survives the purge, and the only answer to "you deleted our
 *  records". Written from the counts ACTUALLY put in the file. */
export async function recordExport(
  schoolId: string, counts: Record<string, number>, note?: string | null,
): Promise<{ export_id: string; total_rows: number; taken_at: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_record_export', {
    p_school_id: schoolId, p_counts: counts, p_note: note ?? null,
  })
  if (error) throw new Error(error.message)
  return data as { export_id: string; total_rows: number; taken_at: string }
}

/**
 * The only irreversible thing in this product.
 *
 * Five refusals stand in front of it: not the operator, not archived, never
 * exported, the typed name does not match, and money still owed. Only the last
 * is overridable: "they will never pay and I want them gone" is a legitimate
 * decision; the other four are not.
 */
export async function purgeSchool(
  schoolId: string, confirmName: string, forceDespiteDebt = false,
): Promise<{
  purged: boolean; school_name: string; rows_deleted: number
  photos_deleted: number; passes: number; by_table: Record<string, number>
  exported_at: string
  kept: { invoices: number; payments: number; why: string }
  also_kept: string
}> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_purge_school', {
    p_school_id: schoolId, p_confirm_name: confirmName,
    p_force_despite_debt: forceDespiteDebt,
  })
  if (error) throw new Error(error.message)
  return data as {
    purged: boolean; school_name: string; rows_deleted: number
    photos_deleted: number; passes: number; by_table: Record<string, number>
    exported_at: string
    kept: { invoices: number; payments: number; why: string }
    also_kept: string
  }
}

/**
 * The owner login for a school the console created.
 *
 * fn_platform_create_school makes the school row; nobody can sign in to it until
 * this runs, and in the console the two states look identical. Minting an auth
 * user needs the service_role key, so it goes through an Edge Function that
 * checks is_platform_admin() itself and refuses a school that already has
 * logins.
 *
 * NOT the public signup link: /signup calls `signup-school`, which creates a
 * NEW school, so a principal following that link would end up with a second
 * empty one while the school the operator set up stayed unreachable.
 */
export async function createSchoolOwner(input: {
  schoolId: string; email: string; password: string; fullName: string
}): Promise<{ school_name: string; email: string; next: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.functions.invoke('create-school-owner', {
    body: {
      school_id: input.schoolId,
      email: input.email.trim().toLowerCase(),
      password: input.password,
      full_name: input.fullName.trim(),
    },
  })
  if (!error) return data as { school_name: string; email: string; next: string }

  // The function ran and refused. Its own message is the useful one: "that
  // school already has logins" is an instruction, and replacing it with a
  // generic failure is how a fixable situation becomes a support call.
  if ((error as { name?: string }).name === 'FunctionsHttpError') {
    let msg = error.message
    try {
      const ctx = await (error as unknown as {
        context?: { json?: () => Promise<{ error?: string }> }
      }).context?.json?.()
      if (ctx?.error) msg = ctx.error
    } catch { /* keep the original message */ }
    throw new Error(msg)
  }
  throw new Error(
    'The create-school-owner function is not deployed. Run '
    + '`supabase functions deploy create-school-owner`, or send the school the '
    + 'signup page and let them create their own school instead.',
  )
}

// ===========================================================================
// Phase 5: what the business is worth. Migration 0081.
// ===========================================================================

/**
 * MRR, ARR, churn, trial conversion and the per-plan breakdown.
 *
 * Every block carries a `basis` or a `note` saying what it measures. A metric on
 * a dashboard with no definition becomes whatever the person looking at it
 * assumes, and two people then argue about a number they define differently.
 *
 * `measurable: false` is a real answer and the UI must render it as one. Churn
 * on a database with no dated history is unknown, not zero, and a confident zero
 * is the most misleading thing this screen could show.
 */
export interface PlatformMetrics {
  as_at: string
  recurring: {
    mrr: number; arr: number; paying_schools: number; in_grace: number
    /** Average revenue per PAYING school. Dividing by trials and locked accounts
     *  makes the figure drop every time a demo is set up. */
    arps: number
    basis: string
  }
  /** Live schools with licence time no invoice covers. They add nothing to MRR
   *  because nothing was billed, and the count is reported so the zero is
   *  visible rather than silent. */
  unbilled: { schools: number; note: string }
  counts: {
    paying: number; in_grace: number; on_trial: number
    locked: number; cancelled: number; archived: number
    live_total: number; students_at_paying_schools: number
  }
  conversion:
    | { measurable: false; why: string }
    | { measurable: true; trials_finished: number; converted: number; rate_pct: number; basis: string }
  churn:
    | { measurable: false; why: string }
    | { measurable: true; lost_12m: number; rate_pct: number; history_starts: string; basis: string }
  /** Returned by fn_platform_revenue since 0064 and rendered nowhere until now. */
  by_plan: {
    plan_code: string; plan_name: string; schools: number
    students: number; mrr: number
    /** What they WOULD contribute at list price. The gap is what has been given
     *  away, which is the figure 0064 was written to make visible. */
    list_mrr: number
  }[]
}

export async function platformMetrics(asAt?: string): Promise<PlatformMetrics> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_metrics', { p_as_at: asAt ?? null })
  if (error) throw new Error(error.message)
  return data as PlatformMetrics
}

/**
 * One row per month: schools, and the pupils inside them.
 *
 * Read from student_count_snapshots, which 0026 has written on every recount
 * since it shipped and which nothing had ever read. It is a daily record of the
 * customers' growth, which is the vendor's own growth.
 */
export interface GrowthPoint {
  month: string
  schools: number
  students: number
  avg_per_school: number
}

export async function platformGrowth(months = 12): Promise<GrowthPoint[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_growth', { p_months: months })
  if (error) throw new Error(error.message)
  return (data ?? []) as GrowthPoint[]
}

// ===========================================================================
// Phase 6: joining the website, the app and the console. Migration 0082.
// ===========================================================================

export interface AppRelease {
  id: string
  platform: 'windows' | 'mac' | 'linux' | 'web'
  channel: 'stable' | 'beta'
  version: string
  url: string
  /** Not optional in the database. An installer downloaded over a slow line and
   *  run on the school's front-desk computer is exactly the file somebody would
   *  want to swap, and the hash is the only thing that makes "is this the real
   *  installer?" answerable. */
  sha256: string
  size_bytes: number | null
  notes: string | null
  published_at: string
  is_current: boolean
}

export async function listReleases(limit = 50): Promise<AppRelease[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_releases', { p_limit: limit })
  if (error) throw new Error(error.message)
  return (data ?? []) as AppRelease[]
}

export async function publishRelease(input: {
  platform?: string; channel?: string; version: string
  url: string; sha256: string; sizeBytes?: number | null; notes?: string | null
}): Promise<{ release_id: string; version: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_publish_release', {
    p: {
      platform: input.platform ?? 'windows',
      channel: input.channel ?? 'stable',
      version: input.version,
      url: input.url,
      sha256: input.sha256,
      size_bytes: input.sizeBytes ?? null,
      notes: input.notes ?? null,
    },
  })
  if (error) throw new Error(error.message)
  return data as { release_id: string; version: string }
}

export async function unpublishRelease(
  releaseId: string, reason: string,
): Promise<{ is_current: boolean; note: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_unpublish_release', {
    p_release_id: releaseId, p_reason: reason,
  })
  if (error) throw new Error(error.message)
  return data as { is_current: boolean; note: string }
}

export type Audience = 'staff' | 'parents' | 'owners' | 'everyone'
export type Severity = 'info' | 'warning' | 'critical'

export interface Announcement {
  id: string
  audience: Audience
  severity: Severity
  title: string
  message: string
  starts_at: string
  /** NOT NULL in the database. A banner with no end date is still telling schools
   *  about last March's maintenance window, and a banner nobody believes takes
   *  the one that matters down with it. */
  ends_at: string
  live_now: boolean
}

export async function listAnnouncements(limit = 50): Promise<Announcement[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_announcements', { p_limit: limit })
  if (error) throw new Error(error.message)
  return (data ?? []) as Announcement[]
}

export async function announce(input: {
  audience: Audience; severity: Severity; title: string; message: string
  startsAt?: string | null; endsAt: string
}): Promise<{ announcement_id: string; live_now: boolean }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_announce', {
    p: {
      audience: input.audience, severity: input.severity,
      title: input.title, message: input.message,
      starts_at: input.startsAt ?? null, ends_at: input.endsAt,
    },
  })
  if (error) throw new Error(error.message)
  return data as { announcement_id: string; live_now: boolean }
}

export async function endAnnouncement(id: string, reason?: string | null): Promise<void> {
  const sb = requireSupabase()
  const { error } = await sb.rpc('fn_platform_end_announcement', {
    p_id: id, p_reason: reason ?? null,
  })
  if (error) throw new Error(error.message)
}

// ---------------------------------------------------------------------------
// Records left behind by a school that was deleted without its children
//
// This should never happen through the product: fn_platform_purge_school walks
// every table before it removes the school row. It happens when a school row is
// deleted by some other route with foreign keys not being enforced. A restore,
// a point-in-time recovery, or `set session_replication_role = 'replica'`, which
// is the standard advice people find when a foreign key will not let them delete
// a row.
//
// The result is not a tidy-up job. Until 0092 those rows could not be deleted at
// all: the audit trigger files an entry against the school of the row being
// written, audit_log.school_id is NOT NULL pointing at schools, and the refusal
// takes the caller's whole statement down. Seventeen tables carry that trigger.
// ---------------------------------------------------------------------------

export type OrphanRow = {
  school_id: string
  table_name: string
  row_count: number
  /** 'delete'. The school's own records. 'unlink': our ledger, which is kept. */
  treatment: 'delete' | 'unlink'
}

/**
 * A login that can sign in and belongs to no school.
 *
 * WHY THIS LIST EXISTS
 *
 * It is meant to be empty for ever, and it was not. Two schools signed up, and
 * both times the school row, the trial and the login were created and the
 * profile that attaches the login to the school was not, because the auth
 * service writes app metadata in a second statement and the trigger that reads
 * it only fired on the first. The owners could sign in, so nothing looked
 * broken from outside, and they were shown the operator's own "Not available"
 * gate because a signed-in user with no school used to be assumed to be us.
 *
 * Nothing in this console could show that. A school with a login and no profile
 * looks exactly like a school that signed up this morning and has not opened
 * the app yet, and the difference between those two is a customer lost in
 * silence.
 *
 * 0115 fixes the cause in three places at once (the trigger now fires on the
 * update, and both provisioning functions write the profile themselves if it is
 * absent). This list is the check that it stayed fixed.
 */
export interface UnattachedLogin {
  user_id: string
  email: string | null
  school_id: string
  school_name: string
  /** The role app metadata asked for, if any. Null means the school's owner. */
  asked_role: string | null
  created_at: string
}

export async function unattachedLogins(): Promise<UnattachedLogin[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_unattached_logins')
  if (error) throw new Error(error.message)
  return (data ?? []) as UnattachedLogin[]
}

/**
 * Attach one of them, using the same rule the signup trigger uses: the first
 * account of a school is its owner, a recognised role from app metadata is
 * honoured, anything else lands closed for an owner to open.
 *
 * Written to the SCHOOL's own audit trail as well as ours, because a login
 * inside a customer's data created by the vendor is exactly the kind of thing
 * the school is entitled to see a record of.
 */
export async function attachLogin(userId: string): Promise<{
  outcome: string
  school_id: string | null
  role: string | null
}> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_attach_login', { p_user: userId })
  if (error) throw new Error(error.message)
  return data as Awaited<ReturnType<typeof attachLogin>>
}

export async function orphanReport(): Promise<OrphanRow[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_orphan_report')
  if (error) throw new Error(error.message)
  return (data ?? []) as OrphanRow[]
}

/**
 * Clear what one deleted school left behind.
 *
 * Four refusals: not the operator; the id typed back wrongly; an id that still
 * has a row in `schools` (that is a live customer, and the answer is the Purge
 * button with its five checks); and referential integrity not currently switched
 * on, because deleting across a dependency graph with foreign keys off is how
 * this state was reached in the first place.
 */
export async function purgeOrphanData(schoolId: string): Promise<{
  purged: boolean
  school_id: string
  why?: string
  rows_deleted?: number
  rows_unlinked?: number
  passes?: number
  by_table?: Record<string, number>
  orphan_logins?: string[]
  logins_note?: string
  kept?: string
}> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_purge_orphan_data', {
    p_school_id: schoolId, p_confirm_id: schoolId,
  })
  if (error) throw new Error(error.message)
  return data as Awaited<ReturnType<typeof purgeOrphanData>>
}

/* --------------------------------------------------------------- discounts --
   0131. The vendor's side of the discount engine.

   Every one of these calls a SECURITY DEFINER function that checks
   is_platform_admin() itself, so nothing here is a permission boundary: it is a
   typed client for functions that refuse anybody else. */

export type DiscountKind = 'percent' | 'flat' | 'trial_days'
/** 0156: a money code lasts some billed months, until a date, or for as long as
 *  the school subscribes. 'once' is kept for trial-day codes only. */
export type DiscountDuration = 'once' | 'forever' | 'months' | 'until'

export interface DiscountCode {
  code: string
  /** What the school sees. */
  label: string
  /** Ours. Never shown to a school. */
  description: string
  kind: DiscountKind
  value: number
  duration: DiscountDuration
  duration_months: number | null
  duration_until: string | null
  redeem_from: string | null
  redeem_until: string | null
  max_redemptions: number | null
  plan_codes: string[] | null
  min_term_months: number | null
  active: boolean
  /** Made for one school; only we can give it. */
  private: boolean
  school_id: string | null
  school_name: string | null
  /** The version an edit must be made from. */
  updated_at: string
  created_at: string
  /** The offer as one sentence, written by the database so both sides agree. */
  summary: string
  /** Places taken: live redemptions, and any that have saved money. */
  seats_taken: number
  /** How many schools have ever taken it up. */
  redeemed: number
  /** How many of those are still getting something from it. */
  live: number
  /** Invoices it has come off (voided ones given back). */
  invoices: number
  total_saved: number
  /** False once anybody has redeemed it: from then on it can only be retired. */
  deletable: boolean
  /** True once redeemed: what it gives and to whom can no longer change. */
  terms_locked: boolean
}

export interface DiscountUse {
  redemption_id: string
  school_id: string | null
  school_name: string
  code: string
  label: string | null
  kind: DiscountKind
  value: number
  duration: DiscountDuration
  ends_on: string | null
  months_left: number | null
  months_total: number | null
  times_applied: number
  total_saved: number
  trial_days_added: number | null
  granted_by_kind: 'school' | 'platform'
  grant_reason: string | null
  redeemed_at: string
  redeemed_by: string | null
  removed_at: string | null
  removed_reason: string | null
  removed_by: string | null
  plan_code: string | null
  summary: string
  /** Decided by the database. 'spent' includes a code closed because it ran its course. */
  state: 'active' | 'spent' | 'expired' | 'removed' | 'trial'
}

export interface DiscountEvent {
  at: string
  event: 'created' | 'edited' | 'retired' | 'deleted' | 'applied' | 'given' | 'restored'
       | 'replaced' | 'removed' | 'refused' | 'invoiced' | 'reversed' | 'trial_extended'
  code: string | null
  school_id: string | null
  school_name: string | null
  invoice_id: string | null
  doc_no: string | null
  actor_kind: 'platform' | 'school' | 'system'
  actor: string | null
  before: Record<string, unknown> | null
  after: Record<string, unknown> | null
  reason: string | null
}

export async function listDiscounts(): Promise<DiscountCode[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_discounts')
  if (error) throw new Error(error.message)
  return (data ?? []) as DiscountCode[]
}

export async function listDiscountUsage(code?: string): Promise<DiscountUse[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_discount_usage',
    { p_code: code ?? null })
  if (error) throw new Error(error.message)
  return (data ?? []) as DiscountUse[]
}

/** Every event on a code or a school, newest first: made, edited, used, refused. */
export async function discountEvents(
  opts: { code?: string | null; schoolId?: string | null; limit?: number } = {},
): Promise<DiscountEvent[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_discount_events', {
    p_code: opts.code ?? null, p_school_id: opts.schoolId ?? null, p_limit: opts.limit ?? 200,
  })
  if (error) throw new Error(error.message)
  return (data ?? []) as DiscountEvent[]
}

/** The terms of a code, as the database reads them (snake_case keys). */
export interface DiscountTerms {
  label: string
  description: string
  kind: DiscountKind
  value: number
  duration: DiscountDuration
  duration_months?: number | null
  duration_until?: string | null
  redeem_from?: string | null
  redeem_until?: string | null
  max_redemptions?: number | null
  plan_codes?: string[] | null
  min_term_months?: 3 | 12 | null
  active?: boolean
  private?: boolean
  school_id?: string | null
}

/** Make a code. Refused if the code exists: a new code never overwrites one.
 *  A private code with no code typed gets a random ten-character one. */
export async function createDiscount(
  input: DiscountTerms & { code?: string | null },
): Promise<DiscountCode> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_create_discount', { p: input })
  if (error) throw new Error(error.message)
  return data as DiscountCode
}

/** Change a code. `expectedUpdatedAt` is the version the edit was made from;
 *  once a code is redeemed only its label, description, window, limit and
 *  switch can change. */
export async function editDiscount(
  code: string, changes: Partial<DiscountTerms>, expectedUpdatedAt: string,
): Promise<DiscountCode & { note: string | null }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_edit_discount', {
    p_code: code, p: changes, p_expected_updated_at: expectedUpdatedAt,
  })
  // The SQLSTATE travels with the sentence: 40001 is an edit made from an old
  // copy, which the form answers with "Reload it", not with an error banner.
  if (error) throw Object.assign(new Error(error.message), { code: error.code })
  return data as DiscountCode & { note: string | null }
}

/** Switch a code off for good. Schools that have it keep it. */
export async function retireDiscount(code: string, reason: string): Promise<void> {
  const sb = requireSupabase()
  const { error } = await sb.rpc('fn_platform_retire_discount', {
    p_code: code, p_reason: reason.trim() || null,
  })
  if (error) throw new Error(error.message)
}

export async function deleteDiscount(code: string): Promise<void> {
  const sb = requireSupabase()
  const { error } = await sb.rpc('fn_platform_delete_discount', { p_code: code })
  if (error) throw new Error(error.message)
}

/** Give a school a code (a deal agreed on the telephone, or a private code made
 *  for it). A reason is kept; replacing its live discount needs `replace`; a code
 *  it had before and lost is restored. Only we can take off what we gave. */
export async function grantDiscount(input: {
  schoolId: string; code: string; reason: string; replace?: boolean
}): Promise<{ code: string; restored: boolean; trial_ends_on: string | null; summary: string }> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_grant_discount', {
    p_school_id: input.schoolId, p_code: input.code,
    p_reason: input.reason.trim() || null, p_replace: input.replace ?? false,
  })
  if (error) throw new Error(error.message)
  return data as { code: string; restored: boolean; trial_ends_on: string | null; summary: string }
}

export async function revokeDiscount(schoolId: string, reason: string): Promise<void> {
  const sb = requireSupabase()
  const { error } = await sb.rpc('fn_platform_remove_discount', {
    p_school_id: schoolId, p_reason: reason,
  })
  if (error) throw new Error(error.message)
}

/**
 * Errors the app reported from schools' screens (0159, lib/errorReport.ts).
 *
 * One row per error, per build, per school, with how many times it happened.
 * Nothing a person typed is in one: the app leaves it out and the database
 * takes out anything shaped like an email address, a phone or CNIC number or
 * a login token again on arrival. The open ones come first, newest first, at
 * most 300.
 */
export interface AppError {
  id: number
  fingerprint: string
  kind: 'crash' | 'error' | 'rejection' | 'sync'
  platform: 'web' | 'android' | 'windows'
  app_version: string
  build: string
  message: string
  stack: string | null
  route: string | null
  school_id: string | null
  school_name: string | null
  role: string | null
  user_agent: string | null
  occurrences: number
  first_seen: string
  last_seen: string
  resolved_at: string | null
}

export async function platformAppErrors(includeFixed = false): Promise<AppError[]> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_app_errors', { p_include_resolved: includeFixed })
  if (error) throw new Error(error.message)
  return (data ?? []) as AppError[]
}

/**
 * "Mark fixed": the same error from the same build, at every school, since it
 * is one bug wherever it happened. Returns how many rows that closed. A repeat
 * from that build keeps counting under the fixed row (the build is still on
 * somebody's phone); from a new build it is a new row, which is the regression
 * worth seeing.
 */
export async function resolveAppError(id: number): Promise<number> {
  const sb = requireSupabase()
  const { data, error } = await sb.rpc('fn_platform_resolve_app_error', { p_error_id: id })
  if (error) throw new Error(error.message)
  return (data ?? 0) as number
}
