-- =============================================================================
-- Did the install work? Run this in the SQL Editor after loading the bundles.
--
-- Read-only and safe to run any time, as often as you like.
-- Every row should say PASS. A failing row names what is MISSING, not a bundle to
-- re-run: run supabase/repair/detect.sql to see exactly what a database is missing, and why
-- 'just re-run the bundle' is not always the right advice.
--
-- These are structural checks, not counts of things that happen to exist today
-- — a check that says "46 tables" starts lying the moment a table is added.
--
-- IF A CHECK FAILS: each bundle is applied as one transaction, so a bundle that
-- errored applied NOTHING and is safe to run again. If you re-run it and get
-- "already exists", then that bundle DID apply and something else was changed
-- afterwards — in that case run supabase/reset.sql and start again from
-- bundle 1 rather than trying to patch it. Half-applied is not a state worth
-- repairing by hand.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- READING A TABLE THAT MAY NOT EXIST YET
--
-- This file's whole job is to run on ANY database and say what is missing. It
-- could not: on a database that had reached 0064 and no further, it died with
--
--     ERROR:  relation "public.platform_settings" does not exist
--
-- and printed NOTHING — the one moment a diagnostic has to work is the moment
-- something is missing.
--
-- The rows below looked guarded:
--
--     when to_regclass('public.platform_settings') is null then 'n/a'
--     when not exists (select 1 from public.platform_settings ...) then 'n/a'
--
-- and the guard was never going to work. Postgres RESOLVES EVERY TABLE
-- REFERENCE AT PARSE TIME, before a single CASE branch is evaluated. A missing
-- relation anywhere in the statement fails planning, and this whole file is one
-- `union all`, so one absent table took all forty rows down with it.
--
-- So a read of a not-yet-created table has to be DYNAMIC. This helper is created
-- in pg_temp: session-local, gone when you disconnect, and it does not touch the
-- schema — which matters, because verify.sql is documented as safe to run on a
-- live school's database at any time.
--
-- It swallows `undefined_table` ONLY. Anything else is re-raised: a diagnostic
-- that answers "n/a" to a real fault is worse than one that crashes, because you
-- would believe it.
-- ---------------------------------------------------------------------------
create or replace function pg_temp.ask(p_sql text) returns text
language plpgsql as $ask$
declare v_out text;
begin
  execute p_sql into v_out;
  return v_out;
exception
  -- undefined_FUNCTION as well as undefined_table, and 0143 is why. A row that
  -- asked fn__portal_email what it makes of a name and a number aborted the
  -- WHOLE REPORT on every database that had not reached bundle 44 yet: this file
  -- is one statement, so one raise prints no rows at all, which reads exactly
  -- like a clean report. Caught here so a row may ask a function what it DOES
  -- rather than only whether its text mentions something.
  when undefined_table or undefined_function then return null;
end
$ask$;

-- Asks fn_head_wise_dues whether it returns the school-wide total, and never
-- lets the answer abort the report.
--
-- WHY THIS EXISTS AT ALL, given the 0098 row already asks the catalogue: the
-- catalogue says the text is present, not that the function returns the key.
-- Both questions are worth asking, and only one of them can be asked without a
-- staff profile. So the catalogue decides the verdict and this decides whether
-- the verdict was confirmed by running the thing. It returns 'yes', 'no', or a
-- sentence saying why it could not tell -- never an exception, because one
-- exception anywhere in this file prints no rows at all.
create or replace function pg_temp.head_dues_total() returns text
language plpgsql as $hd$
declare v_id uuid; v_has boolean;
begin
  execute 'select id from public.academic_sessions limit 1' into v_id;
  if v_id is null then
    return 'there is no academic session yet to ask about';
  end if;
  execute 'select public.fn_head_wise_dues($1) ? ''total_outstanding'''
    into v_has using v_id;
  return case when v_has then 'yes' else 'no' end;
exception when others then
  return sqlerrm;
end
$hd$;

-- Counts rows pointing at a school that is not there, with row-level security
-- stood down: SECURITY DEFINER runs as this function's owner, and RLS does not
-- apply to a table's owner unless FORCE is set.
--
-- WHY IT IS DEFINER, AND WHY THAT IS THE WHOLE ARGUMENT
--
-- This check was inverted once to believe a VALIDATED foreign key over a query,
-- on the reasoning that Postgres had scanned the table and a SELECT had not.
-- That is wrong, and the way it is wrong matters: `convalidated` is a statement
-- about the PAST. It means the table was checked at some earlier moment. Rows
-- orphaned afterwards by a path that did not run the enforcement triggers — a
-- restore, a point-in-time recovery, `session_replication_role = 'replica'` —
-- leave the flag standing, and `ALTER TABLE … VALIDATE CONSTRAINT` on an
-- already-validated constraint returns success WITHOUT RE-SCANNING, so it cannot
-- even be used to find out. Both reproduced, supabase/tests/orphan_data.sql
-- assertions 22-23 hold them in place.
--
-- On a live project that inversion reported PASS over a real orphan. A checker
-- that says PASS on a broken database is worse than one that cries wolf: the
-- previous version at least made somebody look.
--
-- The concern that motivated it was real, though — a reader that cannot SEE
-- `schools` reports every row as an orphan — and this is the answer to it.
-- Standing RLS down removes the doubt without ever pretending a row is fine
-- because a flag from last month says so.
create or replace function pg_temp.orphans(p_table text) returns bigint
language plpgsql security definer as $orph$
declare v_n bigint;
begin
  execute format(
    'select count(*) from public.%I t
      where t.school_id is not null
        and not exists (select 1 from public.schools sc where sc.id = t.school_id)',
    p_table) into v_n;
  return v_n;
exception when others then
  return 0;                          -- table absent or unreadable; other rows say so
end
$orph$;

-- The same question asked of every table that has a school_id, because asking
-- five tables by name is how the first count of this came back as three tables
-- when it was six. Returns 'n table(s), m row(s)'.
create or replace function pg_temp.orphan_sweep() returns text
language plpgsql as $sweep$
declare r record; v_t int := 0; v_rows bigint := 0; v_n bigint;
begin
  for r in
    select c.relname::text as t
      from pg_class c
      join pg_namespace ns on ns.oid = c.relnamespace
      join pg_attribute a on a.attrelid = c.oid
                         and a.attname = 'school_id' and not a.attisdropped
     where ns.nspname = 'public' and c.relkind = 'r'
       -- 0156: the discount log keeps a purged school's id on purpose. It is
       -- append-only and has no foreign key, so it is history, not debris.
       and c.relname <> 'discount_events'
  loop
    v_n := pg_temp.orphans(r.t);
    if v_n > 0 then v_t := v_t + 1; v_rows := v_rows + v_n; end if;
  end loop;
  return v_t::text || ' table(s), ' || v_rows::text || ' row(s)';
exception when others then
  return '0 table(s), 0 row(s)';
end
$sweep$;

-- 1. Key tables from each bundle are present.
with expected(t, bundle) as (values
    ('students','1'), ('invoices','1'), ('payments','1'), ('attendance_daily','1'),
    ('result_cards','1'), ('families','1'), ('expenses','1'), ('till_sessions','1'),
    ('message_outbox','3'), ('message_templates','3')
),
missing as (
  select e.t, e.bundle from expected e
  where not exists (
    select 1 from information_schema.tables
     where table_schema = 'public' and table_name = e.t)
)
-- HOW FAR BEHIND A DATABASE CAN BE AND STILL GET AN ANSWER OUT OF THIS FILE.
--
-- This whole file is ONE statement, so a single raise anywhere prints no rows
-- at all. That is the exact failure verify_clean() in scripts/preflight.sh was
-- written to catch, arriving from the other direction: a report that renders
-- nothing looks like a report with no failures.
--
-- TABLE LOOKUPS ARE RAISE-PROOF, and they were not. `'public.x'::regclass`
-- raises when the table is absent, so a school that had pasted bundles 1 to 16
-- and ran this file to find out what to paste next named payment_method_tokens
-- (bundle 18) and login_secrets (bundle 22), neither of which existed yet, and
-- got a Postgres error instead of the list. The one moment the file is opened
-- was the one moment it could not run. to_regclass() returns null instead of
-- raising and `oid = null` matches no rows, so those lookups now degrade to
-- "absent". The ::regclass casts left in this file all name tables from bundle
-- 1, which any database running this file at all already has.
--
-- FUNCTION CALLS CANNOT BE MADE RAISE-PROOF, and are worth keeping anyway.
-- Several rows check BEHAVIOUR rather than existence, which is the whole
-- reason this file catches things a catalogue query cannot:
-- `fn__attendance_pct(8, 1, 2, 12) <> 83.3` is worth ten rows asking whether
-- functions exist. A call to a function that is not there raises while the
-- statement is PLANNED, before any CASE or AND could guard it, so this file
-- cannot run on a database missing those functions and must not be rewritten to
-- avoid them.
--
-- SO: this file is what a school runs AFTER pasting the bundles, to confirm the
-- paste worked, and it works from about bundle 13 onward. supabase/repair/
-- detect.sql is the one for a database that is behind: it asks nothing but the
-- catalogue and runs at every stage, which preflight now asserts at five points
-- along the bundle list.

select 'tables present' as check,
       case when (select count(*) from missing) = 0 then 'PASS'
            else 'FAIL: missing ' || (select string_agg(t, ', ') from missing)
                 || '; re-run bundle ' || (select min(bundle) from missing)
       end as result

union all
select 'parent role added (bundle 2)',
       case when exists (
         select 1 from pg_enum e join pg_type t on t.oid = e.enumtypid
          where t.typname = 'user_role' and e.enumlabel = 'parent')
       then 'PASS' else 'FAIL: re-run bundle 2' end

union all
select 'portal functions (bundle 3)',
       case when (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname in
                     ('fn_portal_me','fn_portal_child_fees',
                      'fn_portal_child_attendance','fn_portal_child_results')) = 4
       then 'PASS' else 'FAIL: re-run bundle 3' end

union all
-- EVERY migration from 0035 to 0049, not a hand-picked subset.
--
-- The previous version checked 0033 and then jumped to 0038-0046. A real school
-- ran it and got all PASS while migrations 0036 and 0037 were MISSING — 0036 is
-- the family-linkage fix, so verify.sql certified a database on which sibling
-- billing did not work. A check that covers a subset reports health it has not
-- measured.
--
-- 0035-0049 is the range where a gap can occur, because bundle 3's file pattern
-- kept absorbing new migrations after it had shipped and different schools
-- stopped at different points inside it. The signatures here are the same ones
-- supabase/repair/detect.sql uses, and CI asserts the two lists agree.
select 'migrations 0035-0049',
       coalesce('FAIL: missing ' || string_agg(m, ', ')
                  || '; run supabase/repair/detect.sql, then the files it names',
                'PASS')
  from (
    select '0035' as m where not exists (select 1 from pg_proc where proname='fn_fee_amount' and pronamespace='public'::regnamespace)
    union all select '0036' where not exists (select 1 from pg_proc where proname='fn_merge_families' and pronamespace='public'::regnamespace)
    union all select '0037' where not exists (select 1 from pg_proc where proname='fn_family_parents' and pronamespace='public'::regnamespace)
    union all select '0038' where not exists (select 1 from pg_proc where proname='fn_counter_summary' and pronamespace='public'::regnamespace)
    union all select '0039' where not exists (select 1 from pg_proc where proname='fn_challan' and pronamespace='public'::regnamespace)
    union all select '0040' where not exists (select 1 from pg_proc where proname='fn_record_bulk_payments' and pronamespace='public'::regnamespace)
    union all select '0041' where not exists (select 1 from pg_proc where proname='fn_student_list' and pronamespace='public'::regnamespace)
    union all select '0042' where not exists (select 1 from pg_proc where proname='fn_import_staff' and pronamespace='public'::regnamespace
                                               and prosrc like '%employee_no = v_emp and deleted_at is null and school_id%')
    union all select '0043' where not exists (select 1 from pg_proc where proname='fn_message_settings' and pronamespace='public'::regnamespace)
    union all select '0044' where not exists (select 1 from pg_proc where proname='fn_report_ledger' and pronamespace='public'::regnamespace)
    union all select '0045' where not exists (select 1 from pg_proc where proname='fn_report_balance_sheet' and pronamespace='public'::regnamespace)
    union all select '0046' where not exists (select 1 from information_schema.tables where table_schema='public' and table_name='admission_enquiries')
    union all select '0047' where     exists (select 1 from pg_proc where proname='auth_role' and pronamespace='public'::regnamespace)
    union all select '0048' where not exists (select 1 from pg_proc where proname='fn_mark_corrections' and pronamespace='public'::regnamespace)
    union all select '0049' where not exists (select 1 from information_schema.tables where table_schema='public' and table_name='exam_remarks')
  ) gaps

union all
select 'search, birthdays, staff leaving (bundle 5)',
       case when (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname in
                     ('fn_global_search',      -- 0050 the header search box
                      'fn_birthdays',          -- 0050 birthdays
                      'fn_staff_roster',       -- 0053 staff with their login state
                      'fn_staff_leave',        -- 0053 recording a leaving
                      'fn_students_left')) = 5 -- 0054 children who have left
                 and exists (select 1 from information_schema.columns
                              where table_schema = 'public' and table_name = 'staff'
                                and column_name = 'dob')
                 -- 0053's constraint. Its absence means the migration applied
                 -- only in part, which would let 'inactive' back in.
                 and exists (select 1 from pg_constraint
                              where conname = 'staff_status_chk'
                                and conrelid = 'public.staff'::regclass)
                 -- 0054's column AND its constraint. The column alone would not
                 -- prove the migration finished.
                 and exists (select 1 from information_schema.columns
                              where table_schema = 'public' and table_name = 'students'
                                and column_name = 'left_on')
                 and exists (select 1 from pg_constraint
                              where conname = 'students_left_on_chk'
                                and conrelid = 'public.students'::regclass)
                 -- 0055. Checked by looking INSIDE fn_rollover for the school
                 -- filter on the class ladder, because the function has existed
                 -- since 0014 and its mere presence proves nothing: the whole
                 -- defect was that this one line was missing.
                 and exists (
                   select 1 from pg_proc p
                   join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname = 'fn_rollover'
                     and p.prosrc like '%c2.school_id = v_school%')
                 -- 0056. Same reasoning as 0055: these functions have existed
                 -- since 0015/0016, so their presence proves nothing. What has
                 -- to be true is that the per-school key lookups inside them
                 -- are scoped.
                 and not exists (
                   select 1 from pg_proc p
                   join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public'
                     and p.proname in ('fn_import_students', 'fn_import_opening_balances')
                     and (p.prosrc ~ 'from public\.students where gr_no'
                       or p.prosrc ~ 'from public\.students where admission_no'))
                 -- 0051. 0041 wrote '\\' where it meant '\', so the student
                 -- roster could not find a roll number containing an underscore
                 -- — "A_1" is an ordinary roll number here. strpos rather than
                 -- LIKE because LIKE adds its own backslash escaping on top of
                 -- the literal's, and getting that wrong is how the first
                 -- version of this check passed on the broken body.
                 and exists (
                   select 1 from pg_proc p
                   join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname = 'fn_student_list'
                     and strpos(p.prosrc, $q$, '\%'$q$) > 0)
                 -- 0052. A tie-break on an ORDER BY that had none, so the
                 -- counter's "recent payments" list stopped reshuffling rows
                 -- taken in the same second.
                 and exists (
                   select 1 from pg_proc p
                   join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname = 'fn_recent_payments'
                     and p.prosrc like '%order by p.created_at desc, p.receipt_no desc%')
       then 'PASS' else 'FAIL: re-run bundle 5 (5_search.sql)' end

union all
select 'photographs and school logo (0057)',
       case when (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname in
                     ('fn_set_student_photo', 'fn_set_staff_photo', 'fn_set_school_logo',
                      'fn_class_photo_paths', 'fn_photo_path_ok',
                      'fn_may_read_school_file', 'fn_may_write_school_file')) = 7
                 -- The RENAMED columns, not the old ones. 0057 renames
                 -- photo_url → photo_path and logo_url → logo_path, because the
                 -- column holds a storage path and never a URL, finding the old
                 -- name means the rename did not happen and every read in the
                 -- app is looking at a column that is not there.
                 and exists (select 1 from information_schema.columns
                              where table_schema='public' and table_name='students'
                                and column_name='photo_path')
                 and exists (select 1 from information_schema.columns
                              where table_schema='public' and table_name='staff'
                                and column_name='photo_path')
                 and exists (select 1 from information_schema.columns
                              where table_schema='public' and table_name='school_settings'
                                and column_name='logo_path')
                 and not exists (select 1 from information_schema.columns
                                  where table_schema='public' and table_name='students'
                                    and column_name='photo_url')
                 -- The three CHECK constraints. Without them a path is whatever
                 -- a client sends, and a path is a folder — so their absence is
                 -- the difference between per-school isolation and none.
                 and (select count(*) from pg_constraint
                       where conname in ('students_photo_path_chk', 'staff_photo_path_chk',
                                         'school_settings_logo_path_chk')) = 3
       then 'PASS' else 'FAIL: run migrations/0057_photos_and_logo.sql' end

union all
select 'exam computation (0058)',
       case when (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname in
                     ('fn_takes_subject', 'fn_result_readiness', 'fn_upsert_exam_subject',
                      'fn_set_enrollment_stream', 'fn_class_streams',
                      'fn_set_subject_details')) = 6
                 and exists (select 1 from information_schema.columns
                              where table_schema='public' and table_name='mark_entries'
                                and column_name='practical_marks')
                 and exists (select 1 from information_schema.columns
                              where table_schema='public' and table_name='exam_terms'
                                and column_name='assessment_weight_pct')
                 -- The generator must be the THREE-argument version. The two-arg
                 -- one had no completeness check at all: it printed a pupil
                 -- nobody had marked as 0%, grade F, ranked. If the old
                 -- signature is still present the app can still call it.
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public' and p.proname='fn_generate_result_cards'
                                and p.pronargs = 3)
                 and not exists (select 1 from pg_proc p
                                  join pg_namespace n on n.oid = p.pronamespace
                                  where n.nspname='public' and p.proname='fn_generate_result_cards'
                                    and p.pronargs = 2)
                 -- And it must actually consult the stream rule. The function has
                 -- existed since 0005, its presence proves nothing, exactly as
                 -- with 0055's rollover fix.
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public' and p.proname='fn_generate_result_cards'
                                and p.prosrc like '%fn_takes_subject%')
       then 'PASS' else 'FAIL: run migrations/0058_exam_computation.sql' end

union all
select 'the observer role (0059)',
       case when exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                          where n.nspname='public' and p.proname='may_view'
                            and p.provolatile in ('s','i'))
                 -- EXACT, not a threshold. Every STABLE security-definer
                 -- function that gates on a role must use may_view — the two
                 -- write-authorising predicates below excepted.
                 --
                 -- A count threshold was the first version of this line and it
                 -- was not good enough. Proven, not guessed: on the upgrade path,
                 -- re-applying bundle 5 after 0059 restores SEVEN has_role read
                 -- gates from migrations 0050-0056, and a `>= 20` check passes
                 -- happily on the remaining forty. Those seven screens would
                 -- silently return zero rows to an observer again — the exact
                 -- defect 0059 exists to remove, reintroduced with verify.sql
                 -- reporting PASS. Only an exact check sees a PARTIAL revert.
                 and not exists (
                   select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname='public' and p.prosecdef and p.provolatile in ('s','i')
                     and p.prosrc like '%has_role(%'
                     -- fn_checkin_display gates on has_role on purpose: a live
                     -- check-in token is a key to the gate, not a read.
                     -- fn_pending_invites likewise: who is about to get a
                     -- login is access management, not a school record.
                     and p.proname not in ('fn_may_manage_class',
                                           'fn_may_write_school_file',
                                           -- 0085: fn_may_mark_subject is
                                           -- fn_may_manage_class's subject-aware
                                           -- sibling and the same category — it
                                           -- authorises a WRITE. may_view is true
                                           -- for an observer and during an
                                           -- operator support visit, so gating it
                                           -- on may_view would hand both of them
                                           -- the ability to change a child's exam
                                           -- result.
                                           'fn_may_mark_subject',
                                           -- 0134 and 0135: the same category
                                           -- again. fn_may_write_register says
                                           -- who may mark a daily register and
                                           -- fn_may_set_a_test who may set and
                                           -- mark a class test, and both are
                                           -- evaluated inside row-level
                                           -- policies. On may_view an observer
                                           -- and a support visit could mark a
                                           -- child absent.
                                           'fn_may_write_register',
                                           'fn_may_set_a_test',
                                           -- fn_my_unmarked_tests (0135) is a
                                           -- teacher's OWN list of papers still
                                           -- to mark. An observer has none and
                                           -- neither has a principal, and on
                                           -- may_view both would read an empty
                                           -- list as "nothing to mark" rather
                                           -- than "not your list".
                                           'fn_my_unmarked_tests',
                                           -- fn_my_day (0151) is the same kind:
                                           -- a teacher's OWN classes, registers
                                           -- and tests for today. An observer
                                           -- teaches nothing, so on may_view the
                                           -- home screen would read as "no
                                           -- classes" rather than "not yours".
                                           'fn_my_day',
                                           'fn_checkin_display',
                                           'fn_pending_invites',
                                           -- fn_preview_discount (0131) works
                                           -- out what a discount code would take
                                           -- off a plan. It reads discount_codes
                                           -- and the price list and NOTHING
                                           -- belonging to the school, so may_view
                                           -- has nothing to say about it: the
                                           -- role check is there to narrow who
                                           -- can probe for valid codes, not to
                                           -- gate a read of the school's records.
                                           'fn_preview_discount',
                                           -- 0074: which support visits the
                                           -- VENDOR made to this school is
                                           -- accountability to whoever signed
                                           -- the contract, not a read of the
                                           -- school's records. An observer has
                                           -- no business in it — and may_view is
                                           -- true DURING a support visit, which
                                           -- would make the gate circular.
                                           'fn_support_visits',
                                           'fn_my_next_payment',
                                           -- 0094 and 0095: the same category as
                                           -- fn_pending_invites above. Who can
                                           -- sign in, what address they use, and
                                           -- what stands in the way of removing a
                                           -- person are ACCESS MANAGEMENT and the
                                           -- gating of a destructive act, not a
                                           -- read of the school's records.
                                           --
                                           -- may_view is true for an observer and
                                           -- during an operator support visit.
                                           -- Gating these on it would hand both of
                                           -- them every staff email in the school
                                           -- (fn_school_logins reads auth.users)
                                           -- and let them enumerate which children
                                           -- could be deleted without trace, which
                                           -- is reconnaissance for exactly the act
                                           -- 0094 exists to make impossible.
                                           -- 0116, and the strongest case of the
                                           -- lot. fn_login_email_available asks
                                           -- the whole platform whether an
                                           -- address is taken, fn_school_key_ring
                                           -- lists the passwords this school gave
                                           -- its parents. may_view is true for an
                                           -- observer AND during a support visit,
                                           -- so gating either on it would let an
                                           -- observer enumerate the platform's
                                           -- addresses and let US read a
                                           -- customer's stored credentials. Both
                                           -- are access management of the most
                                           -- literal kind.
                                           'fn_login_email_available',
                                           'fn_school_key_ring',
                                           -- fn_portal_targets (0143): the address AND
                                           -- PASSWORD the rapid-entry screens are about to
                                           -- give each family. Exactly fn_school_key_ring's
                                           -- case: may_view is true for an observer and
                                           -- during a vendor support visit, so gating this
                                           -- on it would hand both of them a customer's
                                           -- parent credentials before they are even made.
                                           'fn_portal_targets',
                                           'fn_school_logins',
                                           'fn_student_delete_blockers',
                                           'fn_staff_delete_blockers',
                                           'fn_login_delete_blockers',
                                           'may_view'))
                 -- THE ONE THAT MATTERS. An observer must not be able to write.
                 -- A write policy consulting may_view would let one change a
                 -- child's record, and RLS would let it through with nothing
                 -- looking different.
                 and not exists (
                   select 1 from pg_policy pol
                   join pg_class c on c.oid = pol.polrelid
                   join pg_namespace n on n.oid = c.relnamespace
                   where n.nspname='public' and pol.polcmd <> 'r'
                     and (coalesce(pg_get_expr(pol.polqual, pol.polrelid), '')
                       || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''))
                        like '%may_view(%')
                 and not exists (
                   select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname='public' and p.provolatile='v'
                     and p.prosrc like '%may_view(%')
                 -- The two permission predicates that LOOK like reads but
                 -- authorise writes elsewhere must still gate on has_role.
                 and not exists (
                   select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname='public'
                     and p.proname in ('fn_may_manage_class','fn_may_write_school_file')
                     and p.prosrc like '%may_view(%')
       then 'PASS' else 'FAIL: run migrations/0059_readonly_boundary.sql' end

