-- =============================================================================
-- The app and the database keep in step (0158), and when the app breaks we
-- hear of it (0159).
--
--   * fn_server_info says which migration the database has reached and which
--     app it still accepts, to anyone, and reads nothing else
--   * the migrations record themselves, so that number is right however they
--     arrived
--   * an error report is accepted only from a signed-in user, is scrubbed of
--     anything personal on arrival, is counted rather than copied when it
--     repeats, and cannot flood the table
--   * only the operator can read the reports or mark one fixed, and a fixed
--     error that keeps arriving from the same build stays fixed
--
-- Run: psql -v ON_ERROR_STOP=1 -f supabase/tests/the_app_and_the_database_keep_in_step.sql
-- =============================================================================
\set ON_ERROR_STOP on
begin;

create or replace function auth.uid() returns uuid language sql stable as
  $$ select nullif(current_setting('test.uid', true), '')::uuid $$;

create or replace function pg_temp.ok(p_cond boolean, p_label text)
returns void language plpgsql as $$
begin
  if coalesce(p_cond, false) then raise notice 'PASS  %', p_label;
  else raise exception 'FAIL  %', p_label; end if;
end;
$$;

create or replace function pg_temp.raises(p_sql text, p_label text, p_like text default null)
returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if p_like is not null and sqlerrm not like p_like then
      raise exception 'FAIL  % (refused, but with: %)', p_label, sqlerrm;
    end if;
    raise notice 'PASS  % (refused: %)', p_label, left(sqlerrm, 90);
    return;
  end;
  raise exception 'FAIL  % (it was ALLOWED)', p_label;
end;
$$;

-- --- Fixture -----------------------------------------------------------------
-- Two schools, a principal at each, and the operator.
do $seed$
declare
  v_a uuid; v_b uuid;
  v_pa  uuid := '00000000-0000-0000-0000-0000000f0001';
  v_pb  uuid := '00000000-0000-0000-0000-0000000f0002';
  v_ops uuid := '00000000-0000-0000-0000-0000000f0003';
  v_today date := (now() at time zone 'Asia/Karachi')::date;
begin
  insert into public.schools (name) values ('Step School') returning id into v_a;
  insert into public.subscriptions (school_id, plan_code, status, trial_ends_on)
    values (v_a, 'growth', 'active', v_today + 30);
  insert into public.schools (name) values ('Other Step School') returning id into v_b;
  insert into public.subscriptions (school_id, plan_code, status, trial_ends_on)
    values (v_b, 'growth', 'active', v_today + 30);

  alter table public.profiles disable trigger user;
  insert into auth.users (id, email) values
    (v_pa, 'pa@step.test'), (v_pb, 'pb@step.test'), (v_ops, 'ops@step.test')
    on conflict (id) do nothing;
  insert into public.profiles (id, full_name, role, school_id) values
    (v_pa, 'Step Principal', 'principal', v_a),
    (v_pb, 'Other Principal', 'principal', v_b)
    on conflict (id) do update set school_id = excluded.school_id, role = excluded.role,
                                   full_name = excluded.full_name, active = true;
  alter table public.profiles enable trigger user;
  insert into public.platform_admins (user_id, email) values (v_ops, 'ops@step.test')
    on conflict do nothing;
  raise notice 'fixture ok';
end $seed$;

create or replace function pg_temp.be(p uuid) returns void language sql as
  $$ select set_config('test.uid', coalesce(p::text, ''), false) $$;
create or replace function pg_temp.report(p_message text, p_extra jsonb default '{}')
returns void language sql as $$
  select public.fn_report_app_error(jsonb_build_object(
    'kind', 'error', 'platform', 'android', 'app_version', '1.0.0', 'build', 'abc1234',
    'message', p_message, 'stack', 'at render (index.js:1:2)', 'route', '/students',
    'user_agent', 'Mozilla/5.0 (Linux; Android 14)') || p_extra)
$$;

-- =============================================================================
-- 0158. What the database is
-- =============================================================================
select pg_temp.ok(
  (public.fn_server_info() ->> 'schema')::int
    = (select max(left(filename, 4)::int) from public.schema_migrations where filename ~ '^[0-9]{4}_')
  and (public.fn_server_info() ->> 'schema')::int >= 159,
  '1. fn_server_info reports the newest migration in the ledger');

select pg_temp.ok(
  public.fn_server_info() ->> 'min_app_version' = public.fn__min_app_version(),
  '2. ... and the oldest app version the server accepts');

select pg_temp.ok(
  exists (select 1 from public.schema_migrations where filename = '0158_the_app_and_the_database_keep_in_step.sql')
  and exists (select 1 from public.schema_migrations where filename = '0159_when_the_app_breaks_we_hear_of_it.sql'),
  '3. 0158 and 0159 recorded themselves, so a file pasted on its own still counts');

