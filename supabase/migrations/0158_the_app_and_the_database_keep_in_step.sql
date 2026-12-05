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