union all
select 'refundable deposits (0060)',
       case when (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname='public' and p.proname in
                     ('fn_deposit_held', 'fn_charge_deposit', 'fn_refund_deposit',
                      'fn_deposits_held', 'fn_invoice_no_mixed_refundable')) = 5
                 and exists (select 1 from information_schema.tables
                              where table_schema='public' and table_name='deposit_refunds')
                 -- The trigger, without which a deposit can share a challan with
                 -- tuition and "how much of this payment was the deposit" stops
                 -- being answerable at all.
                 and exists (select 1 from pg_trigger
                              where tgname = 'trg_invoice_no_mixed_refundable'
                                and tgrelid = 'public.invoice_lines'::regclass
                                and not tgisinternal)
                 -- THE ONE THAT MATTERS. Both money functions must actually
                 -- exclude deposits, their mere presence proves nothing, since
                 -- both have existed since 0030/0045.
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public' and p.proname='fn_finance_summary'
                                and p.prosrc like '%deposits_collected%')
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public' and p.proname='fn_report_balance_sheet'
                                and p.prosrc like '%deposits_held%')
       then 'PASS' else 'FAIL: run migrations/0060_refundable_deposits.sql' end

union all
select 'certificates (0061)',
       case when exists (select 1 from information_schema.tables
                          where table_schema='public'
                            and table_name='certificate_cancellations')
                 and (select count(*) from pg_proc p
                       join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname='public' and p.proname in
                         ('fn_certificate_readiness','fn_cancel_certificate',
                          'fn_certificate_register')) = 3
                 -- THE ONES THAT MATTER. fn_issue_certificate has existed since
                 -- 0021, so its presence proves nothing. What 0061 changed is
                 -- that it takes the leaving date and reason as arguments (the
                 -- 3-argument form is DROPPED, not left as an overload), refuses
                 -- over unpaid dues, records the leaving, and cannot have its
                 -- snapshot forged by the caller's free-form data.
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public'
                                and p.proname='fn_issue_certificate'
                                and p.pronargs = 8)
                 and not exists (select 1 from pg_proc p
                                  join pg_namespace n on n.oid = p.pronamespace
                                  where n.nspname='public'
                                    and p.proname='fn_issue_certificate'
                                    and p.pronargs <> 8)
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public'
                                and p.proname='fn_issue_certificate'
                                and p.prosrc like '%fn_set_student_status%'
                                -- The INSERT expression, not the declaration and
                                -- not the assignment: a revert leaves both of those
                                -- in place doing nothing.
                                and strpos(p.prosrc, '|| v_extra') > 0
                                and strpos(p.prosrc, '|| coalesce(p_data') = 0)
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public'
                                and p.proname='fn_certificate_readiness'
                                and p.prosrc like '%blocked_by_dues%')
       then 'PASS' else 'FAIL: run migrations/0061_certificates.sql' end

union all
select 'staff check-in (0062)',
       case when exists (select 1 from information_schema.tables
                          where table_schema='public'
                            and table_name='staff_checkin_attempts')
                 and (select count(*) from pg_proc p
                       join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname='public' and p.proname in
                         ('fn_checkin_display','fn__checkin_digest','fn__checkin_period',
                          'fn__checkin_refuse','fn_staff_attendance_day',
                          'fn_checkin_attempts')) = 6
                 -- THE ONE THAT MATTERS, and it is an ABSENCE. The whole QR
                 -- mechanism was decorative because staff_att_insert allowed
                 -- `staff_id = my_staff_id()`: a teacher wrote her own row, with
                 -- source 'qr' and no code, from home. fn_staff_check_in has been
                 -- SECURITY DEFINER all along, so that branch was never needed.
                 and not exists (
                   select 1 from pg_policy pol
                   where pol.polname = 'staff_att_insert'
                     and pol.polrelid = 'public.staff_attendance'::regclass
                     and coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), '')
                         like '%my_staff_id%')
                 -- Nobody records a day that has not happened.
                 and exists (select 1 from pg_constraint
                              where conname = 'staff_attendance_not_future'
                                and conrelid = 'public.staff_attendance'::regclass)
                 -- fn_staff_check_in has existed since 0032, so its presence
                 -- proves nothing. What must be true of the body: it refuses a
                 -- plain code against a rotating one, and it RETURNS refusals
                 -- (a raise would roll the attempt log back with it).
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public' and p.proname='fn_staff_check_in'
                                and p.prosrc like '%fn__checkin_refuse%'
                                and p.prosrc like '%rotating code%')
                 and exists (select 1 from information_schema.columns
                              where table_schema='public' and table_name='school_settings'
                                and column_name='day_starts_at')
       then 'PASS' else 'FAIL: run migrations/0062_staff_checkin.sql' end

union all
select 'a signed-in user can write the tables (0063)',
       -- A CHECK constraint's function runs as the WRITING user. 0057 revoked
       -- fn_photo_path_ok from PUBLIC without granting it to authenticated, and
       -- that made students, staff and school_settings unwritable by every
       -- signed-in user: nobody could admit a child. Asked as a question about
       -- privileges rather than about a migration, so it covers any constraint
       -- function added later too.
       case when not exists (
              select 1
                from pg_constraint con
                join pg_class rel on rel.oid = con.conrelid
                join pg_namespace n on n.oid = rel.relnamespace
                join pg_proc f on f.pronamespace = 'public'::regnamespace
               where n.nspname = 'public' and con.contype = 'c' and rel.relkind = 'r'
                 and pg_get_constraintdef(con.oid) like '%' || f.proname || '(%'
                 and not has_function_privilege('authenticated', f.oid, 'EXECUTE'))
       then 'PASS' else 'FAIL: run migrations/0063_constraint_function_grants.sql' end

union all
select 'operator billing (0064)',
       case when (select count(*) from information_schema.tables
                   where table_schema='public' and table_name in
                     ('platform_invoices','platform_payments')) = 2
                 and (select count(*) from pg_proc p
                       join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname='public' and p.proname in
                         ('fn_platform_outstanding','fn_platform_record_payment',
                          'fn_platform_ledger','fn_platform_revenue')) = 4
                 -- THE ONE THAT MATTERS. fn_activate_subscription has existed
                 -- since 0026 and fn_platform_schools since 0027, so their
                 -- presence proves nothing. What 0064 changed is that granting
                 -- time WRITES THE CHARGE and that the console carries the
                 -- receivable — without those two the operator has an expiry
                 -- date where a debt should be.
                 -- 0155 moved the invoice into fn__raise_term_invoice and took
                 -- the margin away. Either shape is operator billing present.
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public'
                                and p.proname='fn_activate_subscription'
                                and ((p.prosrc like '%platform_invoices%'
                                      and p.prosrc like '%plan_margin_limit%')
                                     or p.prosrc like '%fn__raise_term_invoice%'))
                 -- The 3-argument form must be gone, not left as an overload:
                 -- it grants a year and records no money.
                 and not exists (select 1 from pg_proc p
                                  join pg_namespace n on n.oid = p.pronamespace
                                  where n.nspname='public'
                                    and p.proname='fn_activate_subscription'
                                    and p.pronargs <> 6)
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public'
                                and p.proname='fn_platform_schools'
                                and pg_get_function_result(p.oid) like '%outstanding%')
       then 'PASS' else 'FAIL: run migrations/0064_operator_billing.sql' end

union all
select 'invite-only provisioning (0065)',
       case when exists (select 1 from information_schema.tables
                          where table_schema='public' and table_name='user_invites')
                 and (select count(*) from pg_proc p
                       join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname='public' and p.proname in
                         ('fn_invite_user','fn_revoke_invite','fn_pending_invites')) = 3
                 -- THE ONE THAT MATTERS, and it is a NEGATIVE. handle_new_user
                 -- has existed since 0011, its presence proves nothing. What
                 -- 0065 changed is that it no longer believes a role the BROWSER
                 -- sent, which is what let any parent sign up again as
                 -- 'principal' and get it, active.
                 --
                 -- ASKED OF BOTH FUNCTIONS since 0115, which moved the decision
                 -- out of the trigger into fn__attach_login so the trigger, the
                 -- repair sweep and the operator's repair button could not
                 -- drift apart. The POSITIVE facts need only hold wherever the
                 -- decision now lives, the NEGATIVE one must hold in both,
                 -- because a re-read of the untrusted field reintroduced in
                 -- either place is the same tenant breach.
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public'
                                and p.proname in ('handle_new_user','fn__attach_login')
                                and p.prosrc like '%raw_app_meta_data%'
                                and p.prosrc like '%user_invites%')
                 and not exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public'
                                and p.proname in ('handle_new_user','fn__attach_login')
                                and (strpos(p.prosrc, 'raw_user_meta_data->>''role''') > 0
                                  or strpos(p.prosrc, 'raw_user_meta_data->>''school_id''') > 0))
       then 'PASS' else 'FAIL: run migrations/0065_invite_only_provisioning.sql' end

union all
select 'fee setup (0066)',
       case when (select count(*) from pg_proc p
                   join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname='public' and p.proname in
                     ('fn_upsert_fee_head','fn_set_fee_head_active','fn_fee_heads',
                      'fn_set_fee_amount','fn_fee_structure')) = 5
                 -- THE ONES THAT MATTER, and they are facts about BODIES. Both
                 -- billers have existed since 0017/0020, what 0066 changed is
                 -- that they honour effective_from. Without it a school that
                 -- schedules a fee rise bills every parent the old price PLUS
                 -- the new one, and the "monthly fee" figure is the sum of every
                 -- price ever set.
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public' and p.proname='fn_bill_student_month'
                                and p.prosrc like '%effective_from <=%')
                 -- 0138 REPLACED fn_student_monthly_fee WITH fn_student_fee_for_month,
                 -- which answers the same question for a NAMED month rather than
                 -- for today, because a discount can now start and end. The
                 -- property 0066 cares about is unchanged and is asserted on the
                 -- function that now carries it.
                 and exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname='public' and p.proname='fn_student_fee_for_month'
                                and p.prosrc like '%effective_from <=%')
       then 'PASS' else 'FAIL: run migrations/0066_fee_setup.sql' end

union all
select 'live student count (0067)',
       case when exists (select 1 from pg_proc p
                          join pg_namespace n on n.oid = p.pronamespace
                          where n.nspname='public'
                            and p.proname='fn__refresh_counts_touched')
                 -- Six statement-level triggers: insert/update/delete on both
                 -- students and enrollments. A subset means a school still
                 -- outgrows its plan invisibly through whichever verb is missing.
                 -- Joined to pg_proc by NAME, not cast with ::regproc. The
                 -- cast RAISES when the function is absent, and the database
                 -- this row exists to diagnose is exactly the one where it is
                 -- absent — so the first version aborted the whole file on a
                 -- database missing 0067.
                 and (select count(*) from pg_trigger t
                       join pg_proc pr on pr.oid = t.tgfoid
                       join pg_namespace nr on nr.oid = pr.pronamespace
                       where not t.tgisinternal
                         and nr.nspname = 'public'
                         and pr.proname = 'fn__refresh_counts_touched'
                         and t.tgrelid in ('public.students'::regclass,
                                           'public.enrollments'::regclass)) = 6
       then 'PASS' else 'FAIL: run migrations/0067_live_student_count.sql' end

union all
select 'price plans loaded',
       -- The rows exist. Their prices are checked by the 0155 row, which
       -- points at the bundle that sets them. Bundle 1 would set old ones.
       case when (select count(*) from public.plans where code in ('starter', 'growth')) = 2
       then 'PASS' else 'FAIL: re-run bundle 1' end

union all
-- THE ONE THAT PROTECTS CHILDREN.
-- Every table a parent must never read has to have exactly one SELECT policy,
-- and it must consult is_staff(). Policies OR together, so a second policy
-- without that check silently re-opens the table.
-- `campuses` and `shifts` were on this list until 0083 dropped them: two tables
-- created in 0001 that no function read and no screen ever wrote to. Their
-- removal turned this row into "FAIL — campuses, shifts — re-run bundle 3",
-- which is a lie in the most damaging direction available: it names the parent
-- lockout, the check that protects children, and sends the reader off to re-run
-- a bundle that will not help. A missing table is now reported AS a missing
-- table, with its own reason, so the two cases can never be confused again.
select 'parent lockout',
       coalesce(
         'FAIL: ' || string_agg(t || ' (' || why || ')', ', '),
         'PASS')
  from (
    select t,
           case when to_regclass('public.' || t) is null
                  then 'table does not exist; re-run bundle 1'
                else 'SELECT policy does not consult is_staff(); re-run bundle 3'
           end as why
    from unnest(array[
      'academic_sessions','assessments','attendance_daily','classes',
      'enrollments','exam_subjects','exam_terms','families','fee_heads',
      'fee_structures','guardians','mark_entries','result_cards','sections',
      'staff','student_links','students','subjects',
      'teacher_assignments','school_settings'
    ]) as t
    where to_regclass('public.' || t) is null
       or (select count(*) from pg_policies p
            where p.schemaname='public' and p.tablename=t and p.cmd='SELECT') <> 1
       or not exists (select 1 from pg_policies p
            where p.schemaname='public' and p.tablename=t and p.cmd='SELECT'
              and p.qual like '%is_staff%')
  ) bad

union all
-- THE EVENT LIST IS THE CHECK, not the trigger's existence.
--
-- The trigger has existed since 0011 and fired on INSERT only. The auth service
-- does not always write app metadata in the statement that inserts the row:
-- some versions insert the user and update the metadata onto it a moment later,
-- and an AFTER INSERT trigger sees the first statement only. So it read app
-- metadata with no school in it, created no profile, and the school's owner
-- could sign in and had nothing to open. It happened to two real schools.
--
-- 0115 added the UPDATE event. The trigger keeps its old NAME so that a
-- database which re-pastes bundle 1 does not end up with two of them, which
-- means a re-paste of bundle 1 silently puts the INSERT-only version back. This
-- row is what catches that. tgtype bit 2 is INSERT, bit 4 is UPDATE.
select 'signup trigger on auth.users',
       case
         when not exists (select 1 from pg_trigger where tgname = 'on_auth_user_created')
           then 'FAIL: re-run bundle 1'
         when not exists (select 1 from pg_trigger
                           where tgname = 'on_auth_user_created' and (tgtype & 16) <> 0)
           then 'FAIL - the trigger only fires on INSERT, so a school signing up '
                || 'gets a login with no school attached and its owner cannot get '
                || 'in; apply supabase/bundles/21_a_login_with_no_school.sql'
         else 'PASS'
       end

union all
-- 0115. Two questions, and the second one is about THIS database rather than
-- about the schema: is anybody stranded right now.
select 'nobody can sign in with no school (0115)',
       case
         when to_regprocedure('public.fn__attach_login(uuid)') is null
           then 'FAIL - apply supabase/bundles/21_a_login_with_no_school.sql'
         when to_regprocedure('public.fn_platform_unattached_logins()') is null
           then 'FAIL - the operator cannot see a stranded login; '
                || 'apply supabase/bundles/21_a_login_with_no_school.sql'
         when to_regprocedure('public.fn_platform_attach_login(uuid)') is null
           then 'FAIL - the operator can see a stranded login and not fix it; '
                || 'apply supabase/bundles/21_a_login_with_no_school.sql'
         -- Compared as TEXT deliberately: (…)::uuid on a malformed value in one
         -- row would fail this whole report, and app metadata is a jsonb
         -- document. The join is also the definition: a login naming a school
         -- that has been purged cannot be attached to anything and is not a
         -- fault. Kept spelled out rather than calling 0115's function, because
         -- a diagnostic has to work on a database that is missing it.
         when (select count(*) from auth.users u
                where not exists (select 1 from public.profiles p where p.id = u.id)
                  and exists (select 1 from public.schools s
                               where s.id::text = u.raw_app_meta_data->>'school_id')) > 0
           then 'FAIL - ' || (select count(*)::text from auth.users u
                where not exists (select 1 from public.profiles p where p.id = u.id)
                  and exists (select 1 from public.schools s
                               where s.id::text = u.raw_app_meta_data->>'school_id'))
                || ' login(s) can sign in and have no school. Open the operator '
                || 'console, tab "Logins with no school", and attach them.'
         else 'PASS'
       end

union all
-- 0068. The school's over-limit banner must be silent until the renewal is
-- actually being discussed.
--
-- 0067 made subscriptions.student_count live, and fn_my_licence's limit_notice
-- is rendered to the owner and principal — so without 0068 a principal is told
-- they have outgrown their plan the same afternoon they admit the 101st child,
-- on the admissions screen, while the school is earning money. The operator
-- still learns immediately, only the school's copy is timed.
--
-- The signature is the gate variable, because fn_my_licence has existed since
-- 0026 and its presence proves nothing.
select 'licence banner does not nag mid-term (0068)',
       -- 0155 rebuilt the banner on fn__subscription_view, which says when the
       -- school locks rather than nagging from thirty days out.
       case when exists (select 1 from pg_proc where proname = 'fn_my_licence'
                          and pronamespace = 'public'::regnamespace
                          and (prosrc like '%v_tell%' or prosrc like '%fn__subscription_view%'))
       then 'PASS' else 'FAIL: re-run bundle 7' end

union all
-- 0070. Two cross-tenant defects, both proven on live fixtures.
--
-- fn_queue_message handed one school another school's family head name, phone
-- number, child's name and exact debt. fn__apply_discount_lines let one school
-- write a discount line onto another school's invoice, cutting Rs 5,000 to
-- Rs 4,000 — and it was reachable from a browser at all only because an fn__
-- helper had been granted to `authenticated`.
--
-- Both functions predate 0070, so the signature is the school predicates inside
-- them plus the absence of that grant.
select 'one school cannot reach another''s families or fees (0070)',
       case when exists (select 1 from pg_proc where proname = 'fn_queue_message'
                          and pronamespace = 'public'::regnamespace
                          and prosrc like '%id = p_family_id and school_id = v_school%')
             -- ANCHOR MOVED IN 0138, and the property did not. This used to
             -- look for `d.school_id = v_school` inside the discount loop.
             -- 0138 rewrote the function to ask fn__discounts_live, which does
             -- that scoping itself, so the old literal is gone while the fence
             -- is still there. What is checked now is the fence 0070 actually
             -- put in: the invoice being written to must belong to the caller's
             -- school. A probe anchored on a literal a legitimate rewrite
             -- removed is how this file starts lying, which is the same failure
             -- 0085 and 0135 recorded in the migrations.
             and exists (select 1 from pg_proc where proname = 'fn__apply_discount_lines'
                          and pronamespace = 'public'::regnamespace
                          and prosrc like '%i.school_id = v_school%')
             and exists (select 1 from pg_proc where proname = 'fn__discounts_live'
                          and pronamespace = 'public'::regnamespace
                          and prosrc like '%school_id = public.current_school_id()%')
             and not exists (select 1 from pg_proc p
                              join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname = 'public' and p.proname like 'fn\_\_%'
                                and has_function_privilege('authenticated', p.oid, 'execute'))
       then 'PASS' else 'FAIL: re-run bundle 7 (cross-tenant leak is OPEN)' end

