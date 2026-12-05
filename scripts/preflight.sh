#!/usr/bin/env bash
# Everything CI runs, run here first.
#
# WHY THIS EXISTS
#
# I pushed four times in a row and CI found something every time: functions
# reachable by anon, a test that passed only because of a gitignored .env, an
# exemption list living in three files where the guard read two, three
# SECURITY DEFINER statements with no school filter, a function granted and
# called from nowhere, and finally a committed bundle that had gone stale.
#
# Every one of those was caught by a check this repository already had. The
# failure was not the code, it was running the checks one at a time and by
# memory, discovering the next one only after the last was fixed. Six round
# trips, each costing a CI run and the reviewer's patience.
#
# So: one command, everything, in the order that fails cheapest first.
#
#   scripts/preflight.sh              full run
#   scripts/preflight.sh --quick      the static checks and the app only
#
# --quick IS NOT A SHORTER FULL RUN. It skips everything that needs a database
# of its own, and that includes EVERY SQL SUITE. What is left is the static
# checkers, the web build and tests, and the checks against $PGDATABASE. It
# exists for a fast loop while editing, not for deciding whether to push.
# The closing message lists what it skipped, derived from this file rather than
# typed, because a hand-written list of that drifted within the hour.
#
# It needs a Postgres to talk to:
#   su pguser -c "/usr/lib/postgresql/16/bin/pg_ctl -D /tmp/pgd/data \
#     -o '-k /tmp/pgd -p 5455' -l /tmp/pgd/log start"
#   export PGHOST=/tmp/pgd PGPORT=5455 PGUSER=postgres
set -uo pipefail
cd "$(dirname "$0")/.."
# The same clock CI gives the suites: a school's day, not the server's. See the
# PGTZ note in .github/workflows/ci.yml.
export PGTZ=Asia/Karachi

QUICK=0
[ "${1:-}" = "--quick" ] && QUICK=1

fails=0

# ---------------------------------------------------------------------------
# verify.sql, checked properly.
#
# WHY THIS IS A FUNCTION AND NOT `grep -c FAIL`, WHICH IS WHAT IT WAS
#
# verify.sql is ONE `select ... union all` statement, so an exception anywhere
# in it prints an error and NO ROWS AT ALL. The old check was
#
#     v=$(psql -f supabase/verify.sql 2>&1 | grep -c 'FAIL')
#     [ "$v" = 0 ] && echo ok
#
# and an error message contains no "FAIL", so a report that rendered nothing
# counted as clean. Three checks were reporting ok on empty output.
#
# That was not hypothetical. Two rows in verify.sql called functions that refuse
# a connection with no staff profile -- which is every connection here, and
# every connection from the Supabase SQL editor. They were reached only once a
# bundle had been applied, so the checker went green on exactly the databases it
# was supposed to be watching.
#
# So all three questions are asked: did it error, did it produce the number of
# rows the file contains checks for, and does any row say FAIL.
verify_clean() {                       # verify_clean <db> <label>
  local db="$1" label="$2" out want got errs bad
  out=$(psql -q -d "$db" -f supabase/verify.sql 2>&1)
  want=$(( $(grep -c '^union all' supabase/verify.sql) + 1 ))
  got=$(printf '%s\n' "$out" | sed -n 's/^(\([0-9]\+\) rows\?)$/\1/p' | tail -1)
  errs=$(printf '%s\n' "$out" | grep -c 'ERROR')
  bad=$(printf '%s\n' "$out" | grep -c 'FAIL')
  if [ "$errs" != 0 ]; then
    printf '%-52s FAIL (verify.sql raised, so it printed nothing)\n' "$label"
    printf '%s\n' "$out" | grep -A2 'ERROR' | head -6 | sed 's/^/      /'
    fails=$((fails + 1)); return 1
  fi
  if [ "${got:-0}" != "$want" ]; then
    printf '%-52s FAIL (%s rows, expected %s)\n' "$label" "${got:-0}" "$want"
    fails=$((fails + 1)); return 1
  fi
  if [ "$bad" != 0 ]; then
    printf '%-52s FAIL (%s rows)\n' "$label" "$bad"
    printf '%s\n' "$out" | grep 'FAIL' | head -5 | sed 's/^/      /'
    fails=$((fails + 1)); return 1
  fi
  printf '%-52s ok (%s rows, none failing)\n' "$label" "$got"
}
step() {
  printf '%-52s ' "$1"; shift
  if out=$("$@" 2>&1); then
    echo "ok"
  else
    echo "FAIL"
    echo "$out" | tail -12 | sed 's/^/      /'
    fails=$((fails + 1))
  fi
}

