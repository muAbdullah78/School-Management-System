-- =============================================================================
-- GENERATED FILE — DO NOT EDIT.
-- Built from supabase/migrations/ by supabase/build-bundles.sh
--
-- Paste this whole file into the Supabase SQL Editor and press Run.
-- Run the bundles in order, one at a time, waiting for each to finish.
-- =============================================================================


-- ─────────────────────────────────────────────────────────────────────────
-- 0158_the_app_and_the_database_keep_in_step.sql
-- ─────────────────────────────────────────────────────────────────────────
-- =============================================================================
-- 0158. The app and the database keep in step.
--
-- THREE THINGS SHIP SEPARATELY, AND NOTHING TOLD ANY OF THEM ABOUT THE OTHERS.
--
--   * The website (and the Windows program, which opens it) deploys itself the
--     moment a change reaches the main branch.
--   * The database changes only when the vendor pastes a bundle into the
--     Supabase SQL editor.
--   * The Android app changes only when a phone takes the update from Google
--     Play, days or weeks later, and an app already on a phone cannot be
--     called back.
--
-- So the website could go live calling functions its database did not have
-- yet, and every school saw errors at once. An Android release could do the
-- same and stay broken on phones until the next release. And the one place that
-- noticed (the offline engine, when fn_sync_hello was missing) told the person
-- "This device has not connected to the school yet", which sent them looking
-- at their phone's internet instead of at the database.
--
-- WHAT THIS ADDS
--
-- fn_server_info(): the newest migration this database has recorded, and the
-- oldest app version it still accepts. Every build of the app carries the
-- migration number it was written against, so:
--
--   * the website's production build and the Android release workflow ask the
--     live database first, and refuse to ship code the database is not ready
--     for (scripts/check-live-schema.mjs);
--   * the app asks when it opens, and says plainly when the database is behind
--     it, or when the app itself is too old for the database;
--   * the operator console compares the two and names what to paste.
--
-- It can be called WITHOUT A LOGIN, because the build that asks has none and
-- must not be given one. It is the third function in this schema with that
-- exemption and it earns it the same way as the other two: it is STABLE (it
-- cannot write) and it reads nothing in public except the migration ledger and
-- fn__min_app_version. verify.sql, detect.sql, check-definer-idor.py and
-- preflight.sh all assert exactly that, so widening it fails every one of them.
-- What it tells a stranger (a migration number and a version string) says
-- nothing about any school.
--
-- MIGRATIONS RECORD THEMSELVES FROM HERE ON. Until now only a bundle wrote to
-- the ledger, so a migration file pasted on its own (which detect.sql tells a
-- school to do for anything from 0050 up) left no record, and the number above
-- would read low on a database that was in fact up to date. This one records
-- itself at the end, and CI requires every later migration to do the same.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- 1. 0157 FIRST
--
-- 0158 is the first migration whose number the app checks, and a database
-- without 0157 cannot sync a phone at all. Saying so here, in a sentence, is
-- better than letting the app discover it one refused request at a time.
-- -----------------------------------------------------------------------------
do $need$
begin
  if to_regclass('public.schema_migrations') is null
     or to_regprocedure('public.fn_record_migration(text,text,text)') is null
     or to_regprocedure('public.fn_offline_apply(uuid,jsonb)') is null
     or to_regprocedure('public.fn__min_app_version()') is null then
    raise exception 'This database does not have bundle 57 yet (work that carries on without the internet). Paste supabase/bundles/57_the_work_goes_on_without_the_internet.sql first, then paste this one again.'
      using errcode = 'P0001';
  end if;
end $need$;

-- -----------------------------------------------------------------------------
-- 2. WHAT THIS DATABASE IS
--
-- schema: the highest migration number in the ledger. A ledger with a gap
-- (a file before it that never arrived) still reports its highest number here;
-- the gap is fn_platform_schema_state's to report, and the operator console
-- shows both. Only filenames shaped like a migration count, for the reason
-- fn_platform_schema_state gives: one stray row once made it report 9,999.
--
-- SECURITY DEFINER because schema_migrations is readable only by the operator
-- through RLS. The function reads one integer out of it and nothing else.
-- -----------------------------------------------------------------------------
create or replace function public.fn_server_info()
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object(
    'schema', coalesce((select max(left(m.filename, 4)::int)
                          from public.schema_migrations m
                         where m.filename ~ '^[0-9]{4}_'), 0),
    'min_app_version', public.fn__min_app_version()
  );
$$;
revoke all on function public.fn_server_info() from public;
grant execute on function public.fn_server_info() to anon, authenticated;