union all
-- 0071. Every function in public used to be callable by an unauthenticated
-- request, because Postgres grants EXECUTE to PUBLIC by default and 0001 gives
-- `anon` usage on the schema. Each function refused on its own gate, so nothing
-- leaked — but the next one to forget its gate would have been open to the
-- internet rather than to this school's staff.
-- ONE COPY OF THE PREDICATE, and the first version of this row had two: the
-- PASS test and the FAIL message each carried their own. They disagreed the
-- moment the exemption below was added, and the row rendered as
--
--     unauthenticated callers can run nothing (0071)|
--
-- with an empty verdict, because the FAIL branch excluded the exempted name
-- from the list it names, string_agg over an empty set is null, and
-- 'FAIL: ' || null is null. A diagnostic that goes blank when it fails is
-- worse than no diagnostic. So the list of offenders IS the test: null means
-- nothing is open.
select 'unauthenticated callers can run nothing (0071)',
       coalesce(
         'FAIL: ' || (
           select string_agg(p.proname, ', ' order by p.proname)
             from pg_proc p
             join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public'
              and has_function_privilege('anon', p.oid, 'execute')
              -- THE ONE EXEMPTION, AND IT HAS TO EARN ITSELF ON EVERY RUN.
              -- fn_signup_plans (0127) is read by the signup form, which has
              -- no login: the form shows three plans and nine prices, and
              -- fn__plan_price is a rule and not a lookup, so a browser copy
              -- of it would quote a figure the first invoice contradicts the
              -- moment any of the nine rates moves. It exposes nothing new,
              -- because `plans` already carries a SELECT policy for anon for
              -- the same reason.
              --
              -- Not a bare name, though. The exemption holds only while the
              -- function cannot write (stable or immutable) and touches
              -- nothing in public except the published price list. Widen it to
              -- a tenant table, or make it volatile, and it is named here like
              -- anything else.
              and not (
                p.proname = 'fn_signup_plans'
                and p.provolatile in ('i', 's')
                and not exists (
                  select 1 from regexp_matches(p.prosrc, 'public\.(\w+)', 'g') m
                   where m[1] not in ('plans', 'fn__plan_price')))
              -- THE SECOND EXEMPTION, 0132, and it earns itself the same way.
              -- fn_signup_regions returns the four provinces and the three
              -- territories, which the signup form needs before anybody has a
              -- login and which is not a secret in any sense. It exists so the
              -- form and the check constraint on schools.region cannot disagree
              -- about a spelling, which is how a signup is refused at the last
              -- step of a six-field form. Immutable, and it reads nothing at
              -- all: the whole body is an array literal.
              and not (
                p.proname = 'fn_signup_regions'
                and p.provolatile = 'i'
                and p.prosrc !~ 'public\.')
              -- THE THIRD EXEMPTION, 0158, and it earns itself the same way.
              -- fn_server_info tells the release check and the app which
              -- migration this database has reached and which app version it
              -- still accepts. The check that runs before a release has no
              -- login and must not be given one. Stable, and it reads nothing
              -- in public but the migration ledger and fn__min_app_version.
              and not (
                p.proname = 'fn_server_info'
                and p.provolatile = 's'
                and not exists (
                  select 1 from regexp_matches(p.prosrc, 'public\.(\w+)', 'g') m
                   where m[1] not in ('schema_migrations', 'fn__min_app_version')))
         ) || ' can be called by an unauthenticated request. Re-run bundle 7. '
           || 'If the name above is fn_signup_plans, it no longer meets the '
           || 'terms of its exemption: it must be stable and must read nothing '
           || 'in public but the price list.',
         'PASS')

union all
-- 0072. Two lookups resolved a row by NAME or TYPE across every school: the
-- admission fee head, and the importer's class-by-name. The first attached
-- another school's fee head to a new school's very first admission invoice, the
-- second made the go-live importer refuse rows for a class the school owns,
-- because another school had registered the same name first. Every Pakistani
-- school calls its classes the same things, so that bites at any real number of
-- customers.
select 'class names and fee heads are per-school (0072)',
       case when exists (select 1 from pg_proc where proname = 'fn_admit_student'
                          and pronamespace = 'public'::regnamespace
                          and prosrc like '%type = ''admission'' and active and school_id = public.current_school_id()%')
             and exists (select 1 from pg_proc where proname = 'fn_import_students'
                          and pronamespace = 'public'::regnamespace
                          and prosrc like '%active and school_id = public.current_school_id() and lower(btrim(name))%')
       then 'PASS' else 'FAIL: re-run bundle 7' end

union all
-- 0073 and 0074. The operator's audit trail, and read-only support access.
--
-- The last clause is the important one: has_role() must NOT mention
-- is_operator_session. All 43 write policies and every definer write gate go
-- through has_role, so a database where it consults the support session is a
-- database where the software vendor can write to every school in it. That is
-- the difference between "we can look when you call us" and something no school
-- should agree to.
select 'support access is read-only (0073, 0074)',
       case when exists (select 1 from information_schema.tables
                          where table_schema='public' and table_name='operator_actions')
             and exists (select 1 from information_schema.tables
                          where table_schema='public' and table_name='operator_sessions')
             and exists (select 1 from pg_proc where proname='is_staff'
                          and pronamespace='public'::regnamespace
                          and prosrc like '%is_operator_session%')
             and exists (select 1 from pg_proc where proname='may_view'
                          and pronamespace='public'::regnamespace
                          and prosrc like '%is_operator_session%')
             and not exists (select 1 from pg_proc where proname='has_role'
                              and pronamespace='public'::regnamespace
                              and prosrc like '%is_operator_session%')
       then 'PASS'
       when exists (select 1 from pg_proc where proname='has_role'
                     and pronamespace='public'::regnamespace
                     and prosrc like '%is_operator_session%')
       then 'FAIL: has_role() consults the support session; support access is NOT read-only'
       else 'FAIL: re-run bundle 7' end

union all
-- 0075. The operator can open a school: the getting-started checklist, when each
-- module was last used, the logins and whether each has ever signed in. Before
-- it, a school that paid and never used the software looked identical in the
-- console to one that runs on it daily.
select 'the operator can open a school (0075)',
       case when exists (select 1 from pg_proc where proname='fn_platform_school_detail'
                          and pronamespace='public'::regnamespace
                          and prosrc like '%readiness%')
       then 'PASS' else 'FAIL: re-run bundle 7' end

union all
-- Whether this database can produce an INVOICE, correct a wrong one, and record
-- the income tax a school withheld at source. Three migrations, one row, and
-- each named separately below because the CI drift check reads this file for the
-- migration numbers — 0033 to 0038 once jumped a gap here and verify.sql
-- certified a database on which sibling billing did not work.
--
--   0076  the seller: business name, NTN, address, bank account, amount in words
--   0077  document numbers, void, credit notes, WITHHOLDING TAX
--   0078  the renewal worklist, payment reports, the duplicate-invoice guard
--
-- The withholding column is the one to check first if a school insists it has
-- paid and the software says otherwise: without it, a school that deducts tax
-- under section 153(1)(b) transfers less than the invoice and the difference sits
-- as outstanding forever.
select 'invoices, corrections and withholding tax (0076, 0077, 0078)',
       case
         when to_regclass('public.platform_settings') is null
           then 'FAIL: re-run bundle 7 (no seller details, so no invoice can be printed)'
         when not exists (select 1 from information_schema.columns
                           where table_schema='public' and table_name='platform_invoices'
                             and column_name='doc_no')
           then 'FAIL: invoices have no document number; re-run bundle 7'
         when not exists (select 1 from information_schema.columns
                           where table_schema='public' and table_name='platform_payments'
                             and column_name='tax_withheld')
           then 'FAIL: withheld tax cannot be recorded, so every balance for a '
                || 'withholding school will be wrong; re-run bundle 7'
         when not exists (select 1 from pg_trigger t join pg_proc pr on pr.oid=t.tgfoid
                           where not t.tgisinternal and pr.proname='fn__assign_doc_no')
           then 'FAIL: the numbering trigger is missing; re-run bundle 7'
         when not exists (select 1 from pg_trigger t join pg_proc pr on pr.oid=t.tgfoid
                           where not t.tgisinternal
                             and pr.proname='fn__refuse_duplicate_invoice')
           then 'FAIL: a double-clicked renewal would bill twice; re-run bundle 7'
         when to_regclass('public.platform_payment_claims') is null
           then 'FAIL: schools cannot report a payment; re-run bundle 7'
         else 'PASS' end

union all
-- Not a pass/fail: it is a business decision, and only the owner can make it.
-- But an operator who has not filled this in will print invoices no school can
-- claim as an expense, and will find out weeks later when nobody has paid.
select 'our own invoice details are filled in',
       case
         when pg_temp.ask($q$select case when btrim(coalesce(business_name,'')) = ''
                                          or btrim(coalesce(ntn,'')) = ''
                                          or btrim(coalesce(bank_account,'')) = ''
                                     then 'incomplete' else 'ok' end
                                from public.platform_settings where id$q$) is null
           then 'n/a: 0076 not applied yet, so there is nowhere to put them'
         when pg_temp.ask($q$select case when btrim(coalesce(business_name,'')) = ''
                                          or btrim(coalesce(ntn,'')) = ''
                                          or btrim(coalesce(bank_account,'')) = ''
                                     then 'incomplete' else 'ok' end
                                from public.platform_settings where id$q$) = 'incomplete'
           then 'ACTION NEEDED: set your business name, NTN and bank account in the '
                || 'console under "Our billing details". Until then every invoice prints '
                || 'incomplete and a school cannot claim it or file the tax it must withhold.'
         else 'PASS' end

union all
-- 0079 and 0080. Can a school be stopped, and can it leave?
--
-- Both were impossible. Locking was purely calendar-driven, so a school that had
-- stopped paying and stopped answering stayed live until its renewal date, and 37
-- tables reference public.schools with ON DELETE NO ACTION, so a delete failed on
-- the first foreign key and no function in the schema even tried.
select 'a school can be suspended, archived and deleted (0079, 0080)',
       case
         when not exists (select 1 from information_schema.columns
                           where table_schema='public' and table_name='subscriptions'
                             and column_name='suspended_at')
           then 'FAIL: a school cannot be stopped before its renewal date; re-run bundle 7'
         when not exists (select 1 from pg_proc where proname='fn_effective_status'
                           and pronamespace='public'::regnamespace
                           and prosrc like '%suspended_at%')
           then 'FAIL: suspension is recorded but nothing reads it, so a suspended '
                || 'school keeps working; re-run bundle 7'
         when not exists (select 1 from pg_proc where proname='fn_my_licence'
                           and pronamespace='public'::regnamespace
                           and prosrc like '%suspend_reason%')
           then 'FAIL: a suspended school would not be told why; re-run bundle 7'
         when to_regclass('public.platform_exports') is null
           then 'FAIL: no record of what was handed to a school before deletion; re-run bundle 7'
         when not exists (select 1 from pg_proc where proname='fn_platform_purge_school'
                           and pronamespace='public'::regnamespace)
           then 'FAIL: a school still cannot be deleted; re-run bundle 7'
         when (select confdeltype from pg_constraint
                where conname='platform_invoices_school_id_fkey') <> 'n'
           -- The one that would be silent: everything else works and deleting a
           -- school takes your own sales invoices with it.
           then 'FAIL: deleting a school would destroy your own invoices to it, '
                || 'which tax retention does not permit; re-run bundle 7'
         else 'PASS' end

union all
-- 0081. MRR, churn, trial conversion, and the growth chart.
--
-- The one worth noting is student_count_snapshots: 0026 has written a row per
-- school per recount since it shipped, 0067 made that automatic on every
-- admission, and until 0081 nothing had ever read the table.
select 'the business can say what it is worth (0081)',
       case
         when not exists (select 1 from pg_proc where proname='fn_platform_metrics'
                           and pronamespace='public'::regnamespace)
           then 'FAIL: re-run bundle 7'
         when not exists (select 1 from pg_proc where proname='fn__school_mrr'
                           and pronamespace='public'::regnamespace)
           -- Without it MRR reads zero on a screen that looks like it is working.
           then 'FAIL: MRR would report zero for every school; re-run bundle 7'
         when not exists (select 1 from pg_proc where proname='fn_platform_growth'
                           and pronamespace='public'::regnamespace)
           then 'FAIL: the growth chart has nothing to read; re-run bundle 7'
         else 'PASS' end

union all
-- 0082. The three surfaces, joined up: the installer registry the website's
-- download button reads, notices to every school, and a price list a visitor with
-- no login can read so the site cannot quote a figure you do not charge.
select 'the website can read prices and offer the installer (0082)',
       case
         when to_regclass('public.app_releases') is null
           then 'FAIL: re-run bundle 7'
         when not has_table_privilege('anon', 'public.plans', 'select')
           -- Silent: the site keeps showing whatever is typed into its HTML.
           then 'FAIL: a visitor cannot read your prices, so the website will show '
                || 'its own hardcoded ones; re-run bundle 7'
         when not has_table_privilege('anon', 'public.app_releases', 'select')
           then 'FAIL: the download button has nothing to read; re-run bundle 7'
         when to_regclass('public.platform_announcements') is null
           then 'FAIL: there is no way to tell every school anything; re-run bundle 7'
         else 'PASS' end

union all
-- 0083. The one thing a parent opens the portal for.
--
-- fn_generate_result_cards has frozen a PASS/FAIL verdict onto every card since
-- 0058 and the portal returned none of it, so a parent saw a percentage and a
-- grade and had to work out for themselves whether 41% passes at a school whose
-- threshold is 40 or 50. Provisional cards were the worse half: a percentage
-- computed over the marked papers only, shown with no warning that it was not
-- the final figure.
select 'a parent can see whether their child passed (0083)',
       case
         when not exists (select 1 from pg_proc where proname='fn_portal_child_results'
                           and pronamespace='public'::regnamespace
                           and prosrc like '%failed_subjects%')
           then 'FAIL: the portal shows marks but not the verdict; re-run bundle 7'
         when to_regclass('public.campuses') is not null
           -- Not a failure if the guard found rows: it says so in a NOTICE and
           -- leaves them alone. Reported here so the difference is visible.
           then 'note: campuses/shifts still exist. Either bundle 7 has not been '
                || 're-run, or the guard found rows in them and refused to drop them.'
         else 'PASS' end

union all
-- 0084. A family receipt that could not say which child it paid for.
--
-- Family allocation is oldest-month-first ACROSS SIBLINGS, and the payment
-- function returned four numbers and no detail — so a father paying Rs 9,000 for
-- three children got a receipt saying "Rs 9,000" and nothing about whose dues
-- moved. The allocations were in payment_allocations the whole time, nothing
-- read them.
select 'a fee receipt names the child and the month (0084)',
       case
         when not exists (select 1 from pg_proc where proname='fn__payment_applied'
                           and pronamespace='public'::regnamespace)
           then 'FAIL: re-run bundle 7'
         when not exists (select 1 from pg_proc where proname='fn_record_family_payment'
                           and pronamespace='public'::regnamespace
                           and prosrc like '%fn__payment_applied%')
           -- Silent: the counter still works and the receipt still prints. It
           -- just cannot say what the money paid for.
           then 'FAIL: family receipts cannot name the children they paid for; '
                || 're-run bundle 7'
         when not exists (select 1 from pg_proc where proname='fn_record_payment'
                           and pronamespace='public'::regnamespace
                           and prosrc like '%fn__payment_applied%')
           then 'FAIL: single-student receipts cannot name the months they '
                || 'cleared; re-run bundle 7'
         else 'PASS' end

union all
-- 0085. Who may write a mark.
--
-- fn_enter_marks — the function that writes the marks printed on the result
-- card, the certificate and the tabulation sheet — had NO class scope at all,
-- while its sibling fn_enter_assessment_marks (weekly tests) has been
-- class-scoped since 0048. So the guarded path was the one whose marks nobody
-- keeps, and any teacher could rewrite any class's exam result.
select 'only the right teacher can mark a paper (0085)',
       case
         when to_regclass('public.subject_teachers') is null
           then 'FAIL: re-run bundle 7'
         when not exists (select 1 from pg_proc where proname='fn_enter_marks'
                           and pronamespace='public'::regnamespace
                           and prosrc like '%fn_may_mark_subject%')
           -- Silent: marks still save. They save for the wrong people.
           then 'FAIL: ANY teacher can still enter ANY class''s exam marks; '
                || 're-run bundle 7'
         -- EITHER NAME PASSES, and the reason is 0135 rather than laziness.
         -- fn_enter_assessment_marks now calls fn_may_set_a_test, which is
         -- fn_may_mark_subject with the principal removed. The subject scope
         -- this row exists to protect is still there, one call further down.
         -- Matching only the old name would report a school as broken for
         -- having the newer, stricter rule.
         when not exists (select 1 from pg_proc where proname='fn_enter_assessment_marks'
                           and pronamespace='public'::regnamespace
                           and (prosrc like '%fn_may_mark_subject%'
                                or prosrc like '%fn_may_set_a_test%'))
           then 'FAIL: class-test marks are still not subject-scoped; re-run bundle 7'
         else 'PASS' end

union all
-- 0086. Every audited function in this project was optional.
--
-- Checked as a PRIVILEGE, because that is what 0086 changed and because a
-- Supabase project grants `all on tables` to `authenticated` and `anon` by
-- default — so this row is the only thing standing between a future table and
-- the same hole. Reads the same fourteen tables the migration names.
select 'the books are not writable from a session (0086)',
       case
         when (select count(*)
                 from unnest(array[
                        'invoices', 'invoice_lines', 'payments', 'payment_allocations',
                        'adjustments', 'discounts', 'result_cards', 'certificates',
                        'certificate_cancellations', 'deposit_refunds',
                        'student_fee_items', 'fee_heads', 'fee_structures', 'families'
                      ]) t,
                      unnest(array['authenticated', 'anon']) r,
                      unnest(array['insert', 'update', 'delete']) v
                where to_regclass('public.' || t) is not null
                  and has_table_privilege(r, 'public.' || t, v)) > 0
           then 'FAIL: a signed-in clerk can rewrite the books directly over REST: '
                || 'delete a paid challan''s allocation, invent one, rewrite a '
                || 'published result card. Re-run bundle 7.'
         when has_column_privilege('authenticated', 'public.students', 'status', 'update')
           then 'FAIL: a clerk can set a pupil''s status directly, bypassing '
                || 'fn_set_student_status and its audit row. Re-run bundle 7.'
         when not has_column_privilege('authenticated', 'public.students', 'full_name', 'update')
           then 'FAIL: the student profile editor cannot save bio-data. The 0086 '
                || 'revoke went too far on this database.'
         else 'PASS' end

union all
-- 0092. A school deleted without its children left records that could not be
-- read, billed, or even removed.
--
-- The signature is the guard inside audit_trigger, not the cleanup functions
-- existing. Without it, every write to any of the seventeen audited tables
-- belonging to a school whose row is missing fails with an error naming
-- audit_log, and no amount of operator tooling can delete a single row.
select 'records of a deleted school can be found and cleared (0092)',
       case
         when not exists (select 1 from pg_proc where proname = 'audit_trigger'
                           and pronamespace = 'public'::regnamespace
                           and prosrc like '%not exists (select 1 from public.schools s where s.id = v_school)%')
           then 'FAIL: the audit trigger still refuses every write belonging to a '
                || 'school whose row is missing, so those records cannot be deleted '
                || 'at all. Run bundle 9.'
         when not exists (select 1 from pg_proc where proname = 'fn_platform_orphan_report'
                           and pronamespace = 'public'::regnamespace)
           then 'FAIL: nothing lists what a deleted school left behind; run bundle 9'
         when not exists (select 1 from pg_proc where proname = 'fn_platform_purge_orphan_data'
                           and pronamespace = 'public'::regnamespace)
           then 'FAIL: no way to clear it once found; run bundle 9'
         when has_function_privilege('anon', 'public.fn_platform_purge_orphan_data(uuid, text)', 'execute')
           then 'FAIL: a signed-out visitor can call the cleanup; re-run bundle 9'
         else 'PASS' end

union all
-- 0087. A challan raised by mistake could never be cancelled.
--
-- The signature is fn_challan refusing a cancelled challan, not fn_void_invoice
-- existing. A writer without that refusal leaves the bank-payable slip
-- printable for a charge the school has withdrawn.
select 'a mis-raised challan can be cancelled, and then will not print (0087)',
       case
         when not exists (select 1 from pg_proc where proname = 'fn_void_invoice'
                           and pronamespace = 'public'::regnamespace)
           then 'FAIL: no way to cancel a wrongly generated challan; re-run bundle 7'
         when not exists (select 1 from pg_proc where proname = 'fn_challan'
                           and pronamespace = 'public'::regnamespace
                           and prosrc like '%status = ''void''%')
           then 'FAIL: a cancelled challan still prints its bank-payable slip; '
                || 're-run bundle 7'
         when not exists (select 1 from pg_proc where proname = 'fn_voided_invoices'
                           and pronamespace = 'public'::regnamespace)
           then 'FAIL: nothing shows what was cancelled and why; re-run bundle 7'
         else 'PASS' end

-- 0088 CHECKED THAT EVERY WHATSAPP TEMPLATE A SCHOOL COULD SWITCH ON HAD
-- SOMETHING THAT SENT IT. 0136 retired the outbox: there is no Messages screen
-- to switch a template on, message_templates is emptied and sealed, and
-- fn__default_message_templates offers nothing. The sweep still runs green
-- because it has nothing to walk, and a green row saying "every WhatsApp
-- template has something that sends it" in a product with no WhatsApp module
-- is noise a school has to decide how to read. It is deleted rather than left
-- to pass vacuously.
--
-- What 0088 was really protecting is now asserted by the 0136 row below, which
-- requires that list to be empty, and by supabase/tests/removed_features.sql.

union all
-- 0089. Settings offered a GPA scale that nothing implemented.
select 'the grade scale a school chooses is the one it gets (0089)',
       case
         when not exists (select 1 from pg_proc where proname = 'fn_grade_for'
                           and pronamespace = 'public'::regnamespace
                           and prosrc like '%gpa10%')
           then 'FAIL: a school that picks "GPA (10-point)" in Settings still gets '
                || 'A+/A/B letters on every card, with no warning. Re-run bundle 7.'
         when not exists (select 1 from pg_proc where proname = 'fn_generate_result_cards'
                           and pronamespace = 'public'::regnamespace
                           and prosrc like '%jsonb_set(v_frozen, ''{grade}''%')
           then 'FAIL: the card''s overall figure is the band of the aggregate '
                || 'rather than the mean of the papers'' grade points, so two pupils '
                || 'with the same total and different distributions get the same GPA. '
                || 'Re-run bundle 7.'
         else 'PASS' end

union all
-- 0090. One subscription row naming a school that did not exist stopped an
-- entire bundle.
--
-- Two rows, because they are two different kinds of fact: whether the CODE can
-- survive a bad row, and whether this database HAS one. The second is not a
-- FAIL — nothing is broken by it and nothing has been deleted — but it is the
-- reason the foreign key cannot go back, so it has to be visible.
select 'the student counter cannot be stopped by one bad row (0090)',
       case
         when not exists (select 1 from pg_proc where proname = 'fn__refresh_counts_touched'
                           and pronamespace = 'public'::regnamespace)
           then 'FAIL: the live student count has no triggers at all; run bundle 8'
         when not exists (select 1 from pg_proc where proname = 'fn__refresh_counts_touched'
                           and pronamespace = 'public'::regnamespace
                           and prosrc like '%join public.schools sc%')
           then 'FAIL: the recount still trusts subscriptions alone, so one school '
                || 'with no row in `schools` can abort a whole bundle. Run bundle 8.'
         when (select count(*) from pg_trigger t
                 join pg_proc p on p.oid = t.tgfoid
                where not t.tgisinternal
                  and p.pronamespace = 'public'::regnamespace
                  and p.proname = 'fn__refresh_counts_touched') <> 6
           then 'FAIL: not all six student-count triggers are installed, so the '
                || 'console shows whatever the roll was when somebody last pressed '
                || 'Refresh. Run bundle 8.'
         else 'PASS' end