echo "== the cheap ones =="
step "bundles are in sync with the migrations" bash -c \
  './supabase/build-bundles.sh >/dev/null && git diff --exit-code --stat supabase/bundles/ web/src/lib/schemaBundles.ts'
step "no em dashes" python3 scripts/check-no-emdash.py
step "the pasted files survive being pasted" python3 scripts/check-pasteable.py
step "RAISE takes a bare %" python3 scripts/check-raise-format.py
step "no browser dialogs (prompt/alert/confirm)" python3 scripts/check-no-browser-dialogs.py
step "a stale shell cannot go blank silently" python3 scripts/check-stale-shell.py
step "every CI step can find its own files" python3 scripts/check-ci-workdir.py
step "PARITY.md rows are evidenced" python3 scripts/check-parity.py
step "the built site would index correctly" python3 scripts/check-site-seo.py
step "0059 exemption list agrees across three files" python3 supabase/check-exemption-lists.py
step "site links and app entry points" bash supabase/check-site-links.sh

# The install checks must cover every migration on disk. This is a CI step I had
# NOT copied here, and it is what failed the first push this script called
# clean: detect.sql had no row for 0095 or 0096, so "is my database up to date?"
# had quietly stopped answering two migrations ago.
step "verify.sql and detect.sql cover every migration" bash -c '
  fail=0
  for n in 0035 0036 0037 0038 0039 0040 0041 0042 0043 0044 0045 0046 0047 0048 0049; do
    grep -q "'"'"'$n'"'"'" supabase/verify.sql || { echo "verify.sql does not check $n"; fail=1; }
    grep -q "'"'"'${n}_" supabase/repair/detect.sql || { echo "detect.sql does not check $n"; fail=1; }
    test -f "supabase/repair/${n}_"*.sql || { echo "no repair file for $n"; fail=1; }
  done
  for f in supabase/migrations/*.sql; do
    n=$(basename "$f" | cut -c1-4)
    [ "$n" \> "0049" ] || continue
    grep -q "$n" supabase/verify.sql || { echo "verify.sql never mentions $n"; fail=1; }
    grep -q "'"'"'${n}_" supabase/repair/detect.sql || { echo "detect.sql does not check $n"; fail=1; }
  done
  exit $fail'

# A suite nothing runs is a suite that rots. CI asserts every file in
# supabase/tests has a step; so does this, or a new suite can be written, pass
# here, and never run again.
# MATCHED ON THE INVOCATION, NOT THE NAME. This used to grep for the bare
# basename anywhere in ci.yml, so a suite merely MENTIONED in another step's
# comment counted as covered. That is the "the artefact exists, nothing runs it"
# failure the check was written to catch, reproduced inside the check itself.
step "every Edge Function is called, and deployable" python3 scripts/check-edge-functions.py
step "every SQL suite has a CI step that runs it" bash -c '
  fail=0
  for t in supabase/tests/*.sql; do
    b=$(basename "$t")
    grep -qE "^ *run:.*-f +supabase/tests/$b( |$)" .github/workflows/ci.yml || {
      echo "no CI step runs $b"; fail=1; }
  done
  exit $fail'

echo
echo "== the app =="
step "typecheck" bash -c 'cd web && npx tsc --noEmit'
step "unit and page tests" bash -c 'cd web && npm test --silent'
step "production build" bash -c 'cd web && npm run build'
step "the first load stays small, and the offline copy is the whole app" bash -c 'cd web && node scripts/check-first-load.mjs && node scripts/check-offline-files.mjs'
step "Android: Capacitor pins, package name and version agree" bash -c 'cd mobile && node check-versions.mjs'
# THE RENDERING HARNESSES. This step was missing, and it is the second time this
# script has printed PREFLIGHT CLEAN on a commit CI then failed.
#
# web/tools/ hands the real components fixture objects typed as the real
# interfaces, and `npm test` deliberately does not run them. Adding two required
# fields to PortalFees left four fixtures missing them; `tsc` said nothing
# because web/tsconfig.json included only src/, and CI failed inside the
# component with "Cannot read properties of undefined (reading 'length')".
# tools/ is typechecked now AND the harnesses run here.
step "rendering harnesses still render" bash -c 'cd web && npm run harness:node20'

echo
echo "== the database, against \$PGDATABASE =="

# A GUARD ON THE GUARDS, and it exists because four of them read clean on a real
# defect. Several checks below assert that no internal fn__ helper is executable
# by `authenticated`. Whether a function HAS such a grant depends entirely on the
# default privileges of the database it was created in: a real Supabase project
# grants functions to authenticated, so `revoke ... from public` leaves an
# explicit grant behind, while a database built with the TABLES line alone
# produces functions with no grant at all and nothing for those checks to find.
#
# 0123 shipped a helper that was reachable from a browser. verify.sql,
# detect.sql, check-definer-idor.py and check-reachable.sh ALL pass on it here,
# and a school found it by running verify.sql on its own project. So this asks
# whether the database being checked can express the defect, and refuses to
# report on it if it cannot.
step "\$PGDATABASE can express a function grant" bash -c '
  n=$(psql -tA -c "select count(*) from pg_default_acl d
                     join pg_namespace n on n.oid = d.defaclnamespace
                    where n.nspname = '"'"'public'"'"'
                      and d.defaclobjtype = '"'"'f'"'"'
                      and array_to_string(d.defaclacl, '"'"' '"'"') like '"'"'%authenticated=%'"'"'" 2>/dev/null)
  if [ "${n:-0}" -ge 1 ]; then exit 0; fi
  echo "      $PGDATABASE has no default privilege granting FUNCTIONS to"
  echo "      authenticated, so every function in it carries no such grant and"
  echo "      the fn__ reachability checks below cannot fail. Rebuild it with"
  echo "      the same three lines a real Supabase project has:"
  echo
  echo "        alter default privileges in schema public"
  echo "          grant all on tables, functions and sequences to postgres, anon,"
  echo "          authenticated, service_role;   (one line each)"
  echo
  echo "      supabase/reset.sql has them; a database built from an older copy"
  echo "      of this script does not."
  exit 1'

for g in check-columns-used.sh check-constraint-functions.sh check-reachable.sh check-rpc-contract.sh; do
  step "$g" bash -c "./supabase/$g"
done
step "check-ledger-baseline.sh" bash supabase/check-ledger-baseline.sh
step "check-site-prices.sh" bash supabase/check-site-prices.sh
for g in check-definer-queries.py check-import-keys.py check-readonly-writes.py \
         check-definer-idor.py check-metadata-trust.py check-orphan-queries.py \
         check-print-ids.py check-patch-anchors.py; do
  step "$g" python3 "./supabase/$g"
done

if [ "$QUICK" = 0 ]; then
  echo
  echo "== fresh databases, both install paths =="
  # A guard that runs against the database you have been editing all afternoon
  # proves less than one that runs against the database a school will have.
  for mode in migrations bundles; do
    db="preflight_$mode"
    dropdb --if-exists "$db" >/dev/null 2>&1
    createdb "$db" >/dev/null 2>&1
    psql -q -d "$db" -v ON_ERROR_STOP=1 >/dev/null 2>&1 <<'SQL'
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key, email text,
  raw_user_meta_data jsonb default '{}'::jsonb, raw_app_meta_data jsonb default '{}'::jsonb,
  last_sign_in_at timestamptz, encrypted_password text,
  created_at timestamptz default now());
create or replace function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end $$;
alter default privileges in schema public grant all on tables to postgres, anon, authenticated, service_role;
-- Functions and sequences as well, because a real Supabase project grants them
-- and that changes what a new function's ACL looks like. See 0125: with only
-- the TABLES line, a function created by a migration carries no grant to
-- `authenticated`, so every guard asserting "no fn__ helper is reachable from a
-- browser" passes on a database where it could not have failed.
alter default privileges in schema public grant all on functions to postgres, anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to postgres, anon, authenticated, service_role;
SQL
    if [ "$mode" = migrations ]; then
      files=$(ls supabase/migrations/*.sql)
    else
      files=$(ls supabase/bundles/*.sql | sort -V)
    fi
    ok=1
    for f in $files; do
      psql -q -d "$db" -v ON_ERROR_STOP=1 -f "$f" >/dev/null 2>/tmp/pf.err || {
        printf '%-52s FAIL\n' "$mode: applying ${f##*/}"; head -4 /tmp/pf.err | sed 's/^/      /'
        fails=$((fails + 1)); ok=0; break
      }
    done
    [ "$ok" = 1 ] && printf '%-52s ok\n' "$mode apply cleanly"

    # THREE NAMED EXEMPTIONS, and they are excluded here by name only. The SHAPE of
    # the exemption (fn_signup_plans must be stable and must touch nothing in
    # public but the published price list) is asserted by verify.sql's 0071 row
    # and by detect.sql's 0071 signature, both of which run below on this same
    # database. This step is the cheap count that still reports if verify.sql
    # itself is broken; it is deliberately weaker rather than a second opinion.
    #
    # The exemption exists because the signup form has no login and has to show
    # nine prices, and fn__plan_price is a rule rather than a lookup: a browser
    # copy of it quotes a figure the first invoice contradicts the moment any
    # rate moves. It exposes nothing new, because `plans` already carries a
    # SELECT policy for anon.
    #
    # fn_signup_regions (0132) is the second, and a smaller claim: an immutable
    # function whose entire body is an array literal of Pakistan's provinces and
    # territories. It exists so the form and the check constraint on
    # schools.region cannot disagree about a spelling and refuse a signup at the
    # last step of a six-field form.
    #
    # fn_server_info (0158) is the third: which migration the database has
    # reached and which app version it still accepts, for the release check,
    # which has no login. Its shape is asserted in the same three places.
    n=$(psql -tA -d "$db" -c "select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' and has_function_privilege('anon', p.oid,'execute') and p.proname not in ('fn_signup_plans','fn_signup_regions','fn_server_info')" 2>/dev/null)
    if [ "${n:-1}" = 0 ]; then printf '%-52s ok\n' "$mode: anon can execute nothing but the price list"
    else printf '%-52s FAIL (%s open)\n' "$mode: anon can execute nothing" "$n"; fails=$((fails + 1)); fi

    verify_clean "$db" "$mode: verify.sql renders and has no FAIL row"

    d=$(psql -q -d "$db" -f supabase/repair/detect.sql 2>&1 | grep -c 'MISSING')
    if [ "$d" = 0 ]; then printf '%-52s ok\n' "$mode: detect.sql has no MISSING row"
    else printf '%-52s FAIL (%s rows)\n' "$mode: detect.sql has no MISSING row" "$d"; fails=$((fails + 1)); fi
  done

  # THE LINE ENDINGS A SCHOOL ACTUALLY HAS.
  #
  # Both installs above feed LF files to the psql CLI. No school does that. A
  # school opens the Supabase SQL editor in a browser and pastes, and what ends
  # up in pg_proc.prosrc is whatever the paste contained -- CRLF, on Windows.
  #
  # A migration that edits a function it did not write has to find its place in
  # that stored text. 0101 found it with position(E'\n  end if;\n' in ...):
  # one line feed, two spaces, `end if;`, one line feed. On an LF database that
  # matches. On a CRLF database it is not there at all, and because the SQL
  # editor runs a pasted file as ONE transaction, the raise took all seven
  # migrations of bundle 12 with it. Twelve bundles, ten CI jobs and this script
  # all said clean, because every one of them was LF end to end.
  echo
  echo "== the same bundles, on a database whose bodies are CRLF =="
  dropdb --if-exists preflight_crlf >/dev/null 2>&1
  createdb preflight_crlf >/dev/null 2>&1
  psql -q -d preflight_crlf -v ON_ERROR_STOP=1 >/dev/null 2>&1 <<'SQL'
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key, email text,
  raw_user_meta_data jsonb default '{}'::jsonb, raw_app_meta_data jsonb default '{}'::jsonb,
  last_sign_in_at timestamptz, encrypted_password text,
  created_at timestamptz default now());