insert into public.schema_migrations (filename, note) values ('9999-not-a-migration.sql', 'fixture');
select pg_temp.ok(
  (public.fn_server_info() ->> 'schema')::int < 9999,
  '4. a stray row that is not shaped like a migration does not move the number');
delete from public.schema_migrations where filename = '9999-not-a-migration.sql';

set local role anon;
select pg_temp.ok((public.fn_server_info() ->> 'schema')::int >= 159,
  '5. a request with no login can ask (the build that checks has none)');
reset role;

select pg_temp.ok(
  (select p.provolatile = 's'
          and not exists (select 1 from regexp_matches(p.prosrc, 'public\.(\w+)', 'g') m
                           where m[1] not in ('schema_migrations', 'fn__min_app_version'))
     from pg_proc p where p.oid = 'public.fn_server_info()'::regprocedure),
  '6. ... and it cannot write, and reads nothing but the ledger and the version');

-- =============================================================================
-- 0159. A report arrives
-- =============================================================================
set local role anon;
select pg_temp.raises($q$select public.fn_report_app_error('{"message":"x","platform":"web"}')$q$,
  '7. a report with no login is refused');
reset role;

select pg_temp.be('00000000-0000-0000-0000-0000000f0001');
set local role authenticated;
select pg_temp.raises($q$select count(*) from public.app_errors$q$,
  '8. a signed-in user cannot read the table directly', '%permission denied%');
select pg_temp.raises($q$insert into public.app_errors (dedupe_key, fingerprint, kind, platform,
  app_version, build, message) values ('k','f','error','web','1','b','m')$q$,
  '9. ... or write it directly', '%permission denied%');

select pg_temp.report('Could not save Ali (ali.raza@example.com, 0300-1234567, CNIC 35202-1234567-1) token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.c2lnbmF0dXJl');
reset role;

select pg_temp.ok(
  (select count(*) = 1 from public.app_errors where school_id = (select id from public.schools where name = 'Step School')),
  '10. a signed-in principal''s report is kept, against their school');
select pg_temp.ok(
  (select message not like '%example.com%' and message not like '%1234567%'
          and message not like '%eyJ%' and message like '%[email]%'
          and message like '%[number]%' and message like '%[token]%'
     from public.app_errors where school_id = (select id from public.schools where name = 'Step School')),
  '11. an email address, a phone and CNIC number and a login token are scrubbed on arrival');
select pg_temp.ok(
  (select role = 'principal' and platform = 'android' and route = '/students'
     from public.app_errors where school_id = (select id from public.schools where name = 'Step School'))
  and not exists (select 1 from information_schema.columns
                   where table_schema = 'public' and table_name = 'app_errors'
                     and column_name in ('user_id', 'profile_id', 'device_id', 'email')),
  '12. the role is kept, and nothing that names the person exists to be filled in');

set local role authenticated;
select pg_temp.report('Could not save Ali (ali.raza@example.com, 0300-1234567, CNIC 35202-1234567-1) token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.c2lnbmF0dXJl');
reset role;
select pg_temp.ok(
  (select count(*) = 1 and sum(occurrences) = 2 from public.app_errors
    where school_id = (select id from public.schools where name = 'Step School')),
  '13. the same error again is counted, not copied');

select pg_temp.be('00000000-0000-0000-0000-0000000f0002');
set local role authenticated;
select pg_temp.report('Could not save Ali (ali.raza@example.com, 0300-1234567, CNIC 35202-1234567-1) token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.c2lnbmF0dXJl');
select pg_temp.report('', '{}');
select pg_temp.report('From a fridge', '{"platform":"fridge"}');
select pg_temp.report('Odd version', '{"app_version":"one point oh","build":"not a build!"}');
reset role;
select pg_temp.ok(
  (select count(*) = 2 from public.app_errors
    where school_id = (select id from public.schools where name = 'Other Step School')),
  '14. another school''s copy of the same error is its own row, and an empty message or an unknown platform is dropped');
select pg_temp.ok(
  (select app_version = '0' and build = 'unknown' from public.app_errors where message = 'Odd version'),
  '15. a version or build that is not one is recorded as unknown, not refused');

select pg_temp.ok(
  (select count(distinct fingerprint) = 1 from public.app_errors where message like 'Could not save%'),
  '16. the copies at both schools share one fingerprint, so they read as one bug');

-- The daily allowance: 50 new kinds of error per school.
select pg_temp.be('00000000-0000-0000-0000-0000000f0001');
set local role authenticated;
select pg_temp.report('Flood ' || g) from generate_series(1, 60) g;
reset role;
select pg_temp.ok(
  (select count(*) = 50 from public.app_errors
    where school_id = (select id from public.schools where name = 'Step School')),
  '17. a school can add only 50 new kinds of error in a day, whatever is sent');
set local role authenticated;
select pg_temp.report('Flood 1');
reset role;
select pg_temp.ok(
  (select occurrences = 2 from public.app_errors where message = 'Flood 1'),
  '18. ... and an error already known is still counted after that');