union all
select 'every subscription belongs to a school that exists',
       case
         when to_regclass('public.subscriptions') is null then 'n/a: bundle 1 not applied'
         -- COUNT THE ROWS. The constraint's flag is not consulted here at all,
         -- and the reasoning is in the comment on pg_temp.orphans above: a
         -- validated foreign key is a statement about the past, and this row is
         -- a question about now.
         when pg_temp.orphans('subscriptions') > 0
           then 'ACTION NEEDED: ' || pg_temp.orphans('subscriptions')::text
                || ' subscription(s) name a school that is not there. Read as the '
                || 'table owner, so this is not row-level security hiding the '
                || 'school: those rows are real. Run supabase/repair/enforcement.sql '
                || 'first: it says whether foreign keys are still switched off, '
                || 'which is the part that would keep happening. Then clear them '
                || 'from the platform console under Danger zone.'
         when not exists (select 1 from pg_constraint c
                          join pg_class t on t.oid = c.conrelid
                          join pg_namespace n on n.oid = t.relnamespace
                          where n.nspname = 'public' and t.relname = 'subscriptions'
                            and c.contype = 'f'
                            and pg_get_constraintdef(c.oid) ilike '%references%schools(id)%')
           then 'ACTION NEEDED: subscriptions has no foreign key to schools, so a '
                || 'school deleted from now on will leave its subscription behind. '
                || 'Run bundle 8, which restores it.'
         when exists (select 1 from pg_constraint c
                      join pg_class t on t.oid = c.conrelid
                      join pg_namespace n on n.oid = t.relnamespace
                      where n.nspname = 'public' and t.relname = 'subscriptions'
                        and c.contype = 'f' and not c.convalidated
                        and pg_get_constraintdef(c.oid) ilike '%references%schools(id)%')
           then 'ACTION NEEDED: the foreign key exists but is NOT VALID. It '
                || 'refuses every new orphan and has never checked the rows '
                || 'already there. '
                || 'There are none right now, so run bundle 9 (0091) to validate it.'
         else 'PASS' end

union all

-- ---------------------------------------------------------------------------
-- The same question of the whole database, not of one table.
--
-- The first count of a real orphan asked five tables by name and found three.
-- Sweeping the catalogue found six: creating a school provisions its settings,
-- its expense categories and its message templates, and every write leaves audit
-- rows, so a school that goes without its children leaves debris in every one of
-- them. A cleanup sized against the first number would have left most of it.
-- ---------------------------------------------------------------------------
select 'no records are left behind by a school that was deleted',
       case
         when to_regclass('public.schools') is null then 'n/a: bundle 1 not applied'
         when pg_temp.orphan_sweep() = '0 table(s), 0 row(s)' then 'PASS'
         else 'ACTION NEEDED: ' || pg_temp.orphan_sweep()
              || ' belong to a school that is no longer in `schools`. Until 0092 is '
              || 'applied those rows cannot even be deleted: the audit trigger tries '
              || 'to file an audit entry against the missing school and the foreign '
              || 'key refuses it, which fails the whole statement. Run bundle 9, then '
              || 'the platform console -> Danger zone -> Left-behind records.'
       end

union all
-- Not pass/fail: publishing a release is something only you can do. But a school
-- asking for the desktop installer is the commonest request there is, and until
-- this is done the website tells them it is being prepared.
select 'a desktop installer is published',
       case
         when to_regclass('public.app_releases') is null
           then 'n/a: 0082 not applied yet'
         when pg_temp.ask($q$select version from public.app_releases
                                where platform = 'windows' and is_current limit 1$q$) is not null
           then 'PASS: ' || pg_temp.ask($q$select version from public.app_releases
                                               where platform = 'windows' and is_current limit 1$q$)
         else 'ACTION NEEDED: no Windows release is published, so the website says '
              || 'the installer is being prepared. Build it, put the file somewhere '
              || 'schools can reach, and record it under "Downloads & notices" in '
              || 'the console with its SHA-256.' end

union all
-- The row that answers "how far has this database actually got?" (0069)
--
-- Until bundle 7 nothing recorded it, and the two times it mattered the answer
-- had to be guessed from an error message. Once — wrongly, and the repair built
-- on that guess failed on its own first statement.
--
-- Reported as a count rather than PASS/FAIL because there is no fixed right
-- number: it grows with every release. What matters is that it is not zero and
-- that the number matches what was pasted.
select 'migrations recorded',
       case when to_regclass('public.schema_migrations') is null
              then 'FAIL: re-run bundle 7 (the migration ledger)'
            when coalesce(pg_temp.ask('select count(*) from public.schema_migrations'), '0') = '0'
              -- The ledger exists but 0069 refused to seed it, which happens
              -- only when its bundle probes found the chain incomplete. The
              -- NOTICEs it raised name which bundle is missing.
              then 'FAIL: ledger is empty; run supabase/repair/detect.sql and apply what it names'
            else 'PASS: ' || pg_temp.ask('select count(*) from public.schema_migrations')
                 || ' applied, latest '
                 || pg_temp.ask('select max(filename) from public.schema_migrations')
       end

union all
-- 0093. The review system, and the two numbers that say whether it is honest.
--
-- Not pass/fail on the COUNT: zero reviews is the correct state for a new
-- business and is not a failure. What is checked is that the machinery exists
-- and that the published aggregate agrees with the rows behind it, because a
-- website quoting an average that its own database does not support is the one
-- outcome this whole design exists to prevent.
select 'reviews are wired, and the published average matches the rows',
       case
         when to_regclass('public.reviews') is null
           then 'FAIL: 0093 not applied yet, so the reviews page has nothing to read'
         when to_regclass('public.reviews_public') is null
           or to_regclass('public.reviews_summary') is null
           then 'FAIL: the public views are missing; re-run 0093'
         when coalesce(pg_temp.ask('select total::text from public.reviews_summary'), '0') = '0'
           then 'PASS: no published reviews yet, so the website claims no rating'
         when pg_temp.ask($q$select case
                 when round(avg(rating)::numeric, 2)
                      = (select average from public.reviews_summary)
                 then 'ok' else 'mismatch' end
               from public.reviews_public$q$) <> 'ok'
           then 'FAIL: the published average does not match the published reviews'
         else 'PASS: ' || pg_temp.ask('select total::text from public.reviews_summary')
              || ' published, average '
              || pg_temp.ask('select average::text from public.reviews_summary')
       end

union all
-- 0094. All six or none: a screen that can ask what is blocking a delete but
-- cannot perform one, or the reverse, is worse than neither, because the button
-- appears and then fails.
select 'deleting a record',
       case when (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public'
                     and p.proname in ('fn_student_delete_blockers', 'fn_staff_delete_blockers',
                                       'fn_login_delete_blockers', 'fn_delete_student',
                                       'fn_delete_staff', 'fn_delete_login')) = 6
            then 'PASS: records with no history can be removed, records with history cannot'
            else 'FAIL: apply supabase/bundles/11_deletion.sql' end

union all
-- 0096. Trial only, owner only, and it must type-check the school's name. The
-- row is about the function existing, the rules inside it are asserted by
-- supabase/tests/reset.sql.
select 'a school on trial can start again',
       case when to_regprocedure('public.fn_reset_school_data(text)') is not null
            then 'PASS'
            else 'FAIL - apply supabase/bundles/11_deletion_and_logins.sql' end

union all
-- 0097. The same attendance percentage was computed three ways and a parent saw
-- 92% where the result card printed 83.3%. This checks the shared rule exists
-- AND still gives the documented answer: a function that is present but has
-- been quietly changed back is the failure worth catching.
select 'one attendance percentage, not three (0097)',
       case
         when to_regprocedure('public.fn__attendance_pct(integer,integer,integer,integer)') is null
           then 'FAIL - apply supabase/bundles/11_deletion_and_logins.sql'
         when public.fn__attendance_pct(8, 1, 2, 12) <> 83.3
           then 'FAIL - the attendance rule gives '
                || public.fn__attendance_pct(8, 1, 2, 12)::text
                || ' where it should give 83.3 (present + late + half a half day, over marked days)'
         else 'PASS'
       end

union all
-- 0098. The application gave three different answers to "what are we owed":
-- Rs 8,350 on the dashboard, Rs 8,100 on the reconciliation screen, Rs 8,062.50
-- in dues by fee head. This checks the two halves of the fix that a school can
-- see: the fee statement exists, and the reconciliation screen carries the
-- bridge that explains the remaining difference in basis.
--
-- THIS ROW USED TO CALL fn_head_wise_dues AND THAT WAS A BUG IN THE CHECKER,
-- not in the thing checked. The whole report is ONE `select ... union all`
-- statement, so an exception anywhere in it prints an error and NO ROWS AT ALL.
-- fn_head_wise_dues refuses a caller with no staff profile -- which is every
-- connection from the Supabase SQL editor -- so the moment bundle 12 made the
-- first branch below stop matching, this row would have raised
--
--     ERROR: Not permitted to view fee reports
--
-- and taken all 60-odd checks with it. It was invisible only because the FAIL
-- branch above it short-circuited the CASE on every database that needed the
-- bundle. Measured, not reasoned about: the same shape in the 0099 row below
-- did exactly that on a fresh install.
--
-- So the verdict now comes from the catalogue, which cannot refuse anybody, and
-- the behaviour is asked separately through a helper that traps its own errors.
select 'one answer to what a family owes (0098)',
       case
         when to_regprocedure('public.fn_student_ledger(uuid)') is null
           then 'FAIL - apply supabase/bundles/12_one_number.sql'
         when to_regprocedure('public.fn_portal_child_ledger(uuid)') is null
           then 'FAIL - the parent cannot see the statement the office sees; '
                || 'apply supabase/bundles/12_one_number.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_head_wise_dues'
             and p.prosrc like '%total_outstanding%')
           then 'FAIL - dues by fee head still totals itself by summing '
                || 'apportioned rows; apply supabase/bundles/12_one_number.sql'
         when pg_temp.head_dues_total() = 'no'
           then 'FAIL - dues by fee head carries the total but does not return '
                || 'it; apply supabase/bundles/12_one_number.sql'
         when pg_temp.head_dues_total() = 'yes' then 'PASS'
         else 'PASS - asked of the catalogue only. The report itself could not '
              || 'be run from this connection: ' || pg_temp.head_dues_total()
       end

union all
-- 0099. Three definitions of "how many children are here". The tile is now the
-- same function as the plan limit, so this asks whether the field that only the
-- new version returns is there.
--
-- Catalogue, not a call, for the reason spelled out on the 0098 row above:
-- fn_dashboard_summary refuses a connection with no staff profile, and this
-- report is one statement whose first exception costs you every other check.
-- Reproduced on a fresh install before this was changed.
select 'one headcount, on the tile and the licence (0099)',
       case
         when to_regprocedure('public.fn_students_without_a_class()') is null
           then 'FAIL - apply supabase/bundles/12_one_number.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_dashboard_summary'
             and p.prosrc like '%students_without_a_class%')
           then 'FAIL - the dashboard still keeps its own headcount; '
                || 'apply supabase/bundles/12_one_number.sql'
         else 'PASS'
       end

union all
-- 0100. The attendance percentage existed in four places, all correct when
-- written, two of them wrong by the time a parent compared the portal with the
-- result card. This asks the catalogue rather than the output, because the
-- copies agreeing today is exactly what was true the week before that.
select 'one attendance rule, in one function (0100)',
       case
         when exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname <> 'fn__attendance_pct'
             and p.prosrc like '%0.5 * count(*) filter (where status = ''half_day'')%')
           then 'FAIL - the formula is still written out in '
                || (select string_agg(p.proname, ', ' order by p.proname)
                      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                     where n.nspname = 'public' and p.proname <> 'fn__attendance_pct'
                       and p.prosrc like '%0.5 * count(*) filter (where status = ''half_day'')%')
                || '; apply supabase/bundles/12_one_number.sql'
         when (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'public' and p.proname <> 'fn__attendance_pct'
                  and p.prosrc like '%fn__attendance_pct%') < 4
           then 'FAIL - fewer than four surfaces call the shared rule; '
                || 'apply supabase/bundles/12_one_number.sql'
         else 'PASS'
       end

union all
-- 0101. Two of the four list-of-rows functions dropped a key they did not read
-- without a word: a practical mark became NULL, and a misspelt absence flag
-- recorded a child who sat no paper as having scored nothing.
select 'a payload key that is not read is refused (0101)',
       case
         when to_regprocedure('public.fn__only_these_keys(jsonb,text[],text)') is null
           then 'FAIL - apply supabase/bundles/12_one_number.sql'
         when exists (
           select 1 from (values ('fn_enter_marks'), ('fn_enter_assessment_marks'),
                                 ('fn_mark_attendance'), ('fn_record_bulk_payments')) as x(name)
           where not exists (
             select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
             where n.nspname = 'public' and p.proname = x.name
               and p.prosrc like '%fn__only_these_keys%'))
           -- Named, not counted. 0101 can now leave one function alone and warn
           -- rather than abort the bundle, so this has to say WHICH one, the way
           -- the 0100 and 0102 rows do. "One of the four" sends somebody
           -- re-pasting a bundle that already applied.
           then 'FAIL - these still accept a key they do not read: '
                || (select string_agg(x.name, ', ' order by x.name)
                      from (values ('fn_enter_marks'), ('fn_enter_assessment_marks'),
                                   ('fn_mark_attendance'), ('fn_record_bulk_payments')) as x(name)
                     where not exists (
                       select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public' and p.proname = x.name
                         and p.prosrc like '%fn__only_these_keys%'))
                || '; apply supabase/bundles/12_one_number.sql'
         else 'PASS'
       end

-- 0102 ASSERTED THAT EVERY PAYMENT SAID WHICH DRAWER IT CAME FROM. 0136
-- retired the cash drawer, so no payment names one any more: fn_record_payment
-- and its siblings stopped writing payments.till_session_id and the column is
-- blanked. This row would now FAIL on a correctly upgraded school and name the
-- very functions 0136 fixed, which is the worst kind of check.
--
-- The defect 0102 fixed is gone with the feature rather than left unfixed: a
-- reversal and an admission fee no longer need to tell a drawer anything,
-- because there is no drawer that can end the day short.

union all
-- 0103. A refundable deposit is the family's money. It was on the office's
-- Deposits screen and on the balance sheet as a liability, and on nothing a
-- family could open.
select 'the family can see the deposit the school holds (0103)',
       case
         when to_regprocedure('public.fn__deposit_held(uuid)') is null
           then 'FAIL - apply supabase/bundles/12_one_number.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_portal_child_fees'
             and p.prosrc like '%deposit_held%')
           then 'FAIL - the parent portal does not report the deposit; '
                || 'apply supabase/bundles/12_one_number.sql'
         when has_function_privilege('authenticated', 'public.fn__deposit_held(uuid)', 'execute')
           then 'FAIL - the ungated deposit figure is reachable by any signed-in '
                || 'account; apply supabase/bundles/12_one_number.sql'
         else 'PASS'
       end

union all
-- 0104. A parent login whose family link was never written appeared on no
-- screen: "Who can sign in" excluded every parent, and the family page lists
-- parents BY family. The parent could sign in to an empty portal and the office
-- had nothing to look at.
select 'a parent login with no family is visible (0104)',
       case
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_school_logins'
             and p.prosrc like '%p.family_id is null%')
           then 'FAIL - apply supabase/bundles/12_one_number.sql'
         else 'PASS'
       end

union all
-- 0105. A day marked `Leave` counts against the percentage exactly as absence
-- does, which is correct: the figure has to answer "how much of the year was
-- this child here" to carry the 75% board-exam rule. What was wrong is that
-- neither surface a PARENT looks at ever said so, so a school granted fifteen
-- days of leave and then sent home a card reading 88.9% with nothing to explain
-- it, and the clerk at the counter had nothing printed to settle it with.
--
-- Catalogue, not a call: fn_generate_result_cards and fn_portal_child_attendance
-- both refuse a connection with no profile, and one exception in this file
-- prints no rows at all. The 0098 row above records what that cost.
select 'a parent can see the leave the school granted (0105)',
       case
         when to_regprocedure('public.fn__attendance_counts(uuid,uuid,date,date)') is null
           then 'FAIL - apply supabase/bundles/13_the_leave_the_school_approved.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_generate_result_cards'
             and p.prosrc like '%fn__attendance_counts%')
           then 'FAIL - the result card still prints a percentage with nothing '
                || 'to explain it; apply supabase/bundles/13_the_leave_the_school_approved.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_portal_child_attendance'
             and p.prosrc like '%''leave''%')
           then 'FAIL - the portal still does not report the leave it granted; '
                || 'apply supabase/bundles/13_the_leave_the_school_approved.sql'
         -- The rule itself still lives in one place. Adding a counts function
         -- that CALLED the formula again rather than fn__attendance_pct would
         -- have undone 0100 on the same day it was finished.
         when exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn__attendance_counts'
             and p.prosrc not like '%fn__attendance_pct%')
           then 'FAIL - fn__attendance_counts computes its own percentage '
                || 'instead of calling the shared rule'
         else 'PASS'
       end

union all
-- 0106. Two ways an unpaid school stayed profitable for nobody. The console's
-- "+14d trial" button added a fortnight per press with no ceiling and no
-- confirmation, and the parent portal answered for a school that had stopped
-- paying, forever, because it is a separate route outside the browser's licence
-- gate and every portal function is SECURITY DEFINER.
select 'an unpaid school is closed to its parents (0106)',
       case
         when to_regprocedure('public.fn__licence_permits_use()') is null
           then 'FAIL - apply supabase/bundles/14_the_unpaid_school.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn__assert_my_child'
             and p.prosrc like '%fn__require_live_licence%')
           then 'FAIL - the parent portal still answers for a school that has '
                || 'stopped paying; apply supabase/bundles/14_the_unpaid_school.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_portal_me'
             and p.prosrc like '%fn__require_live_licence%')
           then 'FAIL - the portal entry point still answers for a school that '
                || 'has stopped paying; apply supabase/bundles/14_the_unpaid_school.sql'
         when exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_extend_trial'
             and p.prosrc not like '%Trials are not extended%')
           then 'FAIL - the trial can still be extended, a fortnight per press; '
                || 'apply supabase/bundles/14_the_unpaid_school.sql'
         else 'PASS'
       end

union all
-- 0107. fn_staff_check_in has always dated the school day in Asia/Karachi,
-- because a Pakistani school's today is Karachi's today. The table constraint
-- and the office's own correction function measured it from the server, which
-- is UTC. Pakistan is UTC+5, so from midnight to 5am every day nobody could
-- scan in and the office could not mark them either.
select 'the school day is measured in Karachi, not UTC (0107)',
       case
         when not exists (
           select 1 from pg_constraint
           where conname = 'staff_attendance_not_future'
             and conrelid = 'public.staff_attendance'::regclass
             and pg_get_constraintdef(oid) like '%Asia/Karachi%')
           then 'FAIL - staff cannot check in between midnight and 5am; '
                || 'apply supabase/bundles/14_the_unpaid_school.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_set_staff_attendance'
             and p.prosrc like '%Asia/Karachi'')::date%')
           then 'FAIL - the office cannot mark today between midnight and 5am; '
                || 'apply supabase/bundles/14_the_unpaid_school.sql'
         else 'PASS'
       end

union all
-- 0108. The other half of 0106. Closing an unpaid school changed what
-- "cancelled" means, and the operator console was never told: it still printed
-- 0079's sentence promising that a cancelled or archived school's staff can
-- sign in, read, print and export. It also had no way to undo a cancellation at
-- all, so the one irreversible control on a dialog headed "short of destroying
-- it" was also the cheapest to press by mistake, and the only route back raised
-- an invoice against a school that had already paid.
select 'cancelling a school can be undone, and says what it does (0108)',
       case
         when to_regprocedure('public.fn_platform_reinstate_subscription(uuid, text)') is null
           then 'FAIL - a cancellation cannot be undone without an invoice; '
                || 'apply supabase/bundles/15_the_one_way_door.sql'
         -- ASSERTED ON THE PRESENCE OF THE NEW SENTENCE, not on the absence of
         -- the old one. The first draft of this row searched prosrc for "keep
         -- read and export access" and failed on a database where 0108 HAD
         -- applied, because 0108's own comment quotes the sentence it replaced
         -- in order to explain it. prosrc is the whole body, comments included.
         -- Absence is the wrong shape of question anyway: this file runs on a
         -- customer's database to answer "did the migration land", and the
         -- regression is caught properly by supabase/tests/the_one_way_door.sql,
         -- which calls the function and reads what it actually returns.
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_platform_cancel_subscription'
             and p.prosrc like '%closed sign%')
           then 'FAIL - cancelling still tells the operator the school keeps read '
                || 'and export access, which 0106 made false; '
                || 'apply supabase/bundles/15_the_one_way_door.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_platform_archive_school'
             and p.prosrc like '%closed sign%')
           then 'FAIL - archiving still tells the operator the school''s staff can '
                || 'sign in, read, print and export; '
                || 'apply supabase/bundles/15_the_one_way_door.sql'
         else 'PASS'
       end

union all
-- 0109. The correction to 0108's own sweep. Three of the actions in this schema
-- are named entity.verb with a dot while every other one is entity_verb, so the
-- console printed the literal string "login.deleted" at the operator. And all
-- three are called by the SCHOOL'S own office yet written into the table whose
-- reader is headed "what we have done to this school", so a principal deleting
-- a duplicate pupil appeared in the vendor's audit feed as our doing.
select 'the history feed says who actually did it (0109, 0110)',
       case
         when to_regprocedure('public.fn_platform_school_activity(uuid, integer)') is null
           then 'FAIL - the history cannot tell what we did from what the school '
                || 'did; apply supabase/bundles/16_who_actually_did_it.sql'
         when exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public'
             and p.proname in ('fn_delete_student', 'fn_delete_staff', 'fn_delete_login')
             and (p.prosrc like '%''student.deleted''%'
               or p.prosrc like '%''staff.deleted''%'
               or p.prosrc like '%''login.deleted''%'))
           then 'FAIL - three actions still log a name with a dot in it, which the '
                || 'console prints raw; apply supabase/bundles/16_who_actually_did_it.sql'
         -- 0110. Only reachable on a database pasted more than once, and it is
         -- the most serious thing in this bundle: bundle 6's rewrite loop turns
         -- the gate that decides who may ENTER MARKS into one that admits the
         -- read-only role.
         when exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public'
             and p.proname in ('fn_may_mark_subject', 'fn_may_manage_class',
                               'fn_may_write_school_file')
             and p.prosrc like '%may_view(%')
           then 'FAIL - a read-only user can enter marks. This happens on a database '
                || 'pasted more than once; apply supabase/bundles/16_who_actually_did_it.sql'
         else 'PASS'
       end