create or replace function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end $$;
alter default privileges in schema public grant all on tables to postgres, anon, authenticated, service_role;
-- Functions and sequences as well, because a real Supabase project grants them
-- and that changes what a new function's ACL looks like. See 0125: with only
-- the TABLES line, a function created by a migration carries no grant to
-- `authenticated`, so every guard asserting "no fn__ helper is reachable from a
-- browser" passes on a database where it could not have failed.
alter default privileges in schema public grant all on functions to postgres, anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to postgres, anon, authenticated, service_role;
SQL
  rm -rf /tmp/pf-crlf && mkdir -p /tmp/pf-crlf
  for b in supabase/bundles/*.sql; do sed 's/$/\r/' "$b" > "/tmp/pf-crlf/$(basename "$b")"; done
  ok=1
  for b in $(ls /tmp/pf-crlf/*.sql | sort -V); do
    psql -q -d preflight_crlf -v ON_ERROR_STOP=1 --single-transaction -f "$b" >/dev/null 2>/tmp/pf.err || {
      printf '%-52s FAIL\n' "crlf: applying ${b##*/}"; head -4 /tmp/pf.err | sed 's/^/      /'
      fails=$((fails + 1)); ok=0; break
    }
  done
  if [ "$ok" = 1 ]; then
    # The bodies really have to have landed CRLF, or this proves nothing and
    # goes green for the wrong reason.
    stored=$(psql -tA -d preflight_crlf -c "select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and position(chr(13) in p.prosrc) > 0" 2>/dev/null)
    if [ "${stored:-0}" -lt 100 ]; then
      printf '%-52s FAIL (%s bodies)\n' "crlf: the bodies are actually stored CRLF" "${stored:-0}"
      fails=$((fails + 1)); ok=0
    else
      printf '%-52s ok (%s bodies)\n' "crlf: bundles apply, bodies stored CRLF" "$stored"
    fi
  fi
  [ "$ok" = 1 ] && verify_clean preflight_crlf "crlf: verify.sql renders and has no FAIL row"

  # WHAT A SCHOOL DOES WHEN IT IS NOT SURE THE PASTE TOOK: paste it again.
  #
  # Bundles that create a type or a table refuse the second paste and roll back
  # whole, which is harmless. What is NOT harmless is a bundle that applies
  # again and leaves a DIFFERENT function behind, because a patch made from a
  # function's own text can append itself twice. That is not theoretical: this
  # check is what found 0042 appending
  # `and school_id = public.current_school_id()` to fn_import_staff's duplicate
  # lookups once per paste, forever.
  #
  # So every body is fingerprinted, every bundle is pasted again, and the
  # fingerprints have to match. A bundle that rolls back is fine; a bundle that
  # succeeds and changes a body is not.
  #
  # AND A ROLLBACK IS ONLY HARMLESS FOR ONE REASON. This loop used to end in
  # `|| true` with stderr discarded, on the reasoning above, and that reasoning
  # is half right: `type "user_role" already exists` is a bundle declining to
  # install itself twice and costs nothing. A MIGRATION'S OWN GUARD RAISING is
  # a different event wearing the same clothes, and swallowing it is how this
  # script reported PREFLIGHT CLEAN on a branch CI then failed.
  #
  # What it swallowed: 0135 replaced fn_enter_assessment_marks, and 0085 is a
  # TEXT PATCH on that function, frozen inside bundle 7, whose idempotency
  # guard reads `if v_old like '%fn_may_mark_subject%'`. A body without that
  # name is one 0085 does not recognise, so it tried its regexp, matched
  # nothing and raised. Bundle 7 rolled back whole.
  #
  # That is not a curiosity. verify.sql says "re-run bundle 7" in several of
  # its FAIL messages and repair/detect.sql sends schools to bundles by name,
  # so a bundle that cannot be re-pasted is a repair path that dead-ends on
  # exactly the database that needed it.
  #
  # So an error is now read. Anything matching "already exists" is the expected
  # decline; anything else is reported with the message, because the message is
  # the whole diagnosis.
  if [ "$ok" = 1 ]; then
    psql -tA -d preflight_bundles -c "select p.proname||'|'||md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' order by 1" > /tmp/pf-paste1.txt 2>/dev/null
    repaste_bad=""
    for b in $(ls supabase/bundles/*.sql | sort -V); do
      out=$(psql -q -d preflight_bundles -v ON_ERROR_STOP=1 --single-transaction -f "$b" 2>&1) || true
      err=$(printf '%s\n' "$out" | grep 'ERROR:' | head -1 | sed 's/.*ERROR:  //')
      case "$err" in
        '' | *'already exists'* ) ;;
        * ) repaste_bad="$repaste_bad
      ${b##*/}: $err" ;;
      esac
    done
    psql -tA -d preflight_bundles -c "select p.proname||'|'||md5(p.prosrc) from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' order by 1" > /tmp/pf-paste2.txt 2>/dev/null
    if [ -n "$repaste_bad" ]; then
      printf '%-52s FAIL\n' "a bundle a school is told to re-run cannot be re-run"
      printf '%s\n' "$repaste_bad"
      echo "      A bundle is ONE transaction, so this rolled the whole bundle back."
      echo "      verify.sql tells schools to re-run bundles by name, so this is a"
      echo "      repair path that dead-ends. Usually a frozen TEXT PATCH whose"
      echo "      anchor a later migration removed: see 0085 and 0135."
      fails=$((fails + 1))
    elif diff -q /tmp/pf-paste1.txt /tmp/pf-paste2.txt >/dev/null; then
      printf '%-52s ok (%s bodies)\n' "re-pasting every bundle changes no function" \
        "$(wc -l < /tmp/pf-paste1.txt | tr -d ' ')"
    else
      printf '%-52s FAIL\n' "re-pasting every bundle changes no function"
      diff /tmp/pf-paste1.txt /tmp/pf-paste2.txt | grep '^[<>]' | head -8 | sed 's/^/      /'
      fails=$((fails + 1))
    fi
  fi

  # THE UPGRADE A SCHOOL ACTUALLY PERFORMS.
  #
  # Every check above installs from nothing. That is not what a running school
  # does: it already has the earlier bundles and pastes the new one on top. That
  # difference is not academic here, it is the shape of the incident that cost a
  # real school fifteen migrations, and CI carries a step reproducing that exact
  # historical cutoff.
  #
  # This is the simpler, current question: does the NEWEST bundle apply cleanly
  # to a database that already has all the others, and does verify.sql still
  # come back clean afterwards? That is the instruction being handed to a school
  # today, so it is the one worth failing on.
  newest=$(ls supabase/bundles/*.sql | sort -V | tail -1)
  dropdb --if-exists preflight_upgrade >/dev/null 2>&1
  createdb preflight_upgrade >/dev/null 2>&1
  psql -q -d preflight_upgrade -v ON_ERROR_STOP=1 >/dev/null 2>&1 <<'SQL'
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key, email text,
  raw_user_meta_data jsonb default '{}'::jsonb, raw_app_meta_data jsonb default '{}'::jsonb,
  last_sign_in_at timestamptz, encrypted_password text,
  created_at timestamptz default now());
create or replace function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end $$;
alter default privileges in schema public grant all on tables to postgres, anon, authenticated, service_role;
-- Functions and sequences as well, because a real Supabase project grants them
-- and that changes what a new function's ACL looks like. See 0125: with only
-- the TABLES line, a function created by a migration carries no grant to
-- `authenticated`, so every guard asserting "no fn__ helper is reachable from a
-- browser" passes on a database where it could not have failed.
alter default privileges in schema public grant all on functions to postgres, anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to postgres, anon, authenticated, service_role;
SQL
  ok=1
  for b in $(ls supabase/bundles/*.sql | sort -V); do
    [ "$b" = "$newest" ] && continue
    psql -q -d preflight_upgrade -v ON_ERROR_STOP=1 -f "$b" >/dev/null 2>/tmp/pf.err || {
      printf '%-52s FAIL\n' "upgrade: the school as it was (${b##*/})"
      head -3 /tmp/pf.err | sed 's/^/      /'; fails=$((fails + 1)); ok=0; break
    }
  done
  if [ "$ok" = 1 ]; then
    # ONE transaction, exactly as the SQL Editor runs a pasted file. A bundle
    # that only works statement by statement fails for the school.
    if psql -q -d preflight_upgrade -v ON_ERROR_STOP=1 --single-transaction \
         -f "$newest" >/dev/null 2>/tmp/pf.err; then
      printf '%-52s ok\n' "upgrade: ${newest##*/} onto an existing school"
    else
      printf '%-52s FAIL\n' "upgrade: ${newest##*/} onto an existing school"
      head -5 /tmp/pf.err | sed 's/^/      /'; fails=$((fails + 1)); ok=0
    fi
  fi
  if [ "$ok" = 1 ]; then
    verify_clean preflight_upgrade "upgrade: verify.sql renders, no FAIL row"
  fi

  # CI's own Sanity checks block, extracted from ci.yml and run here. It is a
  # caller of a dozen fee functions and nothing was checking it: 0138 changed
  # fn_add_discount to take a child rather than an enrolment, every suite and
  # every guard passed, preflight said CLEAN, and CI went red on one line
  # inside that block. See the header of scripts/ci-sanity.sh.
  if [ "$ok" = 1 ]; then
    step "CI's own Sanity checks block" \
      env PGDATABASE=preflight_upgrade bash scripts/ci-sanity.sh
  fi

  # ------------------------------------------------------------------------
  # detect.sql MUST RUN ON THE DATABASE IT EXISTS TO DIAGNOSE.
  #
  # THE GAP THIS CLOSES, AND IT COST A RED CI RUN. Everything above installs
  # every migration first, so detect.sql was only ever asked against databases
  # that have everything. Its whole purpose is the opposite case: its own header
  # says "read-only, safe to run any time, run it BEFORE any repair file". And
  # it is ONE statement, so a single raise prints NO ROWS AT ALL, which looks
  # exactly like a clean report.
  #
  # Measured, not reasoned about. detect.sql carried
  # `'public.login_secrets'::regclass`, and on a database at migration 0037 that
  # is
  #     ERROR: relation "public.login_secrets" does not exist
  # so the file a school runs when their database is behind could not run when
  # their database was behind. A boolean AND chain in a VALUES list has no
  # short-circuit guarantee, so the `to_regclass(...) is not null` sitting one
  # line above it did not help. to_regclass() everywhere is the fix.
  #
  # CI's upgrade replay caught it. Preflight's own note said that replay was a
  # step it did not run: a gap recorded and left open. Closed here.
  #
  # WHY verify.sql IS ONLY ASKED AT THE END, and this is a real difference
  # between the two files rather than laziness. verify.sql checks BEHAVIOUR
  # where it can, because that is the whole reason it catches things a catalogue
  # query cannot: `public.fn__attendance_pct(8, 1, 2, 12) <> 83.3` is worth ten
  # rows asking whether functions exist. A call to a function that does not
  # exist raises while the statement is being PLANNED, before any CASE or AND
  # can guard it, so making verify.sql runnable at every prefix would mean
  # replacing those behaviour checks with catalogue checks. That trade is the
  # wrong way round: verify.sql is what a school runs AFTER pasting the bundles,
  # to confirm the paste worked, and detect.sql is the one for a database that
  # is behind. Raise-proofing verify.sql's TABLE lookups is still worth doing
  # and is done, which is why it now runs from bundle 13 onward instead of only
  # at the end.
  echo
  echo "== the diagnostics, on a database part-way through the bundles =="
  bad=0
  last=$(ls supabase/bundles/*.sql | sort -V | wc -l)
  for upto in 1 6 13 16 "$last"; do
    db="preflight_partial"
    dropdb --if-exists "$db" >/dev/null 2>&1
    createdb "$db" >/dev/null 2>&1
    psql -q -d "$db" -v ON_ERROR_STOP=1 >/dev/null 2>&1 <<'SQL'
create schema if not exists auth;
create table if not exists auth.users (id uuid primary key, email text,
  raw_user_meta_data jsonb default '{}'::jsonb, raw_app_meta_data jsonb default '{}'::jsonb,
  last_sign_in_at timestamptz, encrypted_password text,
  created_at timestamptz default now());
create or replace function auth.uid() returns uuid language sql stable as $$ select null::uuid $$;
do $$ begin
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end $$;
alter default privileges in schema public grant all on tables to postgres, anon, authenticated, service_role;
-- Functions and sequences as well, because a real Supabase project grants them
-- and that changes what a new function's ACL looks like. See 0125: with only
-- the TABLES line, a function created by a migration carries no grant to
-- `authenticated`, so every guard asserting "no fn__ helper is reachable from a
-- browser" passes on a database where it could not have failed.
alter default privileges in schema public grant all on functions to postgres, anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to postgres, anon, authenticated, service_role;
SQL
    for b in $(ls supabase/bundles/*.sql | sort -V                | awk -F/ -v n="$upto" '{ x = $NF; sub(/_.*/, "", x); if (x + 0 <= n + 0) print }'); do
      psql -q -d "$db" -v ON_ERROR_STOP=1 -f "$b" >/dev/null 2>&1
    done
    # The number of rows is the assertion. A raise prints none, and grepping for
    # the word FAIL on no output finds nothing and reports success, which is the
    # trap verify_clean was written for.
    want=$(( $(grep -c '^union all' supabase/verify.sql) + 1 ))
    files="supabase/repair/detect.sql"
    # verify.sql from bundle 13 on. Below that its behaviour checks call
    # functions the database does not have yet, which raises at plan time; see
    # the note above for why that is the right trade rather than a defect.
    [ "$upto" -ge 13 ] && files="$files supabase/verify.sql"
    for f in $files; do
      out=$(psql -q -d "$db" -f "$f" 2>&1)
      if printf '%s