-- No login: nothing is stored.
select pg_temp.be(null);
select public.fn_report_app_error('{"kind":"crash","platform":"web","message":"nobody"}');
select pg_temp.ok(not exists (select 1 from public.app_errors where message = 'nobody'),
  '19. a report that arrives with no user is not stored');

-- =============================================================================
-- 0159. The operator's view
-- =============================================================================
select pg_temp.be('00000000-0000-0000-0000-0000000f0001');
set local role authenticated;
select pg_temp.raises($q$select public.fn_platform_app_errors()$q$,
  '20. a school cannot read the reports', '%Not permitted%');
select pg_temp.raises($q$select public.fn_platform_resolve_app_error(1)$q$,
  '21. ... or mark one fixed', '%Not permitted%');
reset role;

select pg_temp.be('00000000-0000-0000-0000-0000000f0003');
set local role authenticated;
select pg_temp.ok(
  (select jsonb_array_length(public.fn_platform_app_errors()) between 50 and 300)
  and (select bool_or(e ->> 'school_name' = 'Other Step School')
         from jsonb_array_elements(public.fn_platform_app_errors()) e),
  '22. the operator reads every school''s reports, with the school''s name');

select pg_temp.ok(
  public.fn_platform_resolve_app_error(
    (select (e ->> 'id')::bigint from jsonb_array_elements(public.fn_platform_app_errors()) e
      where e ->> 'message' like 'Could not save%' limit 1)) = 2,
  '23. marking an error fixed marks every school''s copy of it from that build');
select pg_temp.ok(
  not exists (select 1 from jsonb_array_elements(public.fn_platform_app_errors()) e
               where e ->> 'message' like 'Could not save%'),
  '24. ... and it leaves the open list');
reset role;

select pg_temp.be('00000000-0000-0000-0000-0000000f0002');
set local role authenticated;
select pg_temp.report('Could not save Ali (ali.raza@example.com, 0300-1234567, CNIC 35202-1234567-1) token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.c2lnbmF0dXJl');
select pg_temp.report('Could not save Ali (ali.raza@example.com, 0300-1234567, CNIC 35202-1234567-1) token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjMifQ.c2lnbmF0dXJl',
  '{"build":"def5678"}');
reset role;
select pg_temp.ok(
  (select resolved_at is not null and occurrences = 2 from public.app_errors
    where message like 'Could not save%' and build = 'abc1234'
      and school_id = (select id from public.schools where name = 'Other Step School')),
  '25. the fixed error arriving again from the same build stays fixed and is counted');
select pg_temp.ok(
  (select resolved_at is null from public.app_errors
    where message like 'Could not save%' and build = 'def5678'),
  '26. the same error from a new build is a new, open row: that is a regression');

-- Old rows go when a new one arrives.
update public.app_errors set last_seen = now() - interval '91 days', first_seen = now() - interval '91 days'
 where message = 'Odd version';
select pg_temp.be('00000000-0000-0000-0000-0000000f0002');
set local role authenticated;
select pg_temp.report('Something new');
reset role;
select pg_temp.ok(not exists (select 1 from public.app_errors where message = 'Odd version'),
  '27. an error not seen for 90 days is deleted');

-- ... when a known one comes again, which adds no row ...
update public.app_errors set last_seen = now() - interval '91 days'
 where message = 'Flood 2';
select pg_temp.be('00000000-0000-0000-0000-0000000f0002');
set local role authenticated;
select pg_temp.report('Something new');
reset role;
select pg_temp.ok(not exists (select 1 from public.app_errors where message = 'Flood 2'),
  '28. ... when a known error comes again');

-- ... and when the operator opens the list, so a quiet season keeps the promise too.
update public.app_errors set last_seen = now() - interval '91 days'
 where message = 'Flood 3';
select pg_temp.be('00000000-0000-0000-0000-0000000f0003');
set local role authenticated;
select pg_temp.ok(
  not exists (select 1 from jsonb_array_elements(public.fn_platform_app_errors(true)) e
               where e ->> 'message' = 'Flood 3'),
  '29. ... and when the operator opens the list');
reset role;
select pg_temp.ok(not exists (select 1 from public.app_errors where message = 'Flood 3'),
  '30. ... which deletes it, not only leaves it out');

-- A school's reports go with the school. app_errors carries school_id, so the
-- purge, Start again and the clean-up of a failed signup all find it through
-- fn__school_data_tables(), and deleting the school row itself cascades.
select pg_temp.ok(
  exists (select 1 from public.fn__school_data_tables() d where d.table_name = 'app_errors')
  and exists (select 1 from pg_constraint
               where conrelid = 'public.app_errors'::regclass and contype = 'f'
                 and confrelid = 'public.schools'::regclass and confdeltype = 'c'),
  '31. a school that leaves takes its reports with it');

do $$ begin raise notice '--- the_app_and_the_database_keep_in_step.sql: all assertions passed'; end $$;

rollback;