-- -----------------------------------------------------------------------------
-- 3. THIS MIGRATION RECORDS ITSELF
--
-- A bundle's own closing block records it too and does nothing on conflict, so
-- pasting the bundle after the file (or the file after the bundle) is harmless.
-- -----------------------------------------------------------------------------
do $ledger_self$
begin
  perform public.fn_record_migration(
    '0158_the_app_and_the_database_keep_in_step.sql', null,
    'recorded by the migration itself');
end $ledger_self$;

do $assert$
begin
  if to_regprocedure('public.fn_server_info()') is null
     or not has_function_privilege('anon', 'public.fn_server_info()', 'execute')
     or (public.fn_server_info() ->> 'schema')::int < 158 then
    raise warning '0158 did not fully apply: the app cannot tell whether this database is ready for it';
  end if;
end $assert$;

-- ─────────────────────────────────────────────────────────────────────────
-- 0159_when_the_app_breaks_we_hear_of_it.sql
-- ─────────────────────────────────────────────────────────────────────────
-- =============================================================================
-- 0159. When the app breaks, we hear of it.
--
-- Until now an error on a phone or in a browser was seen by one person, who
-- usually closed the message and carried on. The vendor heard of it only if
-- somebody rang, and then without the one line that says what went wrong.
-- Google Play reports a native crash of the Android app, but this app is a web
-- page inside that app, so its errors never reach Play at all.
--
-- WHAT THIS ADDS
--
-- app_errors: one row per distinct error per school per build, with a count.
-- The app sends what broke (the message, where in the code, the screen it was
-- on, the app's version and build, the browser or phone it ran in) and NOTHING
-- the person typed: no names, no amounts, no form contents, and no user id. The
-- school and the role are recorded, because "only the accountant at one school"
-- and "everybody on Android 1.0.2" are different bugs.
--
-- fn_report_app_error(): the only way in. Signed-in users only. A report sent
-- with no login is not accepted, which keeps an internet-facing write out of
-- this schema; the app keeps such reports on the device and sends them after
-- the next sign-in. The function scrubs the text again on arrival (anything
-- shaped like an email address, a phone or CNIC number or a login token is
-- replaced), whatever the app already did, because the server is the only
-- place that can promise it.
--
-- LIMITS. 50 NEW kinds of error per school per day, 50,000 rows in all, and
-- anything not seen for 90 days is deleted. A repeat of a known error only
-- adds one to its count. So a broken screen reported ten thousand times is one
-- row, and a person who sends nonsense on purpose fills their own school's
-- daily allowance and nothing else.
--
-- The 90 days are kept without a scheduler (this project has none): every
-- report that arrives, and every time the operator opens the list, first
-- deletes what has not been seen for 90 days. The list is opened each time
-- the console loads, so an old row cannot outlive the vendor's next visit.
--
-- fn_platform_app_errors() and fn_platform_resolve_app_error(): the operator's
-- view in the console, and "Mark fixed". A fixed error that still arrives from
-- the same build stays fixed and keeps counting, because that build is still on
-- somebody's phone. The fix ships in a new build, and the same error from the
-- new build is a new row: that is the regression worth seeing.
--
-- Deleting a school deletes its rows (the foreign key cascades), and Start
-- again clears them with the rest of the school's data.
-- =============================================================================

create table if not exists public.app_errors (
  id           bigint generated always as identity primary key,
  dedupe_key   text not null unique,
  fingerprint  text not null,
  kind         text not null check (kind in ('crash', 'error', 'rejection', 'sync')),
  platform     text not null check (platform in ('web', 'android', 'windows')),
  app_version  text not null check (app_version ~ '^[0-9]{1,4}(\.[0-9]{1,4}){0,3}$'),
  build        text not null check (build ~ '^[0-9A-Za-z._-]{1,40}$'),
  message      text not null check (length(message) between 1 and 300),
  stack        text check (length(stack) <= 2000),
  route        text check (length(route) <= 120),
  school_id    uuid references public.schools (id) on delete cascade,
  role         text check (length(role) <= 30),
  user_agent   text check (length(user_agent) <= 200),
  occurrences  integer not null default 1 check (occurrences > 0),
  first_seen   timestamptz not null default now(),
  last_seen    timestamptz not null default now(),
  resolved_at  timestamptz,
  resolved_by  uuid
);

create index if not exists app_errors_school_first_seen on public.app_errors (school_id, first_seen);
create index if not exists app_errors_last_seen on public.app_errors (last_seen);
create index if not exists app_errors_fingerprint on public.app_errors (fingerprint);

-- Nobody reads or writes this table directly: not a school, not the operator.
-- Everything goes through the functions below.
alter table public.app_errors enable row level security;
revoke all on table public.app_errors from public, anon, authenticated;
revoke all on sequence public.app_errors_id_seq from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 1. WHAT IS KEPT OF A LINE OF TEXT
-- -----------------------------------------------------------------------------
create or replace function public.fn__scrub_report_text(p_text text, p_max integer)
returns text
language sql
immutable
set search_path = public
as $$
  select nullif(left(btrim(regexp_replace(
           regexp_replace(
             regexp_replace(
               regexp_replace(
                 regexp_replace(coalesce(p_text, ''), '[[:cntrl:]]+', ' ', 'g'),
                 '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '[email]', 'g'),
               'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+', '[token]', 'g'),
             '[A-Za-z0-9_-]{40,}', '[token]', 'g'),
           '[0-9]{7,}', '[number]', 'g')), p_max), '');
$$;
revoke all on function public.fn__scrub_report_text(text, integer) from public, anon, authenticated;

-- -----------------------------------------------------------------------------
-- 2. A REPORT ARRIVES
-- -----------------------------------------------------------------------------
create or replace function public.fn_report_app_error(p_report jsonb)
returns void
language plpgsql
volatile
security definer
set search_path = public
as $$
declare
  v_uid      uuid := auth.uid();
  v_school   uuid;
  v_role     text;
  v_kind     text;
  v_platform text;
  v_version  text;
  v_build    text;
  v_message  text;
  v_stack    text;
  v_route    text;
  v_agent    text;
  v_fp       text;
  v_key      text;
begin
  -- No login, nothing to attribute it to. The app keeps it and sends it later.
  if v_uid is null or p_report is null or jsonb_typeof(p_report) <> 'object' then
    return;
  end if;

  v_kind := lower(btrim(coalesce(p_report ->> 'kind', '')));
  if v_kind not in ('crash', 'error', 'rejection', 'sync') then
    v_kind := 'error';
  end if;
  v_platform := lower(btrim(coalesce(p_report ->> 'platform', '')));
  if v_platform not in ('web', 'android', 'windows') then
    return;
  end if;
  v_version := btrim(coalesce(p_report ->> 'app_version', ''));
  if v_version !~ '^[0-9]{1,4}(\.[0-9]{1,4}){0,3}$' then
    v_version := '0';
  end if;
  v_build := btrim(coalesce(p_report ->> 'build', ''));
  if v_build !~ '^[0-9A-Za-z._-]{1,40}$' then
    v_build := 'unknown';
  end if;

  v_message := public.fn__scrub_report_text(p_report ->> 'message', 300);
  if v_message is null then
    return;
  end if;
  v_stack := public.fn__scrub_report_text(p_report ->> 'stack', 2000);
  -- A route names a screen, so ids in it are replaced and every pupil's page
  -- groups as one place.
  v_route := nullif(left(regexp_replace(regexp_replace(
               coalesce(p_report ->> 'route', ''),
               '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}', ':id', 'g'),
               '[0-9]{3,}', ':n', 'g'), 120), '');
  v_agent := nullif(left(public.fn__scrub_report_text(p_report ->> 'user_agent', 400), 200), '');

  v_school := public.current_school_id();
  select p.role::text into v_role from public.profiles p where p.id = v_uid;
  if v_role is null and public.is_platform_admin() then
    v_role := 'operator';
  end if;

  v_fp := md5(v_kind || '|' || v_platform || '|' || v_message || '|' || coalesce(left(v_stack, 600), ''));
  v_key := md5(v_fp || '|' || v_version || '|' || v_build || '|' || coalesce(v_school::text, '-'));

  -- What has not been seen for 90 days goes first, on every report, new or
  -- repeated (see LIMITS). The index on last_seen makes this a short look
  -- when there is nothing to delete, which is nearly always.
  delete from public.app_errors e where e.last_seen < now() - interval '90 days';

  -- A known error: one more. A fixed one stays fixed (see the header).
  update public.app_errors e
     set occurrences = least(e.occurrences, 2147483646) + 1,
         last_seen = now()
   where e.dedupe_key = v_key;
  if found then
    return;
  end if;

  -- A new one, within the limits. Written as two branches so the school's
  -- count can use the index (IS NOT DISTINCT FROM cannot).
  if v_school is null then
    if (select count(*) from public.app_errors e
         where e.school_id is null and e.first_seen > now() - interval '1 day') >= 50 then
      return;
    end if;
  elsif (select count(*) from public.app_errors e
          where e.school_id = v_school and e.first_seen > now() - interval '1 day') >= 50 then
    return;
  end if;
  if (select count(*) from public.app_errors) >= 50000 then
    return;
  end if;

  insert into public.app_errors as e
    (dedupe_key, fingerprint, kind, platform, app_version, build, message, stack,
     route, school_id, role, user_agent)
  values
    (v_key, v_fp, v_kind, v_platform, v_version, v_build, v_message, v_stack,
     v_route, v_school, v_role, v_agent)
  on conflict (dedupe_key) do update
    set occurrences = least(e.occurrences, 2147483646) + 1,
        last_seen = now();
end;
$$;
revoke all on function public.fn_report_app_error(jsonb) from public, anon;
grant execute on function public.fn_report_app_error(jsonb) to authenticated;

-- -----------------------------------------------------------------------------
-- 3. THE OPERATOR'S VIEW
--
-- Open errors first, newest first, with the school's name. Capped, because a
-- console list of thousands is one nobody reads.
--
-- VOLATILE, not STABLE, although it is a read: it deletes what has not been
-- seen for 90 days before it reads (see LIMITS), so the promise holds even in
-- a quiet season with no new reports. The cost is that the console never
-- answers this list from an offline copy, which it has no need to.
-- -----------------------------------------------------------------------------
create or replace function public.fn_platform_app_errors(p_include_resolved boolean default false)
returns jsonb
language plpgsql
volatile
security definer
set search_path = public
as $$
declare v jsonb;
begin
  if not public.is_platform_admin() then raise exception 'Not permitted' using errcode = '42501';
  end if;

  delete from public.app_errors e where e.last_seen < now() - interval '90 days';

  select coalesce(jsonb_agg(to_jsonb(x) order by x.resolved_at is not null, x.last_seen desc), '[]'::jsonb)
    into v
    from (
      select e.id, e.fingerprint, e.kind, e.platform, e.app_version, e.build,
             e.message, e.stack, e.route, e.school_id, s.name as school_name,
             e.role, e.user_agent, e.occurrences, e.first_seen, e.last_seen,
             e.resolved_at
        from public.app_errors e
        left join public.schools s on s.id = e.school_id
       where p_include_resolved or e.resolved_at is null
       order by e.resolved_at is not null, e.last_seen desc
       limit 300
    ) x;
  return v;
end;
$$;
revoke all on function public.fn_platform_app_errors(boolean) from public, anon;
grant execute on function public.fn_platform_app_errors(boolean) to authenticated;

-- "Mark fixed": every school's copy of the same error from the same build. The
-- error is one bug wherever it happened.
create or replace function public.fn_platform_resolve_app_error(p_error_id bigint)
returns integer
language plpgsql
volatile
security definer
set search_path = public
as $$
declare v_n integer;
begin
  if not public.is_platform_admin() then raise exception 'Not permitted' using errcode = '42501';
  end if;

  update public.app_errors e
     set resolved_at = now(), resolved_by = auth.uid()
    from public.app_errors one
   where one.id = p_error_id
     and e.fingerprint = one.fingerprint
     and e.app_version = one.app_version
     and e.build = one.build
     and e.resolved_at is null;
  get diagnostics v_n = row_count;
  return v_n;
end;
$$;
revoke all on function public.fn_platform_resolve_app_error(bigint) from public, anon;
grant execute on function public.fn_platform_resolve_app_error(bigint) to authenticated;

do $ledger_self$
begin
  perform public.fn_record_migration(
    '0159_when_the_app_breaks_we_hear_of_it.sql', null,
    'recorded by the migration itself');
end $ledger_self$;

do $assert$
begin
  if to_regclass('public.app_errors') is null
     or to_regprocedure('public.fn_report_app_error(jsonb)') is null
     or has_function_privilege('anon', 'public.fn_report_app_error(jsonb)', 'execute')
     or not (select c.relrowsecurity from pg_class c where c.oid = 'public.app_errors'::regclass) then
    raise warning '0159 did not fully apply: errors in the app will not reach the operator';
  end if;
end $assert$;

-- ─────────────────────────────────────────────────────────────────────────
-- Record what this bundle applied (no-op before 0069 creates the ledger)
-- ─────────────────────────────────────────────────────────────────────────
do $ledger$
begin
  if to_regprocedure('public.fn_record_migration(text,text,text)') is null then
    raise notice 'migration ledger not present yet — nothing recorded';
    return;
  end if;
  perform public.fn_record_migration('0158_the_app_and_the_database_keep_in_step.sql', '58_the_app_and_the_database_keep_in_step.sql');
  perform public.fn_record_migration('0159_when_the_app_breaks_we_hear_of_it.sql', '58_the_app_and_the_database_keep_in_step.sql');
end $ledger$;