' "$out" | grep -qE '^(psql:|ERROR)'; then
        printf '%-52s FAIL
' "diagnostics: ${f##*/} on bundles 1-$upto"
        printf '%s
' "$out" | grep -E '^(psql:|ERROR)' | head -2 | sed 's/^/      /'
        bad=$((bad + 1)); fails=$((fails + 1))
        continue
      fi
      rows=$(printf '%s
' "$out" | sed -n 's/^(\([0-9]\+\) rows\?)$/\1/p' | tail -1)
      if [ "$f" = supabase/verify.sql ] && [ "${rows:-0}" != "$want" ]; then
        printf '%-52s FAIL
' "diagnostics: verify.sql on bundles 1-$upto"
        echo "      printed ${rows:-0} rows, expected $want" ; bad=$((bad + 1)); fails=$((fails + 1))
      fi
    done
  done
  [ "$bad" = 0 ] && printf '%-52s ok\n' "detect.sql at every stage, verify.sql from 13 on"

  echo
  echo "== every SQL suite, on the fresh migrations database =="
  bad=0
  for t in supabase/tests/*.sql; do
    psql -q -d preflight_migrations -v ON_ERROR_STOP=1 -f "$t" >/dev/null 2>/tmp/pf.err || {
      printf '%-52s FAIL\n' "${t##*/}"; grep -E 'ERROR|FAIL' /tmp/pf.err | head -3 | sed 's/^/      /'
      bad=$((bad + 1)); fails=$((fails + 1))
    }
  done
  [ "$bad" = 0 ] && printf '%-52s ok (%s suites)\n' "all SQL suites" "$(ls supabase/tests/*.sql | wc -l)"

  # In REVERSE too, which CI also does. A suite that only passes when its
  # predecessor has just run is depending on that predecessor's leftovers, and
  # will fail the day somebody reorders them.
  bad=0
  for t in $(ls supabase/tests/*.sql | sort -r); do
    psql -q -d preflight_migrations -v ON_ERROR_STOP=1 -f "$t" >/dev/null 2>/tmp/pf.err || {
      printf '%-52s FAIL\n' "${t##*/} (reverse order)"
      grep -E 'ERROR|FAIL' /tmp/pf.err | head -3 | sed 's/^/      /'
      bad=$((bad + 1)); fails=$((fails + 1))
    }
  done
  [ "$bad" = 0 ] && printf '%-52s ok\n' "all SQL suites again, in reverse order"