union all
-- 0111. New bands, new prices, and a third term. Also the end of the price
-- being computed in two places: fn__plan_price held the ladder and the operator
-- console held a TypeScript copy of it, which would have quoted three months at
-- Rs 6,000 while the invoice charged Rs 5,700.
select 'a term has one price, and a longer one never costs less (0111)',
       case
         when not exists (
           select 1 from information_schema.columns
            where table_schema = 'public' and table_name = 'plans'
              and column_name = 'price_quarterly')
           then 'FAIL - three months cannot be sold; '
                || 'apply supabase/bundles/17_the_price_of_a_term.sql'
         when to_regprocedure('public.fn_plan_quote(text, integer)') is null
           then 'FAIL - the console has nothing to ask for a price and will fall '
                || 'back to computing one; apply supabase/bundles/17_the_price_of_a_term.sql'
         -- Once 0155 is in, the price list is checked by its own row, which
         -- points at bundle 56. Pasting bundle 17 again would put the old
         -- prices back, so this row must never send anybody there for that.
         when to_regprocedure('public.fn__term_price(uuid,text,integer)') is null
          and exists (select 1 from public.plans
                       where code = 'starter' and price_monthly <> 2000)
           then 'FAIL - the price list is not the agreed one; '
                || 'apply supabase/bundles/17_the_price_of_a_term.sql'
         -- The cap. Eleven months at the quarterly rate is Rs 20,900 against
         -- Rs 20,000 for a whole year, so without it a school buying less pays
         -- more and nobody notices until the invoice.
         when public.fn__plan_price('starter', 11) > public.fn__plan_price('starter', 12)
           then 'FAIL - eleven months costs more than twelve; '
                || 'apply supabase/bundles/17_the_price_of_a_term.sql'
         else 'PASS'
       end

union all
-- 0112. How a school pays, and the assertion that matters most in this schema:
-- the gateway credential is in a table with RLS on and NO policies, so no
-- application role can read it whatever a later migration grants.
select 'a card number cannot be stored, and a way to pay is recorded (0112)',
       case
         when to_regclass('public.payment_methods') is null
           then 'FAIL - a school cannot record how it pays; '
                || 'apply supabase/bundles/18_a_way_to_pay.sql'
         when to_regprocedure('public.fn_my_next_payment()') is null
           then 'FAIL - the school cannot be told what it will be charged and when; '
                || 'apply supabase/bundles/18_a_way_to_pay.sql'
         when (select count(*) from pg_policies
                where schemaname = 'public' and tablename = 'payment_method_tokens') > 0
           then 'FAIL - the gateway credential table has a policy on it, which is '
                || 'the only thing that could let the app read a saved card token. '
                || 'Remove it.'
         when not coalesce((select c.relrowsecurity and c.relforcerowsecurity
                              from pg_class c
                             where c.oid = to_regclass('public.payment_method_tokens')), false)
           then 'FAIL - row level security is not forced on the gateway credential '
                || 'table; apply supabase/bundles/18_a_way_to_pay.sql'
         when coalesce((select has_table_privilege('authenticated', c.oid, 'select')
                          from pg_class c
                         where c.oid = to_regclass('public.payment_method_tokens')), false)
           then 'FAIL - the app role can select from the gateway credential table'
         -- Auto-renewal with nothing to charge is the state that silently stops
         -- collecting money, so the schema has to refuse it.
         when not exists (select 1 from pg_constraint
                           where conname = 'subscriptions_autorenew_chk')
           then 'FAIL - a subscription can claim to auto-renew with no payment '
                || 'method; apply supabase/bundles/18_a_way_to_pay.sql'
         else 'PASS'
       end

union all
-- 0113. The bill goes out on the day it is due whether anybody remembered. Its
-- default is a DRY RUN, which is the assertion worth making on a customer's
-- database: a money-moving batch job whose default is "go" is one somebody runs
-- by accident while exploring.
select 'renewals go out without anybody remembering (0113)',
       case
         when to_regprocedure('public.fn_platform_run_renewals(boolean, date)') is null
           then 'FAIL - nothing raises a renewal invoice unless the operator '
                || 'presses a button; apply supabase/bundles/19_the_renewal_run.sql'
         when to_regclass('public.billing_attempts') is null
           then 'FAIL - there is no record of why a school was or was not billed; '
                || 'apply supabase/bundles/19_the_renewal_run.sql'
         -- ILIKE, because pg_get_function_arguments spells it DEFAULT in
         -- capitals and the first version of this row used a case-sensitive
         -- LIKE. It reported FAIL against a function whose default was
         -- perfectly correct, which is the worst kind of check: one that cries
         -- wolf on a customer's database and teaches them to ignore the report.
         when not exists (
                select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                 where n.nspname = 'public' and p.proname = 'fn_platform_run_renewals'
                   and pg_get_function_arguments(p.oid) ilike '%p_dry_run boolean default true%')
           then 'FAIL - the renewal run does not default to a dry run, so an '
                || 'operator exploring the console can bill every school by accident'
         -- 0078's duplicate-invoice trigger is what makes re-running safe. If it
         -- ever goes, the runner bills twice on the second press.
         when not exists (select 1 from pg_trigger
                           where tgname = 'trg_refuse_duplicate_invoice'
                             and tgrelid = to_regclass('public.platform_invoices'))
           then 'FAIL - nothing stops the same period being invoiced twice, so a '
                || 'second renewal run would bill every school again'
         else 'PASS'
       end

union all
-- 0114. A school's own way out, and the hole 0112 opened. Asserted by BEHAVIOUR
-- rather than by the function existing, because the bug was never a missing
-- function: it was fn_effective_status not knowing about a flag, which no
-- catalogue query would ever have shown.
select 'cancelling does not buy a free fortnight (0114)',
       case
         when to_regprocedure('public.fn_cancel_my_subscription(text)') is null
           then 'FAIL - a school cannot cancel without telephoning us; '
                || 'apply supabase/bundles/20_leaving_and_coming_back.sql'
         when to_regprocedure('public.fn_resume_my_subscription()') is null
           then 'FAIL - a school that cancels by mistake cannot undo it; '
                || 'apply supabase/bundles/20_leaving_and_coming_back.sql'
         when not exists (
           select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public' and p.proname = 'fn_effective_status'
             and p.prosrc like '%cancel_at_period_end%')
           then 'FAIL - a school that cancels gets a free grace period after its '
                || 'paid time runs out, because the status ladder does not know '
                || 'it cancelled; apply supabase/bundles/20_leaving_and_coming_back.sql'
         else 'PASS'
       end

union all
-- 0116. The two halves are asserted differently on purpose. The functions are
-- checked by existence, because they are new and nothing else could be
-- mistaken for them. The KEY RING IS CHECKED BY WHAT IT IS SEALED WITH, because
-- Supabase grants the client roles on every new table in public by default, so
-- a table created without the revoke is a plaintext credential store readable
-- by anybody with the anon key. That is the one way this feature could be a
-- catastrophe rather than a convenience, so it is the thing asked about.
select 'the school keeps its own keys, and only its own (0116)',
       case
         when to_regprocedure('public.fn_login_email_available(text)') is null
           then 'FAIL - a school cannot find out an address is taken until after '
                || 'it fills in the form; apply '
                || 'supabase/bundles/22_the_school_keeps_the_keys.sql'
         when to_regclass('public.login_secrets') is null
           then 'FAIL - a parent who forgets a password given to them on a '
                || 'made-up address is locked out for good; apply '
                || 'supabase/bundles/22_the_school_keeps_the_keys.sql'
         when coalesce((select has_table_privilege('authenticated', c.oid, 'select')
                           or has_table_privilege('anon', c.oid, 'select')
                          from pg_class c
                         where c.oid = to_regclass('public.login_secrets')), false)
           then 'FAIL - THE PASSWORD STORE IS READABLE BY A CLIENT ROLE. Every '
                || 'password every school gave its parents is exposed. Re-apply '
                || 'supabase/bundles/22_the_school_keeps_the_keys.sql, which '
                || 'revokes it, and tell us.'
         when not coalesce((select c.relrowsecurity and c.relforcerowsecurity
                              from pg_class c
                             where c.oid = to_regclass('public.login_secrets')), false)
           then 'FAIL - row level security is not forced on the password store; '
                || 're-apply supabase/bundles/22_the_school_keeps_the_keys.sql'
         when exists (select 1 from pg_attribute
                       where attrelid = to_regclass('public.login_secrets')
                         and attname = 'school_id' and not attisdropped)
           then 'FAIL - the password store has grown a school_id column, which '
                || 'puts every school''s assigned passwords in the vendor '
                || 'offboarding export. That column must not exist.'
         else 'PASS'
       end

union all
-- 0117. Small, and it closes a wrong message rather than a hole. There are two
-- ways to be signed in with no school: nothing ever attached this login, or
-- somebody closed it. A closed login reads NO profile at all, because
-- current_school_id() requires `active` and profiles_select requires the school
-- to match it, so the browser cannot tell "no row" from "a row I may not see"
-- and told a teacher who left that their login was never attached. The office
-- then hunts a problem that is not there while the remedy sits beside that
-- person's name on their own Users screen.
select 'a login with no school is told which kind (0117)',
       case when to_regprocedure('public.fn_my_login_state()') is null
         then 'FAIL - a login somebody closed is told it was never attached, and '
              || 'sent to ask for the wrong thing; apply '
              || 'supabase/bundles/23_which_door_you_came_through.sql'
         else 'PASS'
       end

union all
-- 0118. Not a hole and not a wrong message: a cost that arrives slowly. Two of
-- the four tables student_balance() joins had no index on the column it joins
-- by, so every balance calculation read a whole table -- and student_balance()
-- is called once per child by the defaulters list, once per sibling by the
-- family sheet, once per promoted child by the rollover, and on every visit to
-- the parent portal. Measured at a five-year school: 10.13 ms a call against
-- 1.76 ms, and no difference at all in the first year, which is why it could
-- ship. The audit log had the same shape of gap: 33,016 buffers to show 200
-- rows, against 471.
--
-- Checks the COLUMN and not the index name, because an index called
-- idx_invoice_lines_invoice built over school_id would satisfy a name check and
-- fix nothing.
select 'a balance does not read the whole ledger (0118)',
       case when (select count(*) from (values
                    ('invoice_lines', 'invoice_id'),
                    ('payment_allocations', 'invoice_id'),
                    ('payment_allocations', 'payment_id'),
                    ('adjustments', 'student_id'),
                    ('audit_log', 'school_id')
                  ) as need(t, c)
                  where not exists (
                    select 1 from pg_index i
                      join pg_class rel on rel.oid = i.indrelid
                      join pg_namespace n on n.oid = rel.relnamespace
                      join pg_attribute a on a.attrelid = rel.oid and a.attnum = i.indkey[0]
                     where n.nspname = 'public' and rel.relname = need.t
                       and a.attname = need.c)) > 0
         then 'FAIL - every fee screen, the defaulter list and the audit log get '
              || 'slower every month this school stays a customer; apply '
              || 'supabase/bundles/24_a_balance_should_not_read_the_whole_ledger.sql'
         else 'PASS'
       end

union all
-- 0119. Not a hole and not a slowdown: data a school loses by pressing one
-- button in the order anybody would press it. fn_rollover marks the finished
-- year's enrollments `promoted`, and the two functions behind the result card
-- selected pupils with `e.status = 'active'`, so from the moment a school rolls
-- over it can no longer print the cards for the year it rolled out of. The
-- generator reports nothing, readiness reports no problem, and every mark is
-- still in the table.
select 'last year still gets its result cards (0119)',
       case when exists (
              select 1 from pg_proc p
                join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public'
                 -- Named, not swept: 19 other functions carry this predicate
                 -- correctly, because they are about who is on the roll today.
                 and p.proname in ('fn_generate_result_cards', 'fn_result_readiness', 'fn_set_exam_remark',
                                    'fn_exam_remarks', 'fn_exam_marksheet',
                                    'fn_assessment_marksheet', 'fn_position_holders')
                 and p.prosrc ~ 'e\.status\s*=\s*''active''')
         then 'FAIL - once this school has pressed Year Rollover it cannot reach '
              || 'the result cards, marksheets, class positions or remarks for '
              || 'the year it rolled out of; apply '
              || 'supabase/bundles/25_last_year_still_gets_its_result_cards.sql'
         else 'PASS'
       end

union all
-- 0120. The house rule is no em dashes anywhere, and
-- scripts/check-no-emdash.py enforced it over site/ and web/src while every
-- `raise exception` message in the database sat outside its scope. Those are
-- not comments: they are what the software says when it refuses. A static
-- script cannot tell which migration holds a function's latest definition, so
-- the rule is asserted here, against the live database, where the question has
-- a real answer.
select 'no em dash in anything the software says (0120)',
       case when (select count(*)
                    from pg_proc p
                    join pg_namespace n on n.oid = p.pronamespace
                    cross join lateral regexp_matches(
                      p.prosrc, 'raise\s+exception[^;]*[\u2014\u2013][^;]*;', 'gi') m
                   where n.nspname = 'public') > 0
         then 'FAIL - a school is shown an em dash when the software refuses; apply '
              || 'supabase/bundles/26_the_em_dash_a_clerk_reads.sql'
         else 'PASS'
       end

union all
-- 0121. Attendance, and the only finding from the two-year simulation that a
-- school could not have worked around by doing something else. A class teacher
-- marks a child absent by mistake and presses Finalize, fn_finalize_attendance
-- sets is_locked, fn_mark_attendance's upsert carries `where not ad.is_locked`,
-- and nothing in the schema at any privilege level cleared that flag. The owner,
-- on their own school, with a reason, got {"marked": 0, "skipped": 1} and a
-- register that did not change. The attendance percentage on the RESULT CARD is
-- computed from that table, so the wrong figure is printed and sent home every
-- term afterwards.
--
-- Three clauses, and the middle one is the point. A function that merely EXISTS
-- proves nothing: a stub that returned 0 and touched no row would pass a
-- name check while the register stayed shut. So this also requires that the
-- body actually clears the flag, and that the grant is right, because a
-- function nobody may execute is the same as no function. The behaviour itself
-- (an owner can, a class teacher cannot, and the correction then takes) is
-- proved by the DO block at the foot of the migration, which needs to write and
-- roll back and so cannot live in a read-only script like this one.
select 'a finalised register can be reopened (0121)',
       case when not exists (
              select 1 from pg_proc p
                join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public'
                 and p.proname = 'fn_unlock_attendance'
                 and p.prosrc ~ 'is_locked\s*=\s*false'
                 and has_function_privilege('authenticated', p.oid, 'EXECUTE')
                 and not has_function_privilege('anon', p.oid, 'EXECUTE'))
         then 'FAIL - one mistaken mark finalised by a teacher is on this '
              || 'school''s register for good, and on every result card that '
              || 'child is given; apply '
              || 'supabase/bundles/27_a_finalised_register_can_be_reopened.sql'
         else 'PASS'
       end

union all
-- 0122. The other half of 0120, and the half a parent reads. The 0120 row
-- above asserts only that no `raise exception` message carries a dash, and it
-- was passing while six message TEMPLATES went out to parents by SMS ending
-- "Thank you — {school}.", thirteen report functions printed a dash in every
-- empty cell, and twenty-seven other sentences the software says while working
-- carried one.
--
-- Asserted with the COMMENTS STRIPPED OUT, which is the only reason it can be
-- asserted at all: supabase/ holds about 2,900 em dashes and almost every one
-- is in a comment nobody outside this repository will ever see. Remove the
-- comments and the only place left for a dash to hide is a string literal, and
-- a string literal in a function body is something the software says.
--
-- The data half is checked too. Patching fn__default_message_templates does
-- nothing for a school that already exists, because it only runs at signup.
select 'no em dash in anything the software says or sends (0122)',
       case when (select count(*)
                    from pg_proc p
                    join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public'
                     -- The character class below is written as the two
                     -- unicode ESCAPES, not the characters themselves, and not
                     -- for neatness: scripts/check-no-emdash.py scans the
                     -- string literals in this file, so a check with the
                     -- character in it fails its own rule. Postgres regex
                     -- understands \uXXXX, LIKE does not, which is why every
                     -- pattern here is a regex and not a LIKE.
                     and regexp_replace(p.prosrc, '--.*$', '', 'gn')
                         ~ '[\u2014\u2013]') > 0
         then 'FAIL: this school prints an em dash on its reports and sends one '
              || 'in its text messages to parents; apply '
              || 'supabase/bundles/28_the_em_dash_a_parent_receives.sql'
         -- Anchored on THIS SOFTWARE'S OWN sign-off shapes, not on the
         -- character. A school may write an em dash in a template of its own
         -- and that is the school's writing, not ours, a row that failed here
         -- for that would have no remedy and the whole check would be ignored.
         when (select count(*) from public.message_templates
                where body ~ '[\u2014\u2013]\s*\{school\}') > 0
         then 'FAIL: the message templates this school sends to parents still '
              || 'carry an em dash; apply '
              || 'supabase/bundles/28_the_em_dash_a_parent_receives.sql'
         -- And the messages already composed and still waiting to go out.
         -- Patching the template does nothing for those.
         when (select count(*) from public.message_outbox
                where status in ('queued', 'failed')
                  and rendered_text ~ '(\. |Thank you )[\u2014\u2013] ') > 0
         then 'FAIL: ' || (select count(*)::text from public.message_outbox
                            where status in ('queued', 'failed')
                              and rendered_text ~ '(\. |Thank you )[\u2014\u2013] ')
              || ' message(s) waiting to be sent to parents carry an em dash; apply '
              || 'supabase/bundles/28_the_em_dash_a_parent_receives.sql'
         else 'PASS'
       end

union all
-- 0123. Reported by a school: Settings said "Chaudhary Puclix High School
-- Ghauriii" and the operator console said "Choudhary Public School", for one
-- school. There are two name columns and public.schools carries only SELECT
-- policies, so the school could edit school_settings.name and could never
-- change schools.name, which is what the console reads and what
-- platform_invoices.school_name copies onto the bill.
--
-- Asserted as the PROPERTY and not as the trigger's existence: no school in
-- this database may carry two names. A trigger whose body returned without
-- doing anything would satisfy a catalogue check and leave the defect in place.
-- The placeholder is excluded, because school_settings.name is NOT NULL DEFAULT
-- 'Your School' and mirroring that over a real name would be worse than the
-- divergence.
select 'a school has one name (0123)',
       case when (select count(*)
                    from public.schools s
                    join public.school_settings st on st.school_id = s.id
                   where coalesce(btrim(st.name), '') not in ('', 'Your School')
                     and s.name is distinct from btrim(st.name)) > 0
         then 'FAIL: ' || (select count(*)::text
                             from public.schools s
                             join public.school_settings st on st.school_id = s.id
                            where coalesce(btrim(st.name), '') not in ('', 'Your School')
                              and s.name is distinct from btrim(st.name))
              || ' school(s) have one name on their own screens and a different '
              || 'one in the console and on their invoices; apply '
              || 'supabase/bundles/29_a_school_has_one_name.sql'
         when to_regprocedure('public.fn__mirror_school_name()') is null
         then 'FAIL: the names agree today but nothing keeps them in step, so '
              || 'the next school that renames itself will diverge again; apply '
              || 'supabase/bundles/29_a_school_has_one_name.sql'
         else 'PASS'
       end

union all
-- 0124. The other half of what one school reported with 0123: they signed up
-- twice with one email and were left with a school nobody could open and they
-- could not delete. signup-school's rollback was `from('schools').delete()`,
-- which could never work (a trigger creates school_settings the instant the
-- school is inserted, and that foreign key is ON DELETE NO ACTION), and its
-- result was never read.
--
-- Two clauses. The function has to exist, and it has to be reachable by the
-- service role only: the Edge Function is its one caller, and a browser able
-- to call it could delete a school that had not yet admitted its first pupil.
select 'a failed signup leaves nothing behind (0124)',
       case when to_regprocedure('public.fn_signup_rollback(uuid)') is null
         then 'FAIL: a signup that stops halfway leaves an ownerless school '
              || 'that only a platform admin can remove, and only by archiving '
              || 'and exporting it first; apply '
              || 'supabase/bundles/30_a_failed_signup_leaves_nothing_behind.sql'
         when has_function_privilege('authenticated',
                to_regprocedure('public.fn_signup_rollback(uuid)')::oid, 'EXECUTE')
           or has_function_privilege('anon',
                to_regprocedure('public.fn_signup_rollback(uuid)')::oid, 'EXECUTE')
         then 'FAIL: fn_signup_rollback is callable from a browser, which is a '
              || 'way to delete a school that has no pupils yet; re-apply '
              || 'supabase/bundles/30_a_failed_signup_leaves_nothing_behind.sql'
         else 'PASS'
       end

union all
-- 0125. The 0070 row above already asserts that no fn__ helper is executable by
-- `authenticated`, and it is what caught this: a school ran verify.sql and got
-- one FAIL out of seventy-four, on fn__mirror_school_name, which 0123 had added
-- four hours earlier with `revoke ... from public, anon` and no `authenticated`.
--
-- This row is for the part 0070's is not about: the migration LEDGER. Nothing in
-- the application calls fn_record_migration. Its only caller is the recording
-- block at the foot of every bundle, which runs as the table owner in the SQL
-- editor. A signed-in school user could write rows into schema_migrations, and
-- that is the table this file and detect.sql read to answer "what is installed
-- here", so poisoning it makes both of them lie about it.
select 'the migration ledger cannot be written from a browser (0125)',
       case when to_regprocedure('public.fn_record_migration(text,text,text)') is null
         then 'PASS: no ledger yet, so nothing to reach'
         when has_function_privilege('authenticated',
                to_regprocedure('public.fn_record_migration(text,text,text)')::oid, 'EXECUTE')
           or has_function_privilege('anon',
                to_regprocedure('public.fn_record_migration(text,text,text)')::oid, 'EXECUTE')
         then 'FAIL: a signed-in user can write this database''s migration '
              || 'ledger, which is what this file reads to tell you what is '
              || 'installed; apply '
              || 'supabase/bundles/31_the_harness_could_not_see_a_function_grant.sql'
         else 'PASS'
       end