fi

# WHAT THIS SCRIPT STILL DOES NOT RUN.
#
# Printed every time, not hidden behind a flag. The first version said
# "PREFLIGHT CLEAN" on a commit CI then failed, because it silently covered nine
# of the ten multi-line CI steps. A checker that does not say what it skipped is
# claiming more than it checked, which is the same fault as one that lies.
echo
echo "== CI steps this script does NOT run =="
python3 scripts/preflight-gaps.py

echo
if [ "$fails" = 0 ]; then
  # --quick SAYS SO, AND THE FIRST VERSION DID NOT. It printed the same
  # "PREFLIGHT CLEAN. Safe to push." as a full run while skipping the four
  # passes that only exist because a school pastes bundles by hand: the fresh
  # installs, the CRLF spelling, the RE-PASTE comparison and the upgrade path.
  #
  # That cost a red CI on migration 0127. It added two parameters to
  # fn_signup_school by dropping the five-argument version, and 0071 grants
  # exactly that signature, hardcoded, inside a bundle a school has already
  # pasted. Bundle 7's second paste then failed on the grant and rolled the
  # whole bundle back, and because later bundles patch functions from their own
  # text, ELEVEN function bodies came out different. The re-paste comparison is
  # what catches that, and a clean quick run had said it was safe to push.
  #
  # A checker that does not say what it skipped is claiming more than it
  # checked, which is the same fault as one that lies. The line above this
  # block says exactly that about the CI steps; it was not true of the mode.
  if [ "$QUICK" = 1 ]; then
    echo "QUICK PREFLIGHT CLEAN, AND QUICK IS NOT THE WHOLE OF IT."
    echo
    echo "Skipped, every section that needs a database of its own:"
    # DERIVED FROM THIS FILE, NOT TYPED. The first version of this list was
    # typed, and it was wrong within the hour: it named the four bundle passes
    # and left out EVERY SQL SUITE, which is the section that then caught a
    # real failure in CI (operator_billing.sql assertion 23). A hand-kept list
    # of what a checker skipped is a second thing to keep in step, and this
    # whole message exists because the first one was not kept in step.
    sed -n '/^if \[ "\$QUICK" = 0 \]; then$/,/^fi$/p' "$0" \
      | grep -oE '^ *echo "== .* =="' | sed -E 's/^ *echo "== /  /; s/ ==" *$//'
    echo
    echo "So: no SQL suite ran, no bundle was pasted, and nothing was checked"
    echo "on a database built the way a school's is. Run it without --quick"
    echo "before pushing anything at all that touches supabase/."
    exit 0
  fi
  echo "PREFLIGHT CLEAN. Safe to push."
  exit 0
fi
echo "$fails CHECK(S) FAILED. Do not push."
exit 1