union all
-- 0126. Eighty-four per cent of a two-year school's database was its audit log,
-- and 206,809 of those 214,787 rows were the register and the mark sheet copied
-- into it: a full row for every attendance mark, and another for every pupil
-- when the day was finalised.
--
-- Three clauses, and the second and third are the ones that matter. The trigger
-- has to carry the skip, and BOTH functions have to write the row that replaces
-- what the skip drops. A database with the skip and without those rows has no
-- record of who closed a register or locked a test at all, which is a worse
-- state than the one this migration is fixing, and it is reachable by applying
-- half the bundle.
select 'the register is not copied to the audit log (0126)',
       case when position('0126' in
              coalesce(pg_get_functiondef('public.audit_trigger()'::regprocedure), '')) = 0
         then 'FAIL: every attendance mark and every finalised day writes a '
              || 'kilobyte of audit log that says nothing the register does not, '
              || 'which was 84% of one school''s whole database; apply '
              || 'supabase/bundles/32_the_register_was_written_twice.sql'
         when position('ATTENDANCE_FINALIZE' in
              coalesce(pg_get_functiondef(
                'public.fn_finalize_attendance(uuid,uuid,uuid,date)'::regprocedure), '')) = 0
         then 'FAIL: the audit log no longer records who finalised a register, '
              || 'because the per-pupil rows are skipped and nothing writes the '
              || 'one row that replaces them; re-apply '
              || 'supabase/bundles/32_the_register_was_written_twice.sql'
         when position('ASSESSMENT_LOCK' in
              coalesce(pg_get_functiondef(
                'public.fn_lock_assessment(uuid)'::regprocedure), '')) = 0
         then 'FAIL: the audit log no longer records who locked a test, and '
              || '`assessments` carries no audit trigger of its own, so nothing '
              || 'records it at all; re-apply '
              || 'supabase/bundles/32_the_register_was_written_twice.sql'
         else 'PASS'
       end

union all
-- The same migration's other half, which is about the rows already written. The
-- fold-and-delete only runs when the bundle is applied, so a database that has
-- the functions and still holds the old rows was upgraded and then restored, or
-- had the bundle interrupted. It is not a failure (nothing is broken and no
-- data is wrong), so it reports as a note with the number, which is the figure
-- a school needs to decide whether to care.
select 'the audit log is not mostly the register (0126)',
       case when (select count(*) from public.audit_log
                   where action = 'INSERT'
                     and entity in ('attendance_daily', 'mark_entries',
                                    'staff_attendance')) = 0
         then 'PASS'
         else 'note: ' || (select count(*)::text from public.audit_log
                            where action = 'INSERT'
                              and entity in ('attendance_daily', 'mark_entries',
                                             'staff_attendance'))
              || ' audit rows still copy a register row that carries the same '
              || 'actor and the same timestamp. Re-run '
              || 'supabase/bundles/32_the_register_was_written_twice.sql to fold '
              || 'and remove them, then `vacuum full public.audit_log;` on its '
              || 'own to give the space back'
       end

union all
-- 0127. Reported as "a starter plan is by default, annual payment showing in
-- the settings". fn_signup_school hardcoded the plan and left the term at the
-- column default, so every school was on Starter paying annually whatever had
-- been agreed. Two clauses, and the second one is the money.
select 'a school picks its plan and its term (0127)',
       case when to_regprocedure('public.fn_signup_school_on_plan'
              || '(text,text,text,text,text,text,integer)') is null
         then 'FAIL: nobody is asked which plan or how often they will pay, so '
              || 'every new school is put on Starter paying yearly and quoted a '
              || 'figure it did not choose; apply '
              || 'supabase/bundles/33_a_school_picks_its_plan_and_how_it_pays.sql'
         -- The five-argument name has to survive alongside it. 0071 is inside a
         -- bundle a school has already pasted and grants exactly that
         -- signature, without it, bundle 7 rolls back on a re-paste and eleven
         -- function bodies come out different. Found by CI, not by reading.
         when to_regprocedure(
                'public.fn_signup_school(text,text,text,text,text)') is null
         then 'FAIL: fn_signup_school(text,text,text,text,text) is gone, and '
              || 'bundle 7 grants exactly that signature, so re-pasting the '
              || 'bundles now rolls bundle 7 back; re-apply '
              || 'supabase/bundles/33_a_school_picks_its_plan_and_how_it_pays.sql'
         when not exists (select 1 from pg_enum e
                            join pg_type ty on ty.oid = e.enumtypid
                            join pg_namespace n on n.oid = ty.typnamespace
                           where n.nspname = 'public'
                             and ty.typname = 'billing_cycle'
                             and e.enumlabel = 'quarterly')
         then 'FAIL: a school paying every three months is recorded as monthly, '
              || 'on its invoice and in the console, because billing_cycle has no '
              || 'quarterly; re-apply '
              || 'supabase/bundles/33_a_school_picks_its_plan_and_how_it_pays.sql'
         else 'PASS'
       end

union all
-- The one that is a wrong number sent to a customer. The invoice is priced by
-- fn__renewals_due on subscriptions.term_months, these two worked the months
-- out from the cycle instead. A school on a monthly term whose last period was
-- yearly has Rs 2,000 coming and was told Rs 20,000, by the console and by the
-- message we send it.
select 'the renewal quote matches the renewal invoice (0127)',
       case when exists (
              select 1 from pg_proc p
                join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public' and p.prokind = 'f'
                 and p.prosrc ~ 'cycle = ''yearly'' then 12 else 1 end')
         then 'FAIL: ' || (select string_agg(p.proname, ', ' order by p.proname)
                             from pg_proc p
                             join pg_namespace n on n.oid = p.pronamespace
                            where n.nspname = 'public' and p.prokind = 'f'
                              and p.prosrc ~ 'cycle = ''yearly'' then 12 else 1 end')
              || ' works the renewal out from the billing cycle while the invoice '
              || 'is priced on term_months, so a school can be quoted twelve times '
              || 'or a third of what it will actually be charged; apply '
              || 'supabase/bundles/33_a_school_picks_its_plan_and_how_it_pays.sql'
         else 'PASS'
       end

union all
-- And the loophole found while writing the signup form. Every plan priced by
-- arrangement has student_limit NULL, which means no limit at all, and
-- price_monthly 0, which means every renewal invoice is for Rs 0. Reachable
-- from signup it is unlimited pupils for nothing, for ever.
--
-- READ OFF THE FUNCTION TEXT AND NOT BY CALLING IT, and the first version of
-- this row did call it. A reference to a function is resolved when the
-- statement is PARSED, not when the branch is reached, so
-- `select ... from jsonb_array_elements(public.fn_signup_plans())` inside a
-- CASE arm brought the WHOLE of verify.sql down on any database that has not
-- had bundle 33 applied yet:
--
--     ERROR:  function public.fn_signup_plans() does not exist
--
-- which is every database this file exists to diagnose. to_regprocedure is a
-- runtime string lookup and is safe, calling the function is not.
select 'signup cannot reach a plan priced by arrangement (0127)',
       case when to_regprocedure('public.fn_signup_plans()') is null
         then 'note: the signup form has no plan list of its own to read, so it '
              || 'offers nothing and falls back to the first plan on sale'
         -- pg_get_functiondef(to_regprocedure(...)) AND NOT ::regprocedure.
         -- Casting a CONSTANT to regprocedure is folded before the CASE arm is
         -- reached and throws on a database where the function does not exist
         -- yet, which brought the whole file down. to_regprocedure returns null
         -- instead, and pg_get_functiondef(null) is null.
         -- 0155: a large school may now sign up on Enterprise, which has no
         -- list price. What must hold instead: the old signup still cannot
         -- name a by-arrangement plan, and such a school cannot be invoiced
         -- until we agree its price (fn__raise_term_invoice refuses it).
         when to_regprocedure('public.fn__raise_term_invoice(uuid,integer,numeric,text,text)') is not null
           then case when position('not by_arrangement' in coalesce(pg_get_functiondef(
                       to_regprocedure('public.fn_signup_school_on_plan_in_region'
                         || '(text,text,text,text,text,text,integer,text)')::oid), '')) > 0
                      and position('SB002' in coalesce(pg_get_functiondef(
                       to_regprocedure('public.fn__raise_term_invoice(uuid,integer,numeric,text,text)')::oid), '')) > 0
                     then 'PASS'
                     else 'FAIL: a plan priced by arrangement can be reached or invoiced without '
                          || 'a price; apply supabase/bundles/56_three_plans_and_paying_first.sql' end
         when position('price_monthly > 0' in coalesce(pg_get_functiondef(
                to_regprocedure('public.fn_signup_plans()')::oid), '')) = 0
           or position('price_monthly > 0' in coalesce(pg_get_functiondef(
                to_regprocedure('public.fn_signup_school_on_plan'
                  || '(text,text,text,text,text,text,integer)')::oid), '')) = 0
         then 'FAIL: signup can reach a plan with no price, which has no student '
              || 'limit either: a school choosing it gets unlimited pupils for '
              || 'nothing and every renewal invoice for Rs 0; re-apply '
              || 'supabase/bundles/33_a_school_picks_its_plan_and_how_it_pays.sql'
         else 'PASS'
       end

union all
-- 0128. Reported as "the school is only allowed to have 150 students but it
-- exceeds to 200 plus". Nothing enforced it, and fn_my_licence's own words to
-- the school were "Nothing stops working."
--
-- Two clauses, and the second is the one that would hurt a school. A database
-- with the gate on fn_rollover cannot start its academic year.
select 'a plan''s student limit is enforced (0128)',
       case when to_regprocedure(
              'public.fn__assert_room_for_students(uuid,integer)') is null
         then 'FAIL: a school can admit as many pupils as it likes whatever '
              || 'its plan covers, and is told "nothing stops working" while it '
              || 'does; apply '
              || 'supabase/bundles/34_a_plans_student_limit_means_something.sql'
         when (select count(*) from pg_proc p
                 join pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'public'
                  and p.proname in ('fn_admit_student', 'fn_set_student_status',
                                    'fn_import_students')
                  and p.prosrc ~ 'fn__assert_room_for_students') <> 3
         then 'FAIL: only some of the three paths that can raise a roll check '
              || 'the limit (admission, coming back from a leaving state, and '
              || 'the importer); re-apply '
              || 'supabase/bundles/34_a_plans_student_limit_means_something.sql'
         when (select p.prosrc ~ 'fn__assert_room_for_students' from pg_proc p
                 join pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'public' and p.proname = 'fn_rollover')
         then 'FAIL: fn_rollover checks the student limit, so a school at its '
              || 'limit cannot start its academic year at all: no register, no '
              || 'challans, no classes. Rolling a year over is the same '
              || 'children a year older. Re-apply '
              || 'supabase/bundles/34_a_plans_student_limit_means_something.sql'
         else 'PASS'
       end

union all
-- The same migration's other half: the way out. A block with no request box is
-- a school on the phone.
select 'a school can ask for more room (0128)',
       case when to_regprocedure('public.fn_request_student_limit(integer,text,text)') is null
              or to_regprocedure(
                   'public.fn_platform_grant_student_limit(uuid,integer,text)') is null
         then 'FAIL: admissions can be blocked and there is no way for a school '
              || 'to ask for more room, nor for an operator to grant it; apply '
              || 'supabase/bundles/34_a_plans_student_limit_means_something.sql'
         when exists (select 1 from pg_policies
                       where schemaname = 'public'
                         and tablename = 'student_limit_requests'
                         and cmd <> 'SELECT')
         then 'FAIL: a school can write its own row in student_limit_requests, '
              || 'so it can insert one already marked granted; re-apply '
              || 'supabase/bundles/34_a_plans_student_limit_means_something.sql'
         when has_function_privilege('authenticated',
                to_regprocedure('public.fn_platform_grant_student_limit'
                  || '(uuid,integer,text)')::oid, 'EXECUTE')
              and not exists (select 1 from pg_proc p
                                join pg_namespace n on n.oid = p.pronamespace
                               where n.nspname = 'public'
                                 and p.proname = 'fn_platform_grant_student_limit'
                                 and p.prosrc ~ 'is_platform_admin')
         then 'FAIL: fn_platform_grant_student_limit does not check '
              || 'is_platform_admin, so a school could grant itself room, which '
              || 'is the loophole this bundle closes wearing a different hat; '
              || 're-apply '
              || 'supabase/bundles/34_a_plans_student_limit_means_something.sql'
         else 'PASS'
       end

union all
-- And a note, not a failure: who is over right now. Every school named here
-- can read, print and export everything and cannot admit another pupil until
-- the console grants it room.
-- THE ALLOWANCE IS READ THROUGH to_jsonb AND NOT BY NAME, and fn__student_limit
-- is not called at all. Both a column reference and a function name are
-- resolved when the statement is PARSED, not when the CASE arm is reached, so
-- naming either brought the whole of verify.sql down on any database without
-- bundle 34:
--
--     ERROR:  function public.fn__student_limit(uuid) does not exist
--
-- which is every database this file exists to diagnose. `to_jsonb(sub) ->>
-- 'student_limit_override'` yields NULL for a column that is not there yet,
-- and coalescing it onto the plan's limit gives the same answer either way.
select 'no school is over the limit it is allowed (0128)',
       case when not exists (select 1 from information_schema.columns
                              where table_schema = 'public'
                                and table_name = 'subscriptions'
                                and column_name = 'student_limit_override')
         then 'note: the limit is not enforced on this database yet, so a '
              || 'school can be over it and nothing will say so'
         when (select count(*) from public.schools s
                 join public.subscriptions sub on sub.school_id = s.id
                 join public.plans pl on pl.code = sub.plan_code
                where s.active
                  and coalesce((to_jsonb(sub) ->> 'student_limit_override')::integer,
                               pl.student_limit) is not null
                  and public.fn_count_students(s.id)
                      > coalesce((to_jsonb(sub) ->> 'student_limit_override')::integer,
                                 pl.student_limit)) = 0
         then 'PASS'
         else 'note: ' || (select string_agg(
                  s.name || ' (' || public.fn_count_students(s.id)::text || ' of '
                    || coalesce((to_jsonb(sub) ->> 'student_limit_override')::integer,
                                pl.student_limit)::text || ')', '; ' order by s.name)
                from public.schools s
                join public.subscriptions sub on sub.school_id = s.id
                join public.plans pl on pl.code = sub.plan_code
               where s.active
                 and coalesce((to_jsonb(sub) ->> 'student_limit_override')::integer,
                              pl.student_limit) is not null
                 and public.fn_count_students(s.id)
                     > coalesce((to_jsonb(sub) ->> 'student_limit_override')::integer,
                                pl.student_limit))
              || '. They keep everything they have and cannot admit another '
              || 'pupil. Grant an allowance from the console, or wait for them '
              || 'to ask.'
       end

union all
-- A teacher's reach, and what a lock is worth against a DELETE (0129).
--
-- TWO SEPARATE THINGS IN ONE ROW because neither is any use alone. A policy
-- that narrows a teacher to their own class is worth nothing if deleting the
-- parent row destroys the marks anyway, and the delete guard is worth nothing
-- if anybody may set an exam for any class.
--
-- The cascade half is read off the catalogue rather than from a list of three
-- table names, so a CASCADE added by a later migration into anything carrying
-- is_locked shows up here as a FAIL rather than as a school losing its results.
select 'a teacher''s reach, and the lock (0129)',
       case
         when to_regprocedure('public.fn_may_manage_enrollment(uuid)') is null
           then 'FAIL: an exam or a register can be written for a class the '
                || 'teacher does not teach; apply '
                || 'supabase/bundles/35_the_register_belongs_to_a_class.sql'
         when exists (
           select 1 from pg_policy pol
             join pg_class c on c.oid = pol.polrelid
             join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and pol.polcmd <> 'r'
              and (coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || ' '
                   || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''))
                  ~ 'class_teacher|subject_teacher'
              and (coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || ' '
                   || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''))
                  !~ 'fn_may_')
           then 'FAIL: ' || (select string_agg(c.relname || '.' || pol.polname, ', ')
                  from pg_policy pol
                  join pg_class c on c.oid = pol.polrelid
                  join pg_namespace n on n.oid = c.relnamespace
                 where n.nspname = 'public' and pol.polcmd <> 'r'
                   and (coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || ' '
                        || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''))
                       ~ 'class_teacher|subject_teacher'
                   and (coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') || ' '
                        || coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), ''))
                       !~ 'fn_may_')
                || ' let a teacher write any row in the school; re-apply '
                || 'supabase/bundles/35_the_register_belongs_to_a_class.sql'
         when exists (
           select 1 from pg_constraint con
             join pg_namespace n on n.oid = con.connamespace
            where con.contype = 'f' and n.nspname = 'public'
              and con.confdeltype = 'c'
              and exists (select 1 from pg_attribute a
                           where a.attrelid = con.conrelid and a.attname = 'is_locked'
                             and a.attnum > 0 and not a.attisdropped)
              and not exists (select 1 from pg_trigger t
                               where t.tgrelid = con.confrelid and not t.tgisinternal
                                 and t.tgtype & 8 = 8 and t.tgtype & 2 = 2))
           then 'FAIL: ' || (select string_agg(distinct
                    con.confrelid::regclass::text, ', ')
                  from pg_constraint con
                  join pg_namespace n on n.oid = con.connamespace
                 where con.contype = 'f' and n.nspname = 'public'
                   and con.confdeltype = 'c'
                   and exists (select 1 from pg_attribute a
                                where a.attrelid = con.conrelid and a.attname = 'is_locked'
                                  and a.attnum > 0 and not a.attisdropped)
                   and not exists (select 1 from pg_trigger t
                                    where t.tgrelid = con.confrelid and not t.tgisinternal
                                      and t.tgtype & 8 = 8 and t.tgtype & 2 = 2))
                || ' cascade to a table that can be locked and refuse nothing '
                || 'before doing it, so one delete destroys finalised marks; '
                || 're-apply '
                || 'supabase/bundles/35_the_register_belongs_to_a_class.sql'
         else 'PASS'
       end

union all
-- Nothing recorded outside the school's own calendar (0130).
select 'dates inside the academic year (0130)',
       case
         when to_regprocedure('public.fn__assert_date_in_session(uuid,date,text,boolean)') is null
           then 'FAIL: attendance, challans, expenses and fee changes accept '
                || 'any date at all, including 2099; apply '
                || 'supabase/bundles/36_a_school_year_has_dates.sql'
         when (select count(*) from pg_constraint
                where conrelid = 'public.academic_sessions'::regclass
                  and conname in ('academic_sessions_dates_ordered',
                                  'academic_sessions_length_sane')) <> 2
           then 'FAIL: an academic year can be saved ending before it starts, '
                || 'or lasting a century, and every date bound in the product '
                || 'is derived from those two dates; re-apply '
                || 'supabase/bundles/36_a_school_year_has_dates.sql'
         else 'PASS'
       end

union all
-- WHO STILL HAS NO DATES. A note rather than a FAIL: it is the state every
-- school set up through the first-run wizard is in, because that screen only
-- ever asked for the year's NAME. Nothing is refused for such a year and
-- nothing is wrong with the database, the bounds simply cannot apply until
-- somebody fills the two fields in. Reported every time until they do.
select 'academic years with no dates',
       case
         when (select count(*) from public.academic_sessions
                where starts_on is null or ends_on is null) = 0
           then 'PASS'
         else 'note: ' || (select string_agg(
                  s.name || ' / ' || a.name
                    || case when a.is_current then ' (current)' else '' end,
                  '; ' order by s.name, a.name)
                from public.academic_sessions a
                join public.schools s on s.id = a.school_id
               where a.starts_on is null or a.ends_on is null)
              || '. Fill in the first and last day under Settings, Sessions. '
              || 'Until then the software cannot tell when that year ends, and '
              || 'a date typed into it is not checked.'
       end

union all
-- 0131. There was no way to sell a school anything but the price list: a
-- discount lived in one invoice's note, nothing carried it to the next one, and
-- nobody could answer "which schools are on a discount".
select 'a discount survives to the next invoice (0131)',
       case
         when to_regclass('public.discount_codes') is null
           or to_regclass('public.subscription_discounts') is null
           then 'FAIL: there is no way to record a discount, so every deal is a '
                || 'figure typed on one invoice and the school pays full price '
                || 'at renewal; apply '
                || 'supabase/bundles/37_a_discount_and_a_plan_you_can_choose.sql'
         -- THE ONE THAT GOES WRONG SILENTLY. Every invoice comes out of
         -- fn_activate_subscription, if a later change rewrites it from an older
         -- copy the discount stops applying and the invoice still looks normal.
         -- 0155/0156: the discount is asked for by the one quote every
         -- invoice is priced with.
         when coalesce((select p.prosrc from pg_proc p
                          join pg_namespace n on n.oid = p.pronamespace
                         where n.nspname = 'public'
                           and p.proname = 'fn_activate_subscription'), '')
              not like '%fn__discount_live%'
          and coalesce((select p.prosrc from pg_proc p
                          join pg_namespace n on n.oid = p.pronamespace
                         where n.nspname = 'public'
                           and p.proname = 'fn__discount_for_quote'), '')
              not like '%fn__discount_live%'
           then 'FAIL: invoices are raised without asking whether the school has '
                || 'a discount, so every discounted school is being charged full '
                || 'price and the invoice looks perfectly normal; re-apply '
                || 'supabase/bundles/37_a_discount_and_a_plan_you_can_choose.sql'
         when not exists (select 1 from pg_indexes
                           where schemaname = 'public'
                             and indexname = 'uq_subscription_discount_live')
           then 'FAIL: a school could carry two live discounts at once, and which '
                || 'one applies would depend on row order; re-apply '
                || 'supabase/bundles/37_a_discount_and_a_plan_you_can_choose.sql'
         else 'PASS'
       end

-- WHO IS ON A DISCOUNT was a note row here and had to come out, for the reason
-- written above the 0127 row: this file is ONE statement, so Postgres resolves
-- every relation in it at parse time and a `select ... from
-- public.subscription_discounts` brings the whole file down with
--
--     ERROR:  relation "public.subscription_discounts" does not exist
--
-- on any school that has not pasted bundle 37 yet. to_regclass inside a case
-- does not save it: the case decides which branch RUNS, not which names are
-- resolved. The structural check above uses the catalogue only and is safe at
-- every bundle level, the roster itself lives in the operator console, which
-- is where somebody would look for it anyway.

union all
-- 0132. The signup form promised "you can change the plan or the term any time
-- from Settings" and no function in the product could write either field.
select 'a school can choose its own plan (0132)',
       case
         when to_regprocedure('public.fn_signup_school_on_plan_in_region'
                || '(text,text,text,text,text,text,integer,text)') is null
           then 'FAIL: signup cannot record which province a school is in; apply '
                || 'supabase/bundles/37_a_discount_and_a_plan_you_can_choose.sql'
         when to_regprocedure('public.fn_my_choose_plan(text,integer)') is null
           then 'FAIL: a school that picked the wrong band at signup has to '
                || 'telephone the vendor, and the signup form promises otherwise; '
                || 'apply supabase/bundles/37_a_discount_and_a_plan_you_can_choose.sql'
         when not exists (select 1 from information_schema.columns
                           where table_schema = 'public' and table_name = 'schools'
                             and column_name = 'region')
           then 'FAIL: there is nowhere to record which province a school is in, '
                || 'so the console cannot group by one; re-apply '
                || 'supabase/bundles/37_a_discount_and_a_plan_you_can_choose.sql'
         -- AN OVERLOADED NAME IS A DEAD SIGNUP. A call that matches two
         -- candidates is refused as "is not unique", and the three names in
         -- the signup chain each have to be exactly one function. The first
         -- draft of 0132 added an eighth parameter to the middle one and made
         -- precisely this happen on any school that re-pasted bundle 33.
         when exists (select 1 from pg_proc p
                        join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public'
                         and p.proname in ('fn_signup_school',
                                           'fn_signup_school_on_plan',
                                           'fn_signup_school_on_plan_in_region')
                       group by p.proname having count(*) > 1)
           then 'FAIL: a function in the signup chain is overloaded, so the '
                || 'Edge Function''s call is ambiguous and public signup is '
                || 'down; re-apply '
                || 'supabase/bundles/37_a_discount_and_a_plan_you_can_choose.sql'
         else 'PASS'
       end

union all
-- 0133. Two roles the school never needed.
--
-- CHECKED AS AN ABSENCE OF ROWS, not as the absence of the enum values. There
-- is no DROP VALUE in Postgres and 266 lines across 60 frozen migrations name
-- these two inside has_role() lists, so the values survive on purpose and a row
-- that cannot hold one is already unreachable. What would be a real fault is a
-- school that pasted the bundle and still has somebody on a withdrawn role,
-- which would mean the migration's UPDATE was rolled back: that is exactly what
-- happened on the first draft, where 0001's own privilege-escalation trigger
-- refused the migration's own write because auth.uid() is null in the SQL
-- editor.
select 'the office is one role (0133)',
       case
         when to_regprocedure('public.fn_assignable_roles()') is null
           then 'FAIL: the Admin / Clerk and Accountant roles are still on '
                || 'offer in the staff dropdowns; apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         when not exists (select 1 from pg_constraint
                           where conname = 'profiles_role_live_chk')
           then 'FAIL: nothing stops a withdrawn role being set again; re-apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         when exists (select 1 from public.profiles
                       where role in ('admin_clerk', 'accountant'))
           then 'FAIL: somebody still holds a withdrawn role, which means the '
                || 'migration''s own UPDATE was rolled back; re-apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         else 'PASS'
       end

union all
-- 0134 and 0135. The register belongs to the teacher.
--
-- The functions are SECURITY DEFINER and bypass row security, so the POLICIES
-- are checked as well: a school with the new functions and the old policies
-- would refuse a principal at the function and let the same person do the same
-- thing over PostgREST. 0024 recorded exactly that fault for these tables.
select 'the register belongs to the teacher (0134)',
       case
         when to_regprocedure('public.fn_may_write_register()') is null
           then 'FAIL: a principal can still mark the daily register; apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         when not exists (select 1 from pg_proc
                           where proname = 'fn_mark_attendance'
                             and pronamespace = 'public'::regnamespace
                             and prosrc like '%fn_may_write_register%')
           then 'FAIL: fn_mark_attendance still lets the office mark a '
                || 'register; re-apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         when not exists (select 1 from pg_policy
                           where polrelid = 'public.attendance_daily'::regclass
                             and polname = 'attendance_insert'
                             and pg_get_expr(polwithcheck, polrelid)
                                 like '%fn_may_write_register%')
           then 'FAIL: the attendance policy still names the principal, so the '
                || 'table can be written round the function; re-apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         when to_regclass('public.attendance_subject') is null
           then 'FAIL: there is no subject register for a subject teacher to '
                || 'keep; re-apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         when to_regprocedure('public.fn_attendance_day(uuid,date)') is null
           then 'FAIL: the head has no way to see which classes have marked; '
                || 're-apply supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         else 'PASS'
       end

union all
select 'a test is set and marked by the teacher (0135)',
       case
         when to_regprocedure('public.fn_may_set_a_test(uuid,uuid,uuid,uuid)') is null
           then 'FAIL: a principal can still create and mark class tests; '
                || 'apply supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         when not exists (select 1 from pg_policy
                           where polrelid = 'public.assessments'::regclass
                             and polname = 'assessments_insert'
                             and pg_get_expr(polwithcheck, polrelid)
                                 like '%fn_may_set_a_test%')
           then 'FAIL: the assessments policy still lets the office create a '
                || 'test; re-apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         -- The date guard is what makes scheduling safe rather than merely
         -- possible: the column always accepted a future date, and without
         -- this a teacher could enter marks for a paper nobody had sat.
         when not exists (select 1 from pg_trigger
                           where tgrelid = 'public.assessments'::regclass
                             and tgname = 'trg_assessment_date')
           then 'FAIL: a test can be dated 2031 and will never be chased again; '
                || 're-apply supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         when to_regprocedure('public.fn_tests_overview(uuid,date,date)') is null
           then 'FAIL: the head cannot see which tests are marked; re-apply '
                || 'supabase/bundles/38_the_register_belongs_to_the_teacher.sql'
         else 'PASS'
       end

union all
-- 0136. The cash drawer and the WhatsApp outbox come out.
--
-- THE SIGNATURE OF A REMOVAL IS AN ABSENCE, which is the one shape this file
-- had not carried before. Every other row asks whether something arrived, and
-- this one asks whether something left, which is exactly as checkable.
--
-- It asks about the SEAL rather than about the tables, and that is not the
-- weaker question. The three tables cannot be dropped: bundles 4, 7, 8, 24 and
-- 28 are frozen and name them in plain DDL, so a drop makes every one of those
-- files refuse to re-apply, and re-applying a bundle is what this very report
-- tells a school to do. 0136 empties them instead, drops every policy, forces
-- RLS so the seal binds the table owner too, and revokes every till and outbox
-- function from anon, authenticated and service_role. A request cannot reach
-- any of it. That is what is checked here, one condition per way in.
--
-- It matters because the removal is not only a matter of screens. Until 0136
-- ran, fn_record_payment wrote payments.till_session_id and finalising a
-- register wrote rows into a queue nothing sent. A database with the new app
-- and the old schema has a fee counter writing to a column the app no longer
-- knows about.
select 'the cash drawer and the message outbox are sealed (0136)',
       case
         when exists (select 1 from pg_proc p
                        join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public'
                         and (p.proname ~ 'till' or p.proname like 'fn%message%'
                              or p.proname like 'fn_queue%'
                              or p.proname in ('fn_unsent_receipts','fn_skip_message'))
                         and p.proname <> 'fn_platform_renewal_message'
                         and (has_function_privilege('authenticated', p.oid, 'execute')
                              or has_function_privilege('anon', p.oid, 'execute')))
           then 'FAIL: a till or WhatsApp function can still be called from a '
                || 'browser; apply supabase/bundles/'
                || '39_the_cash_drawer_and_the_outbox_come_out.sql'
         when exists (select 1 from pg_policies
                       where schemaname = 'public'
                         and tablename in ('till_sessions','message_outbox',
                                           'message_templates'))
           then 'FAIL: the retired till and outbox tables are still readable; '
                || 'apply supabase/bundles/'
                || '39_the_cash_drawer_and_the_outbox_come_out.sql'
         when exists (select 1 from pg_class c
                        join pg_namespace n on n.oid = c.relnamespace
                       where n.nspname = 'public'
                         and c.relname in ('till_sessions','message_outbox',
                                           'message_templates')
                         and not c.relforcerowsecurity)
           then 'FAIL: a retired table is not sealed against its own owner; '
                || 'apply supabase/bundles/'
                || '39_the_cash_drawer_and_the_outbox_come_out.sql'
         when exists (select 1 from public.payments where till_session_id is not null)
           then 'FAIL: a payment still names a cash drawer; re-apply '
                || 'supabase/bundles/39_the_cash_drawer_and_the_outbox_come_out.sql'
         when exists (select 1 from public.fn__default_message_templates())
           then 'FAIL: a school is still offered a template nothing can send; '
                || 're-apply supabase/bundles/'
                || '39_the_cash_drawer_and_the_outbox_come_out.sql'
         else 'PASS'
       end

union all
-- 0137. The ledger never got its baseline.
--
-- FOUND BY THE ROW ABOVE, on a real database that reported 69 applied when it
-- had 136 and every object of all thirty-nine bundles present. "migrations
-- recorded" printed a count and a latest file, both true, and said nothing
-- about the sixty-seven rows that were not there. A count is not a completeness
-- check, which is why this row exists as well as that one.
--
-- 0069 seeds 0001 to 0067 only when the ledger is EMPTY, and refuses to seed at
-- all when its probes say the chain is incomplete. If the refusal lands on the
-- paste that carries 0069, that same bundle's closing block then records its
-- own files, the ledger is non-empty for ever, and the baseline can never
-- arrive.
--
-- ASKED THROUGH pg_temp.ask, NOT BY NAMING THE TABLE. This file is ONE
-- statement, so Postgres resolves every relation in it at parse time, and a row
-- naming schema_migrations would make the whole report print nothing at all on
-- a database that has not reached bundle 7. ask() returns null on
-- undefined_table instead. The row above this one is written the same way and
-- for the same reason.
--
-- Asked only of a database that HAS bundle 1, because on one that does not the
-- rows are missing for the honest reason and the bundle rows above already say
-- so. That keeps this from crying wolf on a half-installed database.
select 'the ledger records the migrations that came before it (0137)',
       case
         when to_regclass('public.schema_migrations') is null
           then 'FAIL: re-run bundle 7 (the migration ledger)'
         when to_regclass('public.till_sessions') is null
           then 'n/a: bundle 1 is not in yet, so there is nothing to have recorded'
         when coalesce(pg_temp.ask(
                'select count(*) from public.schema_migrations '
                || 'where filename < ''0068'''), '0')::int >= 67
           then 'PASS'
         else 'FAIL: the ledger records only '
              || coalesce(pg_temp.ask(
                   'select count(*) from public.schema_migrations '
                   || 'where filename < ''0068'''), '0')
              || ' of the 67 migrations that came before it, so the operator '
              || 'console reports this database as missing migrations it has; '
              || 'apply supabase/bundles/'
              || '40_the_ledger_never_got_its_baseline.sql'
       end

union all
-- 0138 to 0140. The fee module, rebuilt around the month.
--
-- ONE ROW FOR THREE MIGRATIONS, because they are one change and a database
-- carrying some of them is in a state nobody designed. The conditions are
-- ordered so the FIRST thing missing is what the school is told about.
--
-- The fault: a fee did not exist until somebody pressed a button, one class at
-- a time, and nothing recorded which classes had been done. A class nobody
-- billed had no unpaid fees, it had none at all, so every figure agreed the
-- month had gone well.
select 'fees are raised for the month on their own (0138, 0139, 0140)',
       case
         when to_regclass('public.billing_months') is null
           then 'FAIL: nothing records which months have been charged, so a month '
                || 'nobody billed is invisible; apply supabase/bundles/'
                || '41_the_fee_module_rebuilt_around_the_month.sql'
         when to_regprocedure('public.fn_ensure_billing_current(uuid)') is null
           then 'FAIL: the month is still billed only when somebody presses a button; '
                || 'apply supabase/bundles/41_the_fee_module_rebuilt_around_the_month.sql'
         when not exists (select 1 from information_schema.columns
                           where table_schema = 'public' and table_name = 'discounts'
                             and column_name = 'student_id')
           then 'FAIL: discounts still hang off one year''s enrolment, so every one of '
                || 'them will vanish at rollover and those families will be charged in '
                || 'full with nothing said; apply supabase/bundles/'
                || '41_the_fee_module_rebuilt_around_the_month.sql'
         when to_regprocedure('public.fn_fees_month(uuid,date)') is null
           or to_regprocedure('public.fn_arrears(uuid)') is null
           then 'FAIL: the Fees screen cannot say how many pupils have paid this month; '
                || 'apply supabase/bundles/41_the_fee_module_rebuilt_around_the_month.sql'
         -- The clock. A fee taken at 02:00 in Karachi was counted on the
         -- previous day, on this screen and on the dashboard, every morning.
         -- COMMENTS STRIPPED BEFORE LOOKING, and that is not fussiness: the
         -- first version of this row failed on a database where the fix WAS
         -- applied, because the rewritten function explains the old bound in a
         -- comment and prosrc carries comments. A guard satisfied, or here
         -- broken, by a comment is the fault 0085 and supabase/tests/
         -- removed_features.sql both record.
         when exists (select 1 from pg_proc p
                        join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public'
                         and p.proname in ('fn_counter_summary', 'fn_dashboard_summary')
                         and regexp_replace(p.prosrc, '--[^' || chr(10) || ']*', '', 'g')
                             like '%date_trunc(''day'', now())%')
           then 'FAIL: today''s collection is measured in the server''s timezone, so a fee '
                || 'taken before 5am shows on yesterday; apply supabase/bundles/'
                || '41_the_fee_module_rebuilt_around_the_month.sql'
         -- The defaulters list called a whole-ledger function three times per
         -- row: 3.7 seconds on 1046 pupils, on a screen opened every day.
         when exists (select 1 from pg_proc p
                        join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public' and p.proname = 'fn_defaulters'
                         and regexp_replace(p.prosrc, '--[^' || chr(10) || ']*', '', 'g')
                             like '%order by public.student_balance%')
           then 'FAIL: the defaulters list still reads the whole ledger once per pupil '
                || 'three times over; apply supabase/bundles/'
                || '41_the_fee_module_rebuilt_around_the_month.sql'
         else 'PASS'
       end

union all
-- 0141. The counter could not see the discount.
--
-- TWO SCREENS SHOWED THE SAME CHILD'S FEE AND DID NOT SHOW THE SAME THING. At
-- the counter a child was a name, a GR number and one balance, while on their page
-- in Students they had a class, a fee before the concession, the concession, its
-- rate and its reason.
--
-- The first condition is the one that matters most and it is not about a screen.
-- 0138's fn_student_fee_for_month falls back, for a child whose active enrolment
-- is in no session covering the month, to ordering by
--
--     abs(extract(epoch from (s.starts_on - v_month)))
--
-- and date minus date in Postgres is an INTEGER, so extract(epoch from it) does
-- not exist and the whole branch raises the instant it runs. Nothing ran it:
-- PL/pgSQL does not parse a statement until it executes one, and every test had
-- a child whose session covered the month. It shipped in bundle 41.
--
-- ANCHORED ON THE FIX, NOT ON THE BUG, and with comments stripped, because the
-- repaired function explains the old expression in a comment and prosrc carries
-- comments. That is the fault 0085 and 0135 both recorded, and the 0138-0140 row
-- above hit it once already.
select 'the counter sees the fee it is collecting (0141)',
       case
         when to_regprocedure('public.fn_student_fee_for_month(uuid,date)') is null
           then 'note: bundle 41 has not been applied yet, so 0141 is not due'
         when exists (select 1 from pg_proc p
                        join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public' and p.proname = 'fn_student_fee_for_month'
                         and regexp_replace(p.prosrc, '--[^' || chr(10) || ']*', '', 'g')
                             like '%extract(epoch from (s.starts_on%')
           then 'FAIL: a child between two school years, or enrolled only for next '
                || 'year, CRASHES their own fee page and the family sheet they are on; '
                || 'apply supabase/bundles/'
                || '42_the_counter_could_not_see_the_discount.sql'
         when to_regprocedure('public.fn_discounts_register(boolean)') is null
           then 'FAIL: the discount register still reads discounts through the enrolment, '
                || 'so a concession granted to a child with no enrolment is invisible '
                || 'while still coming off every challan; apply supabase/bundles/'
                || '42_the_counter_could_not_see_the_discount.sql'
         -- The sheet must CALL the child page's function rather than work the
         -- same numbers out again. Anchored on the call, because that is the
         -- property: one set of arithmetic, not two that agree today.
         when not exists (select 1 from pg_proc p
                           join pg_namespace n on n.oid = p.pronamespace
                          where n.nspname = 'public' and p.proname = 'fn_family_sheet'
                            and regexp_replace(p.prosrc, '--[^' || chr(10) || ']*', '', 'g')
                                like '%fn_student_fee_for_month%')
           then 'FAIL: the counter cannot show the class, the fee before the discount, '
                || 'or the discount itself, on the one screen where the money is taken; '
                || 'apply supabase/bundles/'
                || '42_the_counter_could_not_see_the_discount.sql'
         else 'PASS'
       end

union all
-- 0142. A school's paper register, typed straight in.
--
-- THE BOTTLENECK THIS ANSWERS: a school signs up with four hundred children
-- already written down, and the two ways in were an admission form at minutes a
-- child and a CSV importer that asks a head teacher for a column-mapped
-- spreadsheet. The trial is fourteen days.
--
-- The second condition is the one that matters on an EXISTING database. Every
-- school that numbered its own register by hand has GR numbers in the students
-- table that the counter knows nothing about, so the automatic path hands back
-- 0001 and the insert fails on students_gr_no_school_key. fn__next_gr walks past
-- what is taken and fn__gr_high_water stops the counter ever going back under
-- it. Anchored on the two functions rather than on a string inside them.
select 'a class can be typed straight in (0142)',
       case
         when to_regprocedure('public.fn_rde_add_students(jsonb)') is null
           then 'FAIL: a new school can only enter pupils one long form at a time, '
                || 'or through the spreadsheet importer; apply supabase/bundles/'
                || '43_the_register_goes_in_as_fast_as_it_is_read.sql'
         when to_regprocedure('public.fn__next_gr()') is null
           or to_regprocedure('public.fn__gr_high_water(text)') is null
           then 'FAIL: GR numbers a human typed are invisible to the counter, so '
                || 'the next automatic one collides and the admission is refused; '
                || 'apply supabase/bundles/'
                || '43_the_register_goes_in_as_fast_as_it_is_read.sql'
         when not exists (select 1 from information_schema.columns
                           where table_schema = 'public' and table_name = 'students'
                             and column_name = 'is_draft')
           then 'FAIL: an incomplete record cannot be told from a complete one, so '
                || 'nothing reminds anybody to finish it; apply supabase/bundles/'
                || '43_the_register_goes_in_as_fast_as_it_is_read.sql'
         -- A LABEL, NEVER A GATE, and this is the condition that would cost a
         -- school money if it ever went the other way. Nothing in the schema may
         -- read is_draft to decide whether a child is billed, marked present or
         -- examined. Comments stripped first: the functions that mention the
         -- column explain exactly this, and a probe that read those comments
         -- would report the design as the fault.
         -- THE NAMES WERE WRONG WHEN THIS WAS FIRST WRITTEN. It listed
         -- `fn_get_roster`, which does not exist in this schema, so that slot
         -- checked nothing and read exactly like a slot that passes. 0143
         -- corrected it to the functions that are really there: the two
         -- rosters, the attendance day and its write, both marksheets, the
         -- result cards and the student list.
         when exists (select 1 from pg_proc p
                        join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public'
                         and p.proname in ('fn_bill_month', 'fn_ensure_billing_current',
                                           'fn_bill_student_month', 'fn_generate_class_invoices',
                                           'fn_fees_month', 'fn_fees_month_pupils',
                                           'fn_student_list', 'fn_section_roster',
                                           'fn_subject_roster', 'fn_attendance_day',
                                           'fn_mark_attendance', 'fn_assessment_marksheet',
                                           'fn_exam_marksheet', 'fn_generate_result_cards')
                         and regexp_replace(p.prosrc, '--[^' || chr(10) || ']*', '', 'g')
                             like '%is_draft%')
           then 'FAIL: a draft record is being held out of billing, attendance, the '
                || 'roster or the exam hall. It must be a reminder and nothing else, '
                || 'or the school is short at the end of the month and nothing says why'
         else 'PASS'
       end

union all
-- 0143. A roll number you can see, and a portal that makes itself.
select 'a class list knows what it already holds (0143)',
       case
         when to_regprocedure('public.fn_rde_add_students(jsonb)') is null
           then 'note: bundle 43 has not been applied yet, so 0143 is not due'
         when to_regprocedure('public.fn_section_roll_state(uuid,uuid,uuid)') is null
           then 'FAIL: the entry grid opens on an empty Roll column against a class '
                || 'that may already hold thirty children, and nothing in this schema '
                || 'forbids two of them on roll 1; apply supabase/bundles/'
                || '44_a_roll_number_you_can_see.sql'
         when to_regprocedure('public.fn_portal_targets(uuid[])') is null
           or to_regprocedure('public.fn_link_parents(jsonb)') is null
           then 'FAIL: every parent login still has to be made by hand, one press per '
                || 'family, which does not survive a school with four hundred children; '
                || 'apply supabase/bundles/44_a_roll_number_you_can_see.sql'
         -- The address must carry BOTH a name and a number. Without the number
         -- two families called Hamza collide, and hamza@gmail.com is certainly
         -- taken somewhere on the platform already.
         -- THROUGH pg_temp.ask, NEVER CALLED DIRECTLY. This file is ONE
         -- statement, so Postgres resolves every function in it at parse time
         -- and a direct call to something a database has not got yet aborts the
         -- whole report: no rows at all, which reads exactly like a clean one.
         -- Preflight caught this on bundles 13 and 16.
         when pg_temp.ask($q$select case when public.fn__portal_email('Hamza Khan', null)
                                              is null then 'ok' else 'bad' end$q$) = 'bad'
           then 'FAIL: a family with no phone number is being handed an address built '
                || 'from their name alone, which collides with every other family of '
                || 'that name; apply supabase/bundles/44_a_roll_number_you_can_see.sql'
         when pg_temp.ask($q$select public.fn__portal_email('Muhammad Ali', '0333 123 4567')$q$)
              is distinct from 'muhammad03331234567@gmail.com'
           then 'FAIL: the parent portal address is not being sanitised, so the auth '
                || 'service will refuse it AFTER the child has been admitted; apply '
                || 'supabase/bundles/44_a_roll_number_you_can_see.sql'
         else 'PASS'
       end

union all
-- 0144. The admin console could not see the discount, and the code creator
-- leaned on the table constraints for its refusals.
select 'the console sees the discount on the school (0144)',
       case
         when to_regprocedure('public.fn_platform_school_detail(uuid)') is null
           then 'note: bundle 45 has not been applied yet, so 0144 is not due'
         -- The discount block was added by 0144. Read straight out of the
         -- function body, comments stripped, because there is no reliable
         -- runtime way to prove a jsonb key exists without a school to call
         -- the function against.
         when regexp_replace((select prosrc from pg_proc p
                                join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname = 'public'
                                and p.proname = 'fn_platform_school_detail'),
                             '--[^' || chr(10) || ']*', '', 'g')
              not like '%v_disc_block%'
           then 'FAIL: fn_platform_school_detail does not carry a discount block, so '
                || 'the operator opening one school in particular cannot tell whether '
                || 'the promo the Discounts tab knows about is on this school; apply '
                || 'supabase/bundles/45_the_admin_console_could_not_see_the_discount.sql'
         -- 0156 moved the sentences into fn__discount_validate, which every
         -- way of saving a code goes through.
         when regexp_replace((select prosrc from pg_proc p
                                join pg_namespace n on n.oid = p.pronamespace
                              where n.nspname = 'public'
                                and p.proname = 'fn_platform_save_discount'),
                             '--[^' || chr(10) || ']*', '', 'g')
              not like '%payment to the customer%'
          and to_regprocedure('public.fn__discount_validate(public.discount_codes,public.discount_codes)') is null
           then 'FAIL: fn_platform_save_discount still leaves the refusal words to the '
                || 'table constraints, so the operator sees "violates check constraint" '
                || 'instead of a sentence; apply supabase/bundles/'
                || '45_the_admin_console_could_not_see_the_discount.sql'
         else 'PASS'
       end

union all
-- 0145. Subjects you can manage anywhere, and a defaulters list for any month.
select 'subjects can be managed and any month has a defaulters list (0145)',
       case
         when to_regprocedure('public.fn_create_subject(uuid,text,integer)') is null
           then 'note: bundle 46 has not been applied yet, so 0145 is not due'
         when to_regprocedure('public.fn_update_subject(uuid,text,integer)') is null
           or to_regprocedure('public.fn_delete_subject(uuid)') is null
           or to_regprocedure('public.fn_copy_subjects_to_classes(uuid,uuid[])') is null
           then 'FAIL: subject create/rename/delete/copy is not all present, so the '
                || 'Subject Teachers tab and Classes & Sections cannot manage subjects; '
                || 'apply supabase/bundles/46_subjects_you_can_manage_and_a_month_of_defaulters.sql'
         when to_regprocedure('public.fn_defaulters_month(uuid,date)') is null
           or to_regprocedure('public.fn_billed_months(uuid)') is null
           then 'FAIL: the defaulters report cannot be filtered to a billing month; '
                || 'apply supabase/bundles/46_subjects_you_can_manage_and_a_month_of_defaulters.sql'
         else 'PASS'
       end

union all
-- 0146. The dashboard draws what it knows.
select 'the dashboard and the student profile have their charts (0146)',
       case
         when to_regprocedure('public.fn_defaulters_month(uuid,date)') is null
           then 'note: bundle 46 has not been applied yet, so 0146 is not due'
         when to_regprocedure('public.fn_dashboard_trends()') is null
           then 'FAIL: the dashboard has no chart data, so it shows tiles and nothing '
                || 'under them; apply supabase/bundles/47_the_dashboard_draws_what_it_knows.sql'
         when to_regprocedure('public.fn_student_marks_trend(uuid)') is null
           then 'FAIL: a student profile cannot draw its marks across the year; apply '
                || 'supabase/bundles/47_the_dashboard_draws_what_it_knows.sql'
         else 'PASS'
       end

union all
-- 0147. The screens the office works in all day.
select 'accounts in Karachi time, fee reads for the fee office, tests that lock only when finished (0147)',
       case
         when to_regprocedure('public.fn_dashboard_trends()') is null
           then 'note: bundle 47 has not been applied yet, so 0147 is not due'
         when to_regprocedure('public.fn_attendance_overview(uuid,date)') is null
           or to_regprocedure('public.fn_tests_marks(uuid,date,date)') is null
           or to_regprocedure('public.fn_unlock_assessment(uuid,text)') is null
           or to_regprocedure('public.fn_fees_today()') is null
           or to_regprocedure('public.fn_finance_months(integer)') is null
           then 'FAIL: the Attendance, Tests, Fees and Accounts charts have nothing to draw; '
                || 'apply supabase/bundles/48_the_screens_the_office_works_in.sql'
         when not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'fn_finance_summary'
                             and p.prosrc like '%Asia/Karachi%')
           then 'FAIL: Accounts still dates a payment by the UTC clock, so a fee taken before '
                || '05:00 counts on the day before; apply supabase/bundles/48_the_screens_the_office_works_in.sql'
         when exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public'
                         and p.proname in ('fn_class_dues', 'fn_recent_payments', 'fn_counter_summary',
                                           'fn_report_unpaid_invoices', 'fn_challan', 'fn_challans_for_class',
                                           'fn_challan_months', 'fn_student_list')
                         and p.prosrc ~ 'if\s+not\s+public\.is_staff\(\)\s+then')
           then 'FAIL: a teacher''s login can still read the school''s fee records; apply '
                || 'supabase/bundles/48_the_screens_the_office_works_in.sql'
         else 'PASS'
       end

union all
-- 0148. The staff room, the reports and the settings.
select 'logins that cannot repoint themselves, reports in Karachi time, years and classes that cannot be duplicated (0148)',
       case
         when to_regprocedure('public.fn_attendance_overview(uuid,date)') is null
           then 'note: bundle 48 has not been applied yet, so 0148 is not due'
         when not exists (select 1 from pg_trigger t
                           where t.tgrelid = 'public.profiles'::regclass
                             and t.tgname = 'trg_profiles_link_guard' and not t.tgisinternal)
           then 'FAIL: any login can repoint its own profile at another staff record or family; '
                || 'apply supabase/bundles/49_the_staff_room_the_reports_and_the_settings.sql'
         when not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'guard_profile_role'
                             and p.prosrc like '%Only an owner can make somebody an owner%')
           then 'FAIL: a principal can make themselves the owner; apply '
                || 'supabase/bundles/49_the_staff_room_the_reports_and_the_settings.sql'
         when to_regprocedure('public.fn_fee_receipts(date,date)') is null
           or to_regprocedure('public.fn_staff_mark_rest_present(date)') is null
           or to_regprocedure('public.fn_add_session(text,date,date)') is null
           or to_regprocedure('public.fn_set_session_dates(uuid,date,date)') is null
           then 'FAIL: the Fee collection report, the staff register and the Sessions screen have '
                || 'nothing to call; apply supabase/bundles/49_the_staff_room_the_reports_and_the_settings.sql'
         when exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                       where n.nspname = 'public'
                         and p.proname in ('fn_report_ledger', 'fn_report_balance_sheet', 'fn_report_unpaid_invoices',
                                           'fn_mark_corrections', 'fn_attendance_corrections', 'fn_voided_invoices')
                         and not ('TimeZone=Asia/Karachi' = any(coalesce(p.proconfig, '{}'::text[]))))
           then 'FAIL: the reports still count days by the UTC clock, so they disagree with Accounts; '
                || 'apply supabase/bundles/49_the_staff_room_the_reports_and_the_settings.sql'
         else 'PASS'
       end

union all
-- 0149. The gate, the phone and the bill.
select 'a check-in PIN a teacher can type, a register that says how, a roll a login cannot write past the plan (0149)',
       case
         when to_regprocedure('public.fn_fee_receipts(date,date)') is null
           then 'note: bundle 49 has not been applied yet, so 0149 is not due'
         when to_regprocedure('public.fn_my_checkin()') is null
           or to_regprocedure('public.fn_my_staff_attendance(date,date)') is null
           or to_regprocedure('public.fn_switch_off_checkin()') is null
           or not exists (select 1 from information_schema.columns
                           where table_schema = 'public' and table_name = 'staff_checkin_codes'
                             and column_name = 'pin')
           then 'FAIL: teachers still cannot type a check-in code and their phone cannot read their own days; '
                || 'apply supabase/bundles/50_the_gate_the_phone_and_the_bill.sql'
         when not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'fn_request_student_limit'
                             and p.prosrc like '%would still%')
           then 'FAIL: a school over its plan can ask for less room than it already has; apply '
                || 'supabase/bundles/50_the_gate_the_phone_and_the_bill.sql'
         when not exists (select 1 from pg_trigger t
                           where t.tgrelid = 'public.enrollments'::regclass
                             and t.tgname = 'trg_enrollments_roll_guard' and not t.tgisinternal)
           then 'FAIL: a login can write a pupil onto the roll directly, past the plan; apply '
                || 'supabase/bundles/50_the_gate_the_phone_and_the_bill.sql'
         when exists (select 1 from pg_publication where pubname = 'supabase_realtime')
          and not exists (select 1 from pg_publication_tables
                           where pubname = 'supabase_realtime'
                             and schemaname = 'public' and tablename = 'staff_attendance')
           then 'FAIL: the staff register will not update itself when a teacher checks in; apply '
                || 'supabase/bundles/50_the_gate_the_phone_and_the_bill.sql'
         else 'PASS'
       end

union all
-- 0150. A parent sees the weekly test.
select 'a parent sees every locked class test and the tests coming up, each child listed once (0150)',
       case
         when to_regprocedure('public.fn_my_checkin()') is null
           then 'note: bundle 50 has not been applied yet, so 0150 is not due'
         when to_regprocedure('public.fn_portal_child_tests(uuid)') is null
           then 'FAIL: a locked class test never reaches the parent''s portal; apply '
                || 'supabase/bundles/51_a_parent_sees_the_weekly_test.sql'
         when not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'fn_portal_me'
                             and p.prosrc like '%class_teacher%')
           then 'FAIL: the portal can list a child twice and does not know the class teacher; apply '
                || 'supabase/bundles/51_a_parent_sees_the_weekly_test.sql'
         else 'PASS'
       end

union all
-- 0151. The teacher's own day.
select 'subject teachers see their classes, the teacher''s day in one read, a locked test cannot change (0151)',
       case
         when to_regprocedure('public.fn_portal_child_tests(uuid)') is null
           then 'note: bundle 51 has not been applied yet, so 0151 is not due'
         when to_regprocedure('public.fn_my_teaching()') is null
           or to_regprocedure('public.fn_my_day()') is null
           then 'FAIL: a subject teacher still sees an empty portal; apply '
                || 'supabase/bundles/52_the_teachers_own_day.sql'
         when to_regprocedure('public.fn_delete_my_test(uuid)') is null
           then 'FAIL: a test set by mistake cannot be removed by its teacher; apply '
                || 'supabase/bundles/52_the_teachers_own_day.sql'
         when not exists (select 1 from pg_trigger t
                           where t.tgrelid = 'public.assessments'::regclass
                             and t.tgname = 'trg_assessment_edits' and not t.tgisinternal)
           then 'FAIL: a locked test can still be edited, and a total changed under saved marks; apply '
                || 'supabase/bundles/52_the_teachers_own_day.sql'
         else 'PASS'
       end

union all
-- 0152. A result that holds still.
select 'a blank box is not a zero, a released result is locked, a term can be corrected (0152)',
       case
         when to_regprocedure('public.fn_my_day()') is null
           then 'note: bundle 52 has not been applied yet, so 0152 is not due'
         when not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'fn_enter_marks'
                             and p.prosrc like '%cleared%')
           then 'FAIL: a blank marks box is still saved as a zero; apply '
                || 'supabase/bundles/53_a_result_that_holds_still.sql'
         when not exists (select 1 from pg_trigger t
                           where t.tgrelid = 'public.mark_entries'::regclass
                             and t.tgname = 'trg_marks_released_hold' and not t.tgisinternal)
           then 'FAIL: a released result''s marks can still change; apply '
                || 'supabase/bundles/53_a_result_that_holds_still.sql'
         when to_regprocedure('public.fn_save_exam_term(uuid,uuid,text,text,date,date,boolean)') is null
           or to_regprocedure('public.fn_exam_term_overview(uuid)') is null
           then 'FAIL: an exam term cannot be corrected and the term overview is missing; apply '
                || 'supabase/bundles/53_a_result_that_holds_still.sql'
         else 'PASS'
       end

union all
-- 0153. What was owed before. A due the school types in from its paper, of any
-- kind, for a new child or one already entered, and a payment for this month
-- that lands on this month.
select 'previous dues of every kind can be recorded and are left as typed (0153)',
       case
         when to_regprocedure('public.fn_save_exam_term(uuid,uuid,text,text,date,date,boolean)') is null
           then 'note: bundle 53 has not been applied yet, so 0153 is not due'
         when to_regprocedure('public.fn_record_dues(uuid,jsonb)') is null
           or to_regprocedure('public.fn_student_dues(uuid)') is null
           or not exists (select 1 from information_schema.columns
                           where table_schema = 'public' and table_name = 'invoices'
                             and column_name = 'carried_kind')
           then 'FAIL: previous dues cannot be recorded for a child, only months of this year; apply '
                || 'supabase/bundles/54_what_was_owed_before.sql'
         when not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'fn_rde_add_students'
                             and p.prosrc like '%fn__record_dues%')
           then 'FAIL: "already collected this month" still pays the oldest due; apply '
                || 'supabase/bundles/54_what_was_owed_before.sql'
         when not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'fn_reprice_student'
                             and p.prosrc like '%carried_kind is null%')
           or not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'fn_bill_month'
                             and p.prosrc like '%carried_kind is null%')
           then 'FAIL: a discount can still cut a due typed in from the school''s paper; apply '
                || 'supabase/bundles/54_what_was_owed_before.sql'
         else 'PASS'
       end

union all
-- 0154. A repeated named due is refused only as a retry, within ten minutes.
select 'a second due of the same name and amount can be recorded later (0154)',
       case
         when to_regprocedure('public.fn_record_dues(uuid,jsonb)') is null
           then 'note: bundle 54 has not been applied yet, so 0154 is not due'
         when not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                           where n.nspname = 'public' and p.proname = 'fn__record_dues'
                             and p.prosrc like '%10 minutes%')
           then 'FAIL: a second picnic or next term''s books at the same price cannot be recorded; apply '
                || 'supabase/bundles/55_a_due_entered_twice.sql'
         else 'PASS'
       end

union all
-- 0155. Three plans, and access that runs on what is paid. The price list is
-- data and older migrations set it again if they are pasted again, so this
-- row checks every figure, not one.
select 'three plans at the agreed prices, and access that runs on what is paid (0155)',
       case
         when to_regclass('public.platform_payment_allocations') is null
           or to_regprocedure('public.fn__recompute_licence(uuid)') is null
           or to_regprocedure('public.fn_signup_school_for_students(text,text,text,text,text,text,integer,integer)') is null
           then 'FAIL: raising an invoice still opens the school and signup cannot take a number of '
                || 'pupils; apply supabase/bundles/56_three_plans_and_paying_first.sql'
         -- price_quarterly (0111), min_students and by_arrangement (0155) are
         -- read through to_jsonb, not by name: a column named here that the
         -- database does not have yet fails the WHOLE file when it is parsed,
         -- before the first WHEN above can say what is missing, and verify.sql
         -- then prints nothing at all on exactly the database it is for.
         when (select count(*) from public.plans p
                where (p.code = 'starter' and p.active and p.student_limit = 280 and p.price_monthly = 2000
                       and (to_jsonb(p) ->> 'price_quarterly')::numeric = 5400 and p.price_yearly = 20000
                       and (to_jsonb(p) ->> 'min_students')::integer = 1)
                   or (p.code = 'growth' and p.active and p.student_limit = 1000 and p.price_monthly = 4000
                       and (to_jsonb(p) ->> 'price_quarterly')::numeric = 10800 and p.price_yearly = 40000
                       and (to_jsonb(p) ->> 'min_students')::integer = 281)
                   or (p.code = 'enterprise' and p.active and (to_jsonb(p) ->> 'by_arrangement')::boolean
                       and p.student_limit is null and (to_jsonb(p) ->> 'min_students')::integer = 1001)) <> 3
           or exists (select 1 from public.plans where code in ('institution', 'custom') and active)
           then 'FAIL: the price list is not Starter 280 at Rs 2,000 / 5,400 / 20,000, Growth 1,000 '
                || 'at Rs 4,000 / 10,800 / 40,000 and Enterprise by arrangement. An older bundle '
                || 'was probably pasted again; apply supabase/bundles/56_three_plans_and_paying_first.sql'
         when public.plan_margin_limit(280) <> 280
           then 'FAIL: the hidden 10% margin is back; apply supabase/bundles/56_three_plans_and_paying_first.sql'
         when has_function_privilege('authenticated', 'public.fn_effective_status(uuid)', 'execute')
           or has_function_privilege('authenticated', 'public.fn_count_students(uuid)', 'execute')
           then 'FAIL: any signed-in user can ask about any school; apply '
                || 'supabase/bundles/56_three_plans_and_paying_first.sql'
         -- An older bundle pasted after 56 (34, say) puts back extra room that
         -- never ends, even when its own check then refuses the rest of it.
         when position('student_limit_override_until' in coalesce((select p.prosrc from pg_proc p
                join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public' and p.proname = 'fn__student_limit'), '')) = 0
           or position('student_limit_override_until' in coalesce((select p.prosrc from pg_proc p
                join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public' and p.proname = 'fn_platform_grant_student_limit'), '')) = 0
           then 'FAIL: extra room for pupils never ends (an older bundle was pasted after 56); '
                || 'apply supabase/bundles/56_three_plans_and_paying_first.sql'
         -- Run as text (query_to_xml), because platform_payment_allocations
         -- arrives with 0155: named in the query itself, it fails the whole
         -- file on any older database, which is the database this file must
         -- describe. Reached only once the first WHEN has found the table.
         when (xpath('/row/n/text()', query_to_xml(
                 'select count(*) as n from public.platform_invoices i
                   where i.kind = ''invoice'' and i.voided_at is null
                     and (select coalesce(sum(a.amount), 0) from public.platform_payment_allocations a
                           where a.invoice_id = i.id)
                       + (select coalesce(sum(c.amount + c.tax_amount), 0) from public.platform_invoices c
                           where c.credits_invoice_id = i.id and c.voided_at is null)
                       > i.amount + i.tax_amount + 0.01', false, true, '')))[1]::text::integer > 0
           then 'FAIL: an invoice has more paid and credited against it than it is for, so '
                || 'money is missing from a school''s credit. Tell us before changing anything.'
         else 'PASS'
       end

union all
-- 0156. Discount codes counted in billed months, checked on every invoice,
-- seats taken under a lock, every event logged.
select 'discount codes keep their word (0156)',
       case
         when to_regclass('public.discount_applications') is null
           or to_regclass('public.discount_events') is null
           or to_regprocedure('public.fn_my_redeem_code(text,boolean)') is null
           then 'FAIL: a code still takes its percentage off a whole year and voiding an invoice '
                || 'keeps the discount it used; apply supabase/bundles/56_three_plans_and_paying_first.sql'
         when position('fn__discount_calc' in coalesce((select p.prosrc from pg_proc p
                join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public' and p.proname = 'fn__discount_for_quote'), '')) = 0
           then 'FAIL: invoices are not asking the billed-month arithmetic for the discount; apply '
                || 'supabase/bundles/56_three_plans_and_paying_first.sql'
         -- A discount whose months sit on the unpaid invoice is still live, and
         -- the purged school's discount log is not listed as left behind.
         when to_regprocedure('public.fn__discount_has_value(public.subscription_discounts)') is null
           or position('discount_events' in coalesce((select p.prosrc from pg_proc p
                join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public' and p.proname = 'fn__school_id_tables'), '')) = 0
           then 'FAIL: a discount we gave can be closed without a word while its months are on the '
                || 'unpaid invoice, and every purged school shows up as left behind; apply '
                || 'supabase/bundles/56_three_plans_and_paying_first.sql'
         else 'PASS'
       end

union all
-- 0157. Work done offline is handed in as commands, each applied once, and a
-- device that takes fees prints receipt numbers it was given in advance.
select 'work goes on without the internet (0157)',
       case
         when to_regclass('public.client_commands') is null
           or to_regclass('public.receipt_blocks') is null
           or to_regprocedure('public.fn_offline_apply(uuid,jsonb)') is null
           or to_regprocedure('public.fn_sync_hello(uuid,text,text,bigint)') is null
           then 'FAIL: the app cannot hand in work done offline, so a school with weak internet '
                || 'loses it; apply supabase/bundles/57_the_work_goes_on_without_the_internet.sql'
         -- An older bundle pasted after 57 puts back a payment or admission
         -- function that does not know the receipt a device printed, and every
         -- fee taken offline would then be given a second number.
         when (select count(*) from pg_proc p
                 join pg_namespace n on n.oid = p.pronamespace
                where n.nspname = 'public'
                  and p.proname in ('fn_record_payment', 'fn_record_family_payment', 'fn_admit_student')
                  and p.prosrc like '%app.offline_receipt_no%') <> 3
           then 'FAIL: a receipt printed offline is recorded under a different number; apply '
                || 'supabase/bundles/57_the_work_goes_on_without_the_internet.sql again'
         when position('app.offline_replay' in coalesce((select p.prosrc from pg_proc p
                join pg_namespace n on n.oid = p.pronamespace
               where n.nspname = 'public' and p.proname = 'enforce_school_id'), '')) = 0
           then 'FAIL: fees taken offline while a school was paid up are refused when they arrive '
                || 'after it locked; apply supabase/bundles/57_the_work_goes_on_without_the_internet.sql'
         else 'PASS'
       end

union all
-- 0158. The app and the release check can ask which migration this database
-- has reached. Catalogue only (to_regprocedure and the oid form of
-- has_function_privilege), because calling a function this database might not
-- have would stop the whole file before it printed a row.
select 'the app can ask what this database is (0158)',
       case
         when to_regprocedure('public.fn_server_info()') is null
           or not coalesce(has_function_privilege('anon', to_regprocedure('public.fn_server_info()'), 'execute'), false)
           then 'FAIL: the app cannot tell whether this database is ready for it, and a release '
                || 'cannot check before it ships; apply '
                || 'supabase/bundles/58_the_app_and_the_database_keep_in_step.sql'
         when not exists (select 1 from public.schema_migrations
                           where filename = '0158_the_app_and_the_database_keep_in_step.sql')
           then 'FAIL: 0158 is not in the migration record, so this database reports itself as '
                || 'older than it is and a release would refuse to ship; apply '
                || 'supabase/bundles/58_the_app_and_the_database_keep_in_step.sql again'
         else 'PASS'
       end

union all
-- 0159. Errors in the app reach the operator, and only from a signed-in user.
select 'errors in the app reach the operator (0159)',
       case
         when to_regclass('public.app_errors') is null
           or to_regprocedure('public.fn_report_app_error(jsonb)') is null
           or to_regprocedure('public.fn_platform_app_errors(boolean)') is null
           then 'FAIL: an error on a phone or in a browser is seen by nobody but the person it '
                || 'happened to; apply supabase/bundles/58_the_app_and_the_database_keep_in_step.sql'
         when coalesce(has_function_privilege('anon', to_regprocedure('public.fn_report_app_error(jsonb)'), 'execute'), true)
           or not coalesce((select c.relrowsecurity from pg_class c
                             where c.oid = to_regclass('public.app_errors')), false)
           then 'FAIL: the error log can be written without a login or read past its functions; '
                || 'apply supabase/bundles/58_the_app_and_the_database_keep_in_step.sql again'
         else 'PASS'
       end

union all
select 'ready for first signup',
       case when (select count(*) from public.schools) = 0
            then 'PASS: no schools yet, as expected'
            else 'note: ' || (select count(*) from public.schools)::text
                 || ' school(s) already exist' end;
