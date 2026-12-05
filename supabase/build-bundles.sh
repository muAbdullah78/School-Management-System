#!/usr/bin/env bash
# Regenerate supabase/bundles/ from supabase/migrations/.
#
# Loading four dozen files by hand into the Supabase SQL Editor is where setups
# go wrong: it is easy to lose your place, and re-running a file you already ran
# fails with a confusing "already exists" error. These bundles reduce it to
# four pastes.
#
# WHY THREE AND NOT ONE: the SQL Editor runs each paste as ONE transaction, and
# Postgres forbids USING a new enum value in the transaction that added it.
# 0032 adds 'parent' to user_role and 0033 onwards compare against it, so the
# split has to fall exactly there. Do not merge the bundles.
#
# Run after adding or renaming any migration. CI fails if the committed bundles
# do not match the migrations.
#
# THE GAP THIS SCRIPT USED TO HAVE
#
# The globs below stopped at 0039, so migrations 0040-0046 were in NO bundle.
# CI did not notice, because its check only regenerates the bundles and diffs
# them — with 0040+ outside every glob, the regenerated output matched the
# committed output perfectly and the check stayed green. A school installing
# from the bundles got a database seven migrations behind the app, and every
# screen calling a function from those migrations failed at runtime.
#
# So the coverage assertion at the bottom of this script is not decoration: it
# is the thing that makes the diff check mean anything. Every migration must
# land in exactly one bundle.
set -euo pipefail
cd "$(dirname "$0")/.."

emit() {                       # emit <output> <first-file-glob-index> <files...>
  local out="$1"; shift
  {
    echo "-- ============================================================================="
    echo "-- GENERATED FILE — DO NOT EDIT."
    echo "-- Built from supabase/migrations/ by supabase/build-bundles.sh"
    echo "--"
    echo "-- Paste this whole file into the Supabase SQL Editor and press Run."
    echo "-- Run the bundles in order, one at a time, waiting for each to finish."
    echo "-- ============================================================================="
    echo
    for f in "$@"; do
      # An UNMATCHED glob arrives here verbatim, because this script does not set
      # nullglob and bash passes a pattern that matched nothing through as text.
      # A bundle may legitimately name a range that is not full yet — bundle 6
      # claims 006* before any 0060 exists — so skip the literal pattern rather
      # than dying on `cat: no such file`.
      #
      # Matching on '*' and not on "file missing": a real migration that has been
      # DELETED must still be a hard error, and no filename contains an asterisk.
      case "$f" in *'*'*) continue ;; esac
      echo
      echo "-- ─────────────────────────────────────────────────────────────────────────"
      echo "-- $(basename "$f")"
      echo "-- ─────────────────────────────────────────────────────────────────────────"
      cat "$f"
    done

    # --- The bundle records itself -------------------------------------------
    # 0069 added public.schema_migrations because nothing recorded what a given
    # database had actually had applied — see that file's header for the two
    # times guessing went wrong. A ledger nobody writes to is no better, so
    # every bundle stamps its own contents on the way out.
    #
    # GENERATED, not hand-written, for the reason the coverage check below
    # exists: a list maintained by hand drifts from the list of files, and then
    # the ledger lies about the very thing it was added to make true.
    #
    # to_regprocedure(), never ::regproc. It returns NULL for a missing function
    # where the cast RAISES — and this block MUST be a no-op on a database that
    # has not reached 0069 yet. Bundle 1 is pasted into an empty database where
    # fn_record_migration cannot exist, and a cast there would abort the paste
    # that creates the entire schema.
    echo
    echo "-- ─────────────────────────────────────────────────────────────────────────"
    echo "-- Record what this bundle applied (no-op before 0069 creates the ledger)"
    echo "-- ─────────────────────────────────────────────────────────────────────────"
    echo "do \$ledger\$"
    echo "begin"
    echo "  if to_regprocedure('public.fn_record_migration(text,text,text)') is null then"
    echo "    raise notice 'migration ledger not present yet — nothing recorded';"
    echo "    return;"
    echo "  end if;"
    for f in "$@"; do
      case "$f" in *'*'*) continue ;; esac
      echo "  perform public.fn_record_migration('$(basename "$f")', '$(basename "$out")');"
    done
    echo "end \$ledger\$;"
  } > "$out"
  echo "  wrote $out ($(wc -l < "$out") lines)"
}

# --- Every migration must END with a terminated statement ---------------------
# A bundle CONCATENATES the migrations. A file whose last statement has no
# trailing semicolon still applies on its own, because psql flushes the buffer at
# EOF — but in a bundle its closing $function$ runs straight into the next file's
# CREATE and the whole paste dies with "syntax error at or near CREATE".
#
# That happened: 0051 and 0052 were generated from pg_get_functiondef(), which
# emits no terminator. Both were valid alone and broke bundle 5. Checking here
# means generation fails rather than the school-facing artefact silently
# breaking, which is a better place to find out than CI.
unterminated=()
for f in supabase/migrations/*.sql; do
  last=$( { grep -vE '^[[:space:]]*(--.*)?$' "$f" || true; } | tail -1 )
  case "$last" in
    *\;) ;;
    *) unterminated+=("$(basename "$f") — last code line: ${last}") ;;
  esac
done
if [ ${#unterminated[@]} -gt 0 ]; then
  echo "MIGRATIONS WHOSE LAST STATEMENT IS NOT TERMINATED:"
  printf '  %s\n' "${unterminated[@]}"
  echo
  echo "Each of these applies fine alone and BREAKS the bundle it lands in,"
  echo "because a bundle concatenates the files. Add the missing semicolon."
  exit 1
fi

# Clear the directory first. The coverage check below inspects the bundle FILES
# on disk, so a stale bundle left over from a deleted glob would satisfy it and
# the check would pass while the script no longer generates that bundle at all.
# Confirmed by dropping a glob and watching the guard stay green until the stale
# file was removed by hand.
rm -f supabase/bundles/*.sql

echo "Building bundles:"
emit supabase/bundles/1_core.sql          supabase/migrations/00[0-2]*.sql supabase/migrations/003[01]*.sql
emit supabase/bundles/2_parent_role.sql   supabase/migrations/0032_*.sql
emit supabase/bundles/3_portal.sql        supabase/migrations/003[3-9]*.sql
emit supabase/bundles/4_operations.sql    supabase/migrations/004*.sql
# A FIFTH bundle rather than widening bundle 4's glob: a school that has already
# pasted bundle 4 must not be told to paste it again, because re-running a
# migration fails with "already exists". New work goes in a new bundle.
#
# The glob is 005*, so bundle 5 is "everything from 0050 onwards" and the name
# undersells it — 0053 (staff leaving) rides along with search and birthdays.
# That is deliberate: the filename is what SETUP.md tells schools to paste, so
# renaming it would break every existing set of instructions to save a word.
# When bundle 5 has itself shipped widely, start a sixth rather than widen this.
emit supabase/bundles/5_search.sql        supabase/migrations/005[0-6]*.sql
# A SIXTH bundle, for the same reason there was a fifth: bundle 5 has already
# been pasted into a live database, so it is frozen and its glob was narrowed to
# 005[0-6] — the exact set the MANIFEST records — rather than left as 005*, which
# would have silently swallowed 0057 and broken that school's upgrade path for
# the third time.
#
# NOW FROZEN, AND LATE.
#
# The paragraph that used to sit here said "its line goes into the manifest at
# the moment it is handed to a school, and from then on it is frozen". Bundle 6
# was handed to a school and the line was never added, so between then and now
# the glob 006* silently absorbed 0064, 0065, 0066 and 0067 — the third time a
# shipped bundle has changed underneath somebody, and the exact failure the
# MANIFEST was written to stop.
#
# It is frozen here at 005[7-9] + 006[0-7], which is what the file contains as
# handed over, and its line is in the MANIFEST from this commit. The glob is
# narrowed to a closed range rather than left open, because "remember to freeze
# it later" is what failed twice.
emit supabase/bundles/6_photos_and_records.sql \
     supabase/migrations/005[7-9]*.sql supabase/migrations/006[0-7]*.sql

# A SEVENTH bundle, because bundle 6 is frozen above. 0068 (the licence-nag
# timing fix) and 0069 (the migration ledger) go here.
#
# From this bundle onward the ledger exists, so a paste records itself and the
# question "what does production have?" stops being archaeology. This is the
# bundle that has to be pasted for that to start being true.
#
# NOW FROZEN. Bundle 7 has been pasted into a live project, so from this commit
# its glob is a CLOSED range and its line is in the MANIFEST. The open `008*`
# that used to sit here would have swallowed 0090 and changed a file a school
# had already run — the fourth time that would have happened, and the exact
# failure the MANIFEST exists to stop.
emit supabase/bundles/7_ledger_and_limits.sql \
     supabase/migrations/006[89]*.sql supabase/migrations/007*.sql \
     supabase/migrations/008[0-9]*.sql

# An EIGHTH bundle, because bundle 7 is frozen above.
#
# 0090 is a repair: 0067's backfill walked `subscriptions` and wrote a row keyed
# to `schools`, so one subscription whose school no longer existed took the whole
# of bundle 6 down with it — eleven migrations discarded to recount a number.
# This bundle restates 0067's machinery so a database that hit that gets it, puts
# back the foreign key that should have made the orphan impossible, and sweeps
# the internal-helper grants.
#
# NOW FROZEN, on the day it was pasted. Its glob was `009*`, which would have
# swallowed 0091 and changed a file that had already been run — the fifth time.
# Freezing it the moment it ships is the only version of this rule that has ever
# worked; "remember to freeze it later" has failed every time it was tried.
emit supabase/bundles/8_counter_repair.sql \
     supabase/migrations/0090*.sql

# A NINTH bundle, because bundle 8 is frozen above.
#
# 0091 finishes what 0090 could not see. The subscriptions -> schools foreign key
# was present the whole time and NOT VALID: it refused every new orphan and had
# never checked the rows already there, so the diagnostic reported an orphan and
# "ok, the constraint is there" in the same output, two answers that cannot both
# be true of an enforced constraint.
#
# NOW FROZEN, and it took a sixth occurrence of the same mistake to get here.
# Its glob was `0091*.sql 009[2-9]*.sql`, and there was no MANIFEST line to stop
# it, so when 0093 was written the glob quietly swallowed it into a file that
# had ALREADY BEEN PASTED into a live database. A bundle is one transaction: a
# school re-running the changed file to pick up 0093 would re-run 0091 and 0092
# as well, and any statement in those that is not re-runnable rolls the whole
# thing back, 0093 included. That is precisely how bundle 3 cost a real school
# fifteen migrations.
#
# Every bundle from here gets its glob pinned to exactly what it shipped with,
# and a MANIFEST line, on the same day.
emit supabase/bundles/9_validate_constraints.sql \
     supabase/migrations/0091*.sql supabase/migrations/0092*.sql

# A TENTH bundle, because bundle 9 is frozen above.
#
# 0093 is the review system: the table, the eligibility rules, the two public
# views the website reads with no login, and the operator's narrow power to hide
# one for abuse. Nothing in it touches an existing table, so a school that never
# runs it loses reviews and nothing else.
emit supabase/bundles/10_reviews.sql \
     supabase/migrations/0093*.sql

# 0094 is deletion: the rules for when a record may be removed and when it may
# only be archived, and the exact list of what is standing in the way when it
# may not. 0095 is the other half of the same complaint: a login that was never
# attached to a staff record appeared on NO screen, because the roster reads the
# staff table, so creating a teacher login left the roster saying "No staff yet". Before it, nothing in this product could be deleted at all, so a
# name typed in wrong stayed on the roster for ever. It adds functions only and
# alters no existing table, so applying it changes nothing until somebody
# presses Delete.
emit supabase/bundles/11_deletion_and_logins.sql \
     supabase/migrations/0094*.sql supabase/migrations/0095*.sql \
     supabase/migrations/0096*.sql supabase/migrations/0097*.sql

# 0098 and 0099 are the same complaint twice: the application answered one
# question with several numbers. "What are we owed" came back as Rs 8,350,
# Rs 8,100 or Rs 8,062.50 depending on which screen was open, and "how many
# children are here" as three counts, two of which were wrong in opposite
# directions. Both add functions and rewrite existing ones; neither alters a
# table, so applying them changes what the screens SAY and nothing that is
# stored. 0100 finishes what 0097 started: the attendance percentage now exists
# in exactly one function instead of four correct copies, because all four were
# correct on the day they were written and two of them later were not. 0101
# makes the four functions that take a list of rows refuse a key they do not
# read, instead of dropping it: two of them were losing a practical mark or an
# absence flag in silence. 0102 is the same fault in the cash drawer: two
# functions moved cash without telling the till, so a clerk who reversed a
# receipt and took an admission fee could not close their drawer without
# explaining a shortfall the software had created. 0103 is the last of the same
# family: a refundable deposit is the family's money, and it appeared on the
# balance sheet as a liability and on no page the family could open. 0104 is the
# parent-side twin of 0095: a parent login whose family link was never written
# appeared on no screen at all, so the parent saw an empty portal with their own
# name on it and the office had nothing to look at.
#
# NOW FROZEN. Bundle 12 has been pasted into a live school, so its glob stays
# the closed list below and its line stays in the MANIFEST. New work goes in
# bundle 13. This one shipped with a closed list from the start, which is the
# first time in this repository that has been true of a bundle at the moment it
# was handed over.
emit supabase/bundles/12_one_number.sql \
     supabase/migrations/0098*.sql supabase/migrations/0099*.sql \
     supabase/migrations/0100*.sql supabase/migrations/0101*.sql \
     supabase/migrations/0102*.sql supabase/migrations/0103*.sql \
     supabase/migrations/0104*.sql

# A THIRTEENTH bundle, because bundle 12 is frozen above.
#
# 0105 is the parent's half of the attendance number. A day marked `Leave`
# counts against the percentage exactly as absence does, which is right -- the
# figure has to answer "how much of the year was this child here" to carry the
# 75% board-exam rule -- but neither surface a parent looks at ever said so. The
# school granted fifteen days and then sent home a card reading 88.9% with no
# explanation, and the clerk at the counter had nothing printed to settle it
# with. Both parent surfaces now carry the leave figure.
emit supabase/bundles/13_the_leave_the_school_approved.sql \
     supabase/migrations/0105*.sql

# A FOURTEENTH bundle. Bundle 13 has been pasted into a live school, so it is
# frozen above and this is where new work goes.
#
# 0106 closes two holes that both cost money and neither of which anybody in a
# school would ever report. The console's "+14d trial" button added a fortnight
# per press, with no confirmation and no ceiling, against a function whose own
# comment warned that an unbounded extend button becomes a free tier. And the
# parent portal, being a separate route outside the browser's licence gate,
# answered in full for a school that had stopped paying: fees, attendance and
# results, for every family, indefinitely. The office is deliberately NOT locked
# out of its own records, which is 0026's rule and stays.
emit supabase/bundles/14_the_unpaid_school.sql \
     supabase/migrations/0106*.sql supabase/migrations/0107*.sql

# A FIFTEENTH bundle. Bundle 14 has been pasted into a live school, so it is
# frozen above and this is where new work goes.
#
# 0108 is the other half of 0106. Closing an unpaid school changed what the word
# "cancelled" means, and the operator console was never told: it still printed
# 0079's sentence promising that a cancelled or archived school's staff can sign
# in, read, print and export, which stopped being true the day 0106 shipped. It
# also had no way to undo a cancellation at all, on a dialog whose own heading
# offers the things you can do to a school SHORT of destroying it, so the one
# irreversible control on that screen was the cheapest one to press by mistake.
emit supabase/bundles/15_the_one_way_door.sql \
     supabase/migrations/0108*.sql

# A SIXTEENTH bundle. 15 is frozen above.
#
# 0109 is the correction to 0108's own sweep. That migration enumerated every
# action name in this schema with a grep whose character class had no dot in it,
# so the three call sites in 0094 - student.deleted, staff.deleted,
# login.deleted - matched nothing and were never seen. The console printed them
# raw. The naming was hiding the larger fault: all three are called by the
# SCHOOL'S OWN OFFICE and written into the table whose reader is titled "what we
# have done to this school", so a principal deleting a duplicate pupil appeared
# in the vendor's audit feed as something the vendor had done.
#
# 0110 rides with it because the two were found together: making 0109 change a
# return type stopped bundle 7 re-applying, and that turned out to be the only
# thing putting fn_may_mark_subject back after bundle 6's rewrite loop had
# converted the gate for entering marks into one that admits the readonly role.
# 0109 was rewritten to be purely additive; 0110 closes the hole underneath,
# which luck had been covering.
emit supabase/bundles/16_who_actually_did_it.sql \
     supabase/migrations/0109*.sql supabase/migrations/0110*.sql

# A SEVENTEENTH bundle. 16 is frozen above.
#
# 0111 is the commercial change: new bands, new prices, and a THIRD term to buy
# between "monthly, I will think about it" and "a year up front". It is also a
# correctness fix, because the price of N months was computed in two places -
# fn__plan_price and a TypeScript copy of its ladder in the operator console -
# which agreed only for as long as the ladder had two steps.
emit supabase/bundles/17_the_price_of_a_term.sql \
     supabase/migrations/0111*.sql

# AN EIGHTEENTH bundle. 17 is frozen above.
#
# 0112 records HOW a school will pay and which term it chose, so the renewal
# machine has something to act on. No gateway integration: there is no merchant
# account yet, and a card adapter written against documentation and never run is
# not something to put near a customer's money. What works end to end is the
# manual path, which is what most Pakistani schools will use for years - credit
# cards are held by 0.22 percent of adults and debit cards by 7.7 percent.
#
# The card NUMBER cannot be stored by this schema. The gateway token lives in
# its own table with RLS on and no policies, so no application role can read it
# whatever a later migration grants.
emit supabase/bundles/18_a_way_to_pay.sql \
     supabase/migrations/0112*.sql

# A NINETEENTH bundle. 18 is frozen above.
#
# 0113 is the runner. Every renewal invoice in this product existed because
# somebody opened the console and pressed a button, so the failure mode was not
# a bug but a Tuesday: the list is not opened, a school's period ends with no
# invoice ever raised, and it lapses into grace and locks having never been
# asked for money. It raises invoices and does NOT take money - that separation
# survives the arrival of a card gateway, and it means an outage at the gateway
# cannot stop bills going out.
emit supabase/bundles/19_the_renewal_run.sql \
     supabase/migrations/0113*.sql

# A TWENTIETH bundle. 19 is frozen above.
#
# 0114 gives a school its own way out, and closes a hole 0112 opened. 0112 added
# cancel_at_period_end so cancelling would keep a school running to the end of
# what it paid for; fn_effective_status knew nothing about the flag, so once the
# period passed the school fell into the ordinary ladder and read 'grace'. Grace
# exists for a payment in flight and a cancelled school has none, so pressing
# Cancel would have bought a free fortnight every time.
emit supabase/bundles/20_leaving_and_coming_back.sql \
     supabase/migrations/0114*.sql

# A TWENTY-FIRST bundle. 20 is frozen above.
#
# 0115 is the one that stopped two real schools from ever getting in. The signup
# created the school, the trial and the login and then attached no profile,
# because the auth service writes app metadata in a second statement and the
# trigger that reads it fired only on the first. Their owners were shown the
# operator's own gate. This makes the trigger fire on both, moves the decision
# somewhere the repair path can share it, and sweeps up the logins already
# stranded.
emit supabase/bundles/21_a_login_with_no_school.sql \
     supabase/migrations/0115*.sql

# A TWENTY-SECOND bundle. 21 is frozen above.
#
# 0116 is about the addresses a school hands out. It invents most of them, so
# names collide across schools and "Forgot password" posts a reset link into a
# mailbox nobody owns. Two answers: ask whether an address is free BEFORE
# filling in the form, and keep the password the office chose so it can tell
# somebody again. The key ring is sealed harder than anything else in this
# schema, and verify.sql checks the seal rather than the table.
emit supabase/bundles/22_the_school_keeps_the_keys.sql \
     supabase/migrations/0116*.sql

# A TWENTY-THIRD bundle. 22 is frozen above.
#
# 0117 goes with the sign-in rebuild. One page served an operator console, a
# school back office and a parent portal, and 0115's replacement for its wall
# said the same thing about the two different ways of having no school: nothing
# ever attached this login, or somebody closed it. Only a definer function can
# tell those apart, because a closed login reads no profile at all by design.
emit supabase/bundles/23_which_door_you_came_through.sql \
     supabase/migrations/0117*.sql

# A TWENTY-FOURTH bundle. 23 is frozen above, and it has been pasted.
#
# 0118 is the first bundle in this project that is purely about speed, and the
# reason it needed a migration rather than a note is that the cost is invisible
# for the first year. student_balance() joins four tables and two of them had no
# index on the column it joins by; measured at a five-year school it is 10.13 ms
# a call against 1.76 ms, and at a one-year school there is no difference at all.
# So the schools that would feel it are the ones that have been paying longest,
# and nobody would ever connect the two. Same shape of gap on the audit log:
# 33,016 buffers to show a screen of 200 rows, against 471.
#
# Found by simulating two years of one school's use (supabase/sim/) rather than
# by reading the schema, which is the only way a cost like this shows up.
emit supabase/bundles/24_a_balance_should_not_read_the_whole_ledger.sql \
     supabase/migrations/0118*.sql

# A TWENTY-FIFTH bundle. 24 is not frozen yet, but keeping one migration to a
# bundle here costs nothing and means a school that has already pasted 24 does
# not have to be told to paste it again.
#
# 0119 is data a school loses by pressing one button in the natural order. The
# office presses Year Rollover on 1 April because the teachers need the new
# class lists; fn_rollover marks the finished year's enrollments `promoted`;
# and both fn_generate_result_cards and fn_result_readiness selected pupils
# with `e.status = 'active'`. So from that moment last year's result cards
# cannot be produced, the generator reports nothing and readiness reports no
# problem. The marks are all still there.
emit supabase/bundles/25_last_year_still_gets_its_result_cards.sql \
     supabase/migrations/0119*.sql

# A TWENTY-SIXTH bundle.
#
# 0120 is the em dash rule, applied to the one place under supabase/ where it
# was never a comment: the sentences the software says out loud when it
# refuses. 27 of them, each repunctuated by hand, because the dash was doing
# three different jobs and a global swap would have produced "That invoice is
# voided: allocate the payment elsewhere", which nobody would write.
emit supabase/bundles/26_the_em_dash_a_clerk_reads.sql \
     supabase/migrations/0120*.sql

# A TWENTY-SEVENTH bundle.
#
# 0121 is the one finding from the two-year simulation that a school could not
# have worked around. A class teacher marks a child absent by mistake and
# presses Finalize; fn_finalize_attendance sets is_locked, fn_mark_attendance
# skips a locked row, and NOTHING in the schema at any privilege level cleared
# that flag. Reproduced as the owner, on their own school, with a reason: the
# register did not change.
#
# It matters more than a wrong mark. The attendance percentage on the result
# card is computed from attendance_daily, so the wrong figure is printed and
# sent home every term, and the least privileged user in the product was the
# one who could create a state the owner could not undo.
emit supabase/bundles/27_a_finalised_register_can_be_reopened.sql \
     supabase/migrations/0121*.sql

# A TWENTY-EIGHTH bundle.
#
# 0122 is 0120 finished. 0120 swept the em dash out of every `raise exception`
# message and left every other string alone, which turned out to be the half
# that people actually read: six message templates sent to PARENTS by SMS
# ("Fee received. Thank you — {school}."), the missing-value placeholder in
# thirteen report and search functions, and twenty-seven sentences the software
# says while working rather than while refusing.
#
# It repairs the data too. fn__default_message_templates runs once, at signup,
# so patching the function does nothing for a school that already exists: their
# message_templates rows, and any message queued and not yet sent, are
# repunctuated by the exact fragment only, so a template a school has edited
# for itself keeps its own wording.
emit supabase/bundles/28_the_em_dash_a_parent_receives.sql \
     supabase/migrations/0122*.sql

# A TWENTY-NINTH bundle.
#
# 0123 was reported by a school: two screens showed two different names for it,
# Settings said one thing and the operator console another. There are two name
# columns, schools.name and school_settings.name, and public.schools carries
# only SELECT policies, so a signed-in user could never change the first one by
# any route. The moment a school edited its own name the two diverged for good,
# and the school was then billed under a name it had not chosen.
#
# Fixed as a trigger rather than a new RPC, because an RPC fixes the two screens
# that exist and leaves the next one free to diverge again. The backfill heals
# the schools already carrying two names, skipping the "Your School" placeholder
# so a real name is never overwritten by it.
emit supabase/bundles/29_a_school_has_one_name.sql \
     supabase/migrations/0123*.sql

# A THIRTIETH bundle.
#
# 0124 is the second half of what the same school reported. They signed up
# twice with one email, the second attempt was correctly refused, and it left a
# school behind that nobody could open and they could not delete.
#
# signup-school already tried to roll the school back, with
# `from('schools').delete()`, and that statement could never once have worked: a
# trigger creates the school_settings row the instant the school is inserted,
# school_settings.school_id is ON DELETE NO ACTION, and a signup writes rows in
# six tables. Every attempt died on a foreign key violation whose result nobody
# read, so the friendly "that email already has an account" was returned and the
# school stayed.
#
# fn_signup_rollback walks every table with a foreign key to schools, derived
# from the catalogue rather than a list, and refuses anything with a login, a
# pupil, a payment or an invoice against it. THE EDGE FUNCTION MUST BE
# REDEPLOYED for new signups to use it; this bundle is what makes the function
# exist for it to call.
emit supabase/bundles/30_a_failed_signup_leaves_nothing_behind.sql \
     supabase/migrations/0124*.sql

# A THIRTY-FIRST bundle, and bundle 29 is NOT reopened to fix what it shipped,
# because a school has already pasted it.
#
# 0125 closes two functions a browser could execute: fn__mirror_school_name,
# which 0123 added four hours earlier with `revoke ... from public, anon` and no
# `authenticated`, and fn_record_migration, open since 0069, which writes the
# ledger that verify.sql and detect.sql read to answer "what is installed here".
#
# THE REASON NEITHER WAS CAUGHT is worth more than the fix. A real Supabase
# project grants FUNCTIONS to authenticated by default privilege, so a new
# function carries an explicit grant and revoking PUBLIC leaves it. Both
# harnesses in this repository granted TABLES only, so every function they
# created carried no such grant, and all four guards that assert "no fn__ helper
# is reachable from a browser" passed on a database where they could not fail. A
# school found it by running verify.sql. Both harnesses are fixed in the same
# commit, and preflight now refuses to report on a database that cannot express
# the defect at all.
emit supabase/bundles/31_the_harness_could_not_see_a_function_grant.sql \
     supabase/migrations/0125*.sql

# A THIRTY-SECOND bundle. 0126 is the largest single thing this project has
# ever done to a school's storage, and it is one measurement:
#
#   audit_log                      214,787 rows      479 MB
#   the whole rest of the database                    92 MB
#
# 206,809 of those rows were the register and the mark sheet, copied. The audit
# trigger wrote a full row for every attendance mark (where `after` IS the row
# and the actor IS its marked_by, checked on all 112,082 of them) and another
# for every pupil when the day was finalised (where the only key that differed
# was `is_locked`, on all 94,727 of them). So the trigger now skips exactly
# those two cases on exactly three tables, fn_finalize_attendance and
# fn_lock_assessment each write ONE row saying what happened, and the rows
# already written are folded into those and removed. Measured after:
#
#   audit_log      11 MB      the database      103 MB
#
# 468 MB back on one school, which is the difference between one school over
# the free tier's 500 MB and four schools inside it. Money is untouched: the
# next entity down the list is payments at 4,845 rows, and no money or
# permission table is named anywhere in the rule.
#
# THE READER MUST RUN ONE MORE THING BY HAND. A delete marks rows dead and does
# not shrink the file, so after this bundle:  vacuum full public.audit_log;
# on its own, because VACUUM cannot run inside a transaction and a pasted file
# is one.
emit supabase/bundles/32_the_register_was_written_twice.sql \
     supabase/migrations/0126*.sql

# A THIRTY-THIRD bundle. Reported by the vendor looking at Settings on a school
# he had just created: "a starter plan is by default, annual payment showing in
# the settings". He is right, and it is not a display bug.
#
#   insert into public.subscriptions (school_id, plan_code, status, trial_ends_on)
#   values (v_id, 'starter', 'trialing', current_date + 14);
#
# That is the whole of what fn_signup_school wrote. Plan hardcoded, cycle left
# to the column default of yearly, term_months left to the column default of
# 12. So every school in the console was on Starter paying annually whatever
# was agreed on the phone, and fn_my_next_payment quoted them Rs 20,000 when
# they had agreed Rs 2,000 a month.
#
# Pulling on it found two more, both about money and both wrong today.
#
# `quarterly` was not a value of the billing_cycle enum, although
# plans.price_quarterly is populated, is charged by fn__plan_price and is one of
# the three terms fn_my_next_payment offers. So a school paying every three
# months got an invoice that said monthly.
#
# And fn_platform_due_soon and fn_platform_renewal_message both worked out how
# many months the next invoice covers as
# `case when cycle = 'yearly' then 12 else 1 end`, while the invoice is priced
# by fn__renewals_due on term_months, which fn_activate_subscription never
# wrote. Staged on a real database: a school on a monthly term whose last
# period was yearly has an invoice of Rs 2,000 coming, and the console's
# renewals worklist and the WhatsApp message to the school both said Rs 20,000.
# Ten times the truth, sent to the customer.
#
# Also closes a loophole found while writing the signup form rather than while
# reading the function: the `custom` plan is active, has student_limit NULL and
# price_monthly 0, so a school choosing it would have got unlimited pupils for
# nothing for ever, with every renewal invoice for Rs 0. Signup now takes only
# a plan that has a price, which is a clause a second by-arrangement plan
# cannot walk through either.
emit supabase/bundles/33_a_school_picks_its_plan_and_how_it_pays.sql \
     supabase/migrations/0127*.sql

# A THIRTY-FOURTH bundle. Reported by the vendor of a real school in his own
# console: "the school is only allowed to have 150 students but it exceeds to
# 200 plus students so this is a loophole. We should not allow any school
# exceed their limit. If they want more entries for their students we have to
# create a request box that directly goes to our admin."
#
# Nothing enforced it, and the code said so out loud: fn_my_licence computed
# the breach and then told the school "We will move you to the right plan at
# your next renewal. Nothing stops working." A school could sit at 228 pupils
# on a 150 plan for a year, paying Rs 2,000 a month for Rs 3,500 a month of
# use.
#
# THE BLOCK STOPS EVERYONE, INCLUDING THE OWNER, which is the vendor's own
# decision taken against the recommendation and recorded as such in the
# migration header. What blunts it: the warning starts at 90% of the limit
# whatever the renewal date, there are always two ways out (mark a child who
# has left as left, which frees a place and needs nobody, or the request box,
# which reaches the console and offers room-on-this-plan and move-us-up as
# separate answers), and the block is on ADMISSION ONLY. Nothing already
# entered is touched, no screen closes, no report stops.
#
# It does NOT say "move up a plan yourself". Nothing in this product lets a
# school change its own plan, and 0128 carries a guard that fails if any of the
# three functions that talk to a school ever claims otherwise.
#
# THE THREE PATHS IT GATES, and the one it must not:
#   fn_admit_student        the only function in the schema that inserts a
#                           pupil; fn_enquiry_admit and fn_import_students both
#                           come through it
#   fn_set_student_status   bringing a child back from a leaving state, which
#                           reactivates their enrolment and so raises the roll
#   fn_import_students      asked once for the whole file, so a 300-row import
#                           into a 150 plan is refused up front rather than
#                           importing 150 and failing 150 times
#   fn_rollover             NOT GATED. It inserts enrolments for next year,
#                           which is the same children a year older. Gating it
#                           would leave a school over its limit with no
#                           register, no challans and no classes for the new
#                           year.
#
# No grandfathering: the migration REPORTS which schools are over and by how
# much, and the console grants allowances. Auto-granting every over-limit
# school its current count would make the limit change nothing on the one day
# it starts existing.
emit supabase/bundles/34_a_plans_student_limit_means_something.sql \
     supabase/migrations/0128*.sql

# A THIRTY-FIFTH bundle, and the only one so far that is a security fix rather
# than a feature. It closes what migration 0024 closed in 2024, on the table
# 0024 missed.
#
# 0024's own words: "the blanket table grant (0001) + role-only RLS let a
# teacher write attendance_daily / mark_entries DIRECTLY via PostgREST,
# bypassing fn_may_manage_class". It revoked the direct DML on those two and
# left `assessments` alone, with blanket INSERT, UPDATE and DELETE for
# `authenticated` and a policy checking only the school and the role.
#
# assessments is the one with a CASCADE under it. mark_entries.assessment_id is
# ON DELETE CASCADE, and a cascade is not subject to row security, to any
# function's checks, or to mark_entries.is_locked. Measured on the finished demo
# school, as one subject teacher, in one statement:
#
#     BEFORE: 663 assessments, 10944 marks (5364 locked)
#     AFTER:    0 assessments,  4983 marks (   0 locked)
#
# So: the assessment policies narrow to the class AND subject the teacher
# actually teaches, deleting an assessment is owner and principal only, and
# three BEFORE DELETE triggers refuse any delete that would destroy a finalised
# mark, whichever route it came in by. Removing an exam paper nobody has marked
# still works, and the marks that go with it are audited with their count.
#
# It also tightens the attendance and marks policies to match the grant 0024
# revoked. Nothing changes today, because the grant is what holds them shut;
# what changes is that re-granting direct DML for a bulk import no longer
# reopens the hole.
emit supabase/bundles/35_the_register_belongs_to_a_class.sql \
     supabase/migrations/0129*.sql

# A THIRTY-SIXTH bundle. Five caller-supplied dates were unbounded, and two
# calls to the app's own function put a real school's register between 1900 and
# 2099:
#
#     ACCEPTED a 2099 date: {"total": 1, "marked": 1, "skipped": 0}
#     ACCEPTED an 1900 date: {"total": 1, "marked": 1, "skipped": 0}
#     the register now runs 1900-01-01 to 2099-12-31
#
# The harm is a typed year rather than an attacker. attendance_daily is keyed on
# (enrollment_id, attendance_date), so 2062 for 2026 creates a row that appears
# on no screen, is counted in the percentage the parent portal shows, and can
# never be found again. A challan due in 2062 never becomes overdue, so that
# family never appears on the defaulter list. A fee effective from 1900 reprices
# every challan the school has ever raised.
#
# AND THE CALENDAR IT SHOULD BE BOUNDED BY DID NOT EXIST. The first-run wizard
# asked for the academic year's NAME and nothing else, so setupSchool() passed
# `starts_on: null, ends_on: null` and every school ever set up through the app
# has a current year with no dates on it. So this bundle does the dates first
# (required on new sessions, sane, at most 60 per school) and the bounds second,
# and the wizard now asks for them, pre-filled for an April to March year.
#
# A YEAR THAT ALREADY HAS NO DATES IS LEFT EXACTLY AS IT IS. Deriving
# "April to March" from a name would be a guess, and a wrong guess puts wrong
# dates on a live school's academic year and then rejects its real register. The
# migration reports them, verify.sql keeps reporting them, and the bound arrives
# the moment somebody fills the two fields in.
emit supabase/bundles/36_a_school_year_has_dates.sql \
     supabase/migrations/0130*.sql

# --- 37 ----------------------------------------------------------------------
# A discount is a promise, and a plan a school can actually choose.
#
# TWO MIGRATIONS IN ONE BUNDLE because they ship as one change to the signup
# flow: 0131 gives the vendor something to sell other than the price list, and
# 0132 gives a school a plan screen that can write what it chose. Split across
# two bundles, a school that pasted only the first would have a discount box on
# a screen that cannot save the plan it is attached to.
#
# Both are additive. 0131 creates two tables and replaces
# fn_activate_subscription with the same function plus a discount block. 0132
# adds schools.region, and DROPS AND RECREATES fn_signup_school_on_plan to take
# an eighth parameter, which is the one thing in here that is not a pure
# addition: an overload would make the Edge Function's seven-argument call
# ambiguous and take public signup down, so the old signature goes first. The
# new parameter is last and defaulted, so an Edge Function deployment that
# predates this bundle keeps working.
emit supabase/bundles/37_a_discount_and_a_plan_you_can_choose.sql \
     supabase/migrations/0131*.sql supabase/migrations/0132*.sql

# --- 38 ----------------------------------------------------------------------
# Two roles withdrawn, and the register handed back to the teacher.
#
# THREE MIGRATIONS IN ONE BUNDLE because they are one change to who does what,
# and a school that pasted only part of it would be in a worse state than
# before. 0133 leaves the office as one role; 0134 and 0135 then take marking
# and test-setting away from the principal, which only makes sense once the
# office is that one role. Split up, a school could end up with the marking
# revoked and the clerk still on the counter unable to take a payment.
#
# THE ONE THING IN HERE THAT IS NOT ADDITIVE is 0133's UPDATE: every
# admin_clerk and accountant profile becomes a principal. That is deliberate
# and it is reported by email address as the migration runs, so the school can
# see who gained approval rights and demote anybody it would rather not. The
# reasoning, including why READ ONLY would have been the tidier answer and the
# one that breaks a school, is at the top of 0133.
#
# 0134 creates attendance_subject, which is a new table and therefore additive.
# 0135 adds a trigger to assessments; both its migration and this bundle drop
# it first, because `create trigger` has no `if not exists` and a re-paste of a
# bundle must not abort. A bundle is one transaction, so one failed statement
# rolls back every migration in it.
emit supabase/bundles/38_the_register_belongs_to_the_teacher.sql \
     supabase/migrations/0133*.sql supabase/migrations/0134*.sql supabase/migrations/0135*.sql

# --- 39 ----------------------------------------------------------------------
# The cash drawer and the WhatsApp outbox come out.
#
# ONE MIGRATION, AND IT IS THE FIRST REMOVAL THIS PROJECT HAS SHIPPED. Twelve
# functions are reproduced whole first, with their till and outbox lines taken
# out, and only then is the feature sealed, so there is no window in which a
# live call reaches something that is already closed.
#
# It SEALS rather than drops, and that is not caution. Bundles 4, 7, 8, 24 and
# 28 are frozen by the MANIFEST below and name the three tables in plain DDL,
# so a drop makes every one of them refuse to re-apply, and re-applying a
# bundle is what verify.sql and supabase/repair/detect.sql tell a school to do.
# The rows go, the policies go, RLS is FORCED so the seal binds the owner too,
# and every till and outbox function is revoked from anon, authenticated and
# service_role. Nothing on a screen, nothing in the API, nothing in the data.
#
# It must be pasted AFTER bundle 38 and not instead of it: 38 rewrote
# fn_finalize_attendance, and 39 rewrites it again to take the absence-message
# hook out. Pasted the other way round, 38 would put the hook back and the
# function would call something that no longer exists.
emit supabase/bundles/39_the_cash_drawer_and_the_outbox_come_out.sql \
     supabase/migrations/0136*.sql

# --- 40 ----------------------------------------------------------------------
# The ledger never got its baseline.
#
# Found on a real database that reported 69 migrations applied when it had 136,
# with every object of all thirty-nine bundles present and correct. 0069 seeds
# the 0001-0067 baseline only when the ledger is EMPTY, and refuses to seed at
# all when its probes say the chain is incomplete. If the refusal happens on the
# paste that carries 0069, that same bundle's closing block then records its own
# files, the ledger is non-empty for ever, and the baseline can never arrive.
#
# A no-op on every database not in that state, because fn_record_migration does
# nothing on conflict and the rows are already there.
emit supabase/bundles/40_the_ledger_never_got_its_baseline.sql \
     supabase/migrations/0137*.sql

# --- 41 ----------------------------------------------------------------------
# The fee module, rebuilt around the month.
#
# THREE MIGRATIONS IN ONE BUNDLE because they are one change and a database
# holding only some of them is a database with two billing models in it. 0139
# bills on top of 0138's child-scoped discounts; 0140's month view reads what
# 0139 writes.
#
# The fault they fix is the root of the fee module: a fee did not exist until
# somebody pressed Generate Challans, one class at a time, and nothing recorded
# which classes had been done. A class nobody billed had no UNPAID fees, it had
# no fees, so every total agreed the month had gone well. "How many of my pupils
# have paid this month" could not be answered, because the honest answer was a
# statement about which buttons had been pressed.
emit supabase/bundles/41_the_fee_module_rebuilt_around_the_month.sql \
     supabase/migrations/0138*.sql supabase/migrations/0139*.sql supabase/migrations/0140*.sql

# --- 42 ----------------------------------------------------------------------
# The counter could not see the discount.
#
# Two screens showed the same child's fee and did not show the same thing. The
# child's page in Students named the class, the fee before the concession, the
# concession, its rate and its reason. The counter, which is where the money is
# actually taken, showed a name, a GR number and one balance that mixed this
# month with every month behind it.
#
# It also carries a fix to something that shipped in bundle 41 and had never
# once been executed: fn_student_fee_for_month's fallback for a child whose
# enrolment is in no session covering the month ordered by
# extract(epoch from (date - date)), and date minus date is an integer, so that
# branch raised the moment it was reached.
emit supabase/bundles/42_the_counter_could_not_see_the_discount.sql \
     supabase/migrations/0141*.sql

# --- 43 ----------------------------------------------------------------------
# The register goes in as fast as it is read.
#
# A school signs up with four hundred children already in a paper register, and
# the product had two ways in: an admission form at minutes a child, and a CSV
# importer that asks a head teacher to produce a column-mapped spreadsheet and
# then read validation errors. Both lose the trial before the dashboard is ever
# seen. This adds the third way, and with it the GR-number handling a school
# that numbered its own register by hand has always needed.
emit supabase/bundles/43_the_register_goes_in_as_fast_as_it_is_read.sql \
     supabase/migrations/0142*.sql

# --- 44 ----------------------------------------------------------------------
# A roll number you can see, and a portal that makes itself.
#
# Three things 0142 left to the clerk. The grid opened on an empty Roll column
# against a class that might already hold thirty children, and nothing in this
# schema forbids two of them on roll 1. Every parent login had to be made by
# hand, one press per family, which does not survive four hundred children in an
# afternoon. And the verify row asserting that a draft record is billed and
# registered like any other named a function that does not exist, so it checked
# nothing.
emit supabase/bundles/44_a_roll_number_you_can_see.sql \
     supabase/migrations/0143*.sql

# --- 45 ----------------------------------------------------------------------
# The admin console could not see the discount, and the code creator leaned
# on the table constraints for its refusals.
#
# fn_platform_school_detail returned money and licence but no discount block,
# so an operator opening one school in particular could not tell whether the
# invoice reflected a promo the Discounts tab already knew about. And
# fn_platform_save_discount let discount_codes' check constraints do the
# talking, which for the operator meant "violates check constraint
# discount_codes_percent_chk" instead of "a percentage over 100 is a payment
# to the customer". Same shape as 0141: no return-type change, so it re-applies
# as a no-op.
emit supabase/bundles/45_the_admin_console_could_not_see_the_discount.sql \
     supabase/migrations/0144*.sql

# --- 46 ----------------------------------------------------------------------
# Subjects you can manage anywhere, and a defaulters list for any month.
#
# Subject creation lived only inside Exam Setup, so a school that had not built
# an exam had no subjects and the Subject Teachers tab was a dead end. And the
# defaulters report was a lifetime running balance with no way to isolate one
# billing month. This adds the CRUD on the per-class subjects table (no schema
# re-normalisation: it is already the class-to-subject mapping) and a per-month
# defaulters function, both alongside the existing objects. Re-pasting is a
# no-op.
emit supabase/bundles/46_subjects_you_can_manage_and_a_month_of_defaulters.sql \
     supabase/migrations/0145*.sql

# --- 47 ----------------------------------------------------------------------
# The dashboard draws what it knows.
#
# A school shown the software liked the logic and found every screen a wall of
# bare numbers. Two new reads feed the charts: fn_dashboard_trends (today's
# register by section, fourteen school days, six billing months split into paid,
# overdue and not yet due, dues by class, the staff room) and
# fn_student_marks_trend (a child's class tests across the session). Both are
# new objects beside the existing ones, so re-pasting is a no-op.
emit supabase/bundles/47_the_dashboard_draws_what_it_knows.sql \
     supabase/migrations/0146*.sql

# --- 48 ----------------------------------------------------------------------
# The screens the office works in all day.
#
# Accounts dated a payment by the server's UTC clock, so a fee taken before
# 05:00 in Karachi landed on the day before, and an expense could be dated next
# month. Nine fee reads answered any teacher's login. The due day could fall
# before the billing day. A test could be locked with children unmarked and
# never reopened. This fixes those and adds the reads the redrawn Attendance,
# Tests, Exams, Fees and Accounts screens draw from. Every changed function
# keeps its signature and every new one is created or replaced, so re-pasting
# is a no-op.
emit supabase/bundles/48_the_screens_the_office_works_in.sql \
     supabase/migrations/0147*.sql

# --- 49 ----------------------------------------------------------------------
# The staff room, the reports and the settings.
#
# Any login could edit its own profile row, including the staff record and the
# family it points at, so a teacher could take over a colleague's classes and a
# parent could read another family's fees. A principal could make themselves
# owner. Every report dated its rows by the UTC clock. A class with children in
# it could be switched off, and a year with no dates could only be "added
# again". This fixes those and adds the reads the redrawn Staff, Reports and
# Settings screens draw from. Every changed function keeps its signature, every
# rewrite checks whether it is already done, so re-pasting is a no-op.
emit supabase/bundles/49_the_staff_room_the_reports_and_the_settings.sql \
     supabase/migrations/0148*.sql

# --- 50 ----------------------------------------------------------------------
# The gate, the phone and the bill.
#
# A teacher could not type the check-in code: it was 32 characters, or a token
# that changed every 30 seconds. Every code now has a six digit PIN, shown under
# the QR on the gate screen. A double scan with no late grace checked somebody
# out at once, a teacher whose day the office corrected could not check out,
# and somebody marked as left could still check in. The register records
# whether a day was scanned or typed from the PIN and updates itself. A school
# over its plan could ask for less room than it has, and a login could write a
# pupil onto the roll directly past the plan. Every changed function keeps its
# signature, the register with the new column is a new function, and every
# table change checks whether it is already done, so re-pasting is a no-op.
emit supabase/bundles/50_the_gate_the_phone_and_the_bill.sql \
     supabase/migrations/0149*.sql

# --- 51 ----------------------------------------------------------------------
# A parent sees the weekly test.
#
# A class teacher marked and locked a weekly test and the office saw it, while
# the parent's Results tab said nothing had been published: the portal had no
# read for a class test at all. This adds one, with the class average and
# highest only where five or more pupils have a mark, and the tests coming up.
# The portal's "who am I" read keeps its signature and gains the birthday, the
# roll number and the class teacher, and lists each child once. Both are
# create-or-replace, so re-pasting is a no-op.
emit supabase/bundles/51_a_parent_sees_the_weekly_test.sql \
     supabase/migrations/0150*.sql

# --- 52 ----------------------------------------------------------------------
# The teacher's own day.
#
# A teacher who only teaches a subject had an empty portal: every teacher
# screen read the class teacher's table. This lists both, gives the home
# screen one read for the day (the register, birthdays, this week's tests and
# the tests to mark), lets a teacher remove an empty test set by mistake, and
# freezes a locked test and a total that marks were saved out of. New
# functions and a trigger that checks whether it exists, so re-pasting is a
# no-op.
emit supabase/bundles/52_the_teachers_own_day.sql \
     supabase/migrations/0151*.sql

# --- 53 ----------------------------------------------------------------------
# A result that holds still.
#
# A blank marks box was saved as a zero and failed the pupil; a section's
# teacher could mark the whole class; nothing ever locked, so a released result
# could change underneath the parent. This clears blanks (and repairs the rows
# already stored), checks every mark against the paper's own sheet and the
# pupil's section, locks a class when its results are released, says when the
# cards are out of date, lets an exam term be corrected, and sends the class
# teacher's remark to the portal. Functions are replaced and triggers dropped
# before they are created, so re-pasting is a no-op.
emit supabase/bundles/53_a_result_that_holds_still.sql \
     supabase/migrations/0152*.sql

# --- 54 ----------------------------------------------------------------------
# What was owed before.
#
# A school moving onto the software brings children who already owe, and
# Rapid entry took only "owed for a month of this year". This takes every
# kind: months up to three years back, an unpaid admission fee, stationery,
# books, uniform and anything with a name of its own, for a new child or one
# already entered. "Already collected this month" now pays this month and not
# the oldest due, a retried save does not admit the class twice, discounts
# leave a typed due as typed, and every screen that showed "opening_balance"
# or "Other charges" names the charge. New columns and functions, replaced
# functions and a guarded constraint, so re-pasting is a no-op.
emit supabase/bundles/54_what_was_owed_before.sql \
     supabase/migrations/0153*.sql

# --- 55 ----------------------------------------------------------------------
# A due entered twice.
#
# 0153 refused a named due for ever once the child had one with the same name
# and amount, so a second picnic or next term's books could not be recorded.
# Only a repeat from an earlier save in the last ten minutes is now taken as a
# retry. One function replaced, so re-pasting is a no-op.
emit supabase/bundles/55_a_due_entered_twice.sql \
     supabase/migrations/0154*.sql

# --- 56 ----------------------------------------------------------------------
# Three plans, and access that runs on what is paid; discount codes that keep
# their word.
#
# Starter (up to 280 pupils, Rs 2,000 a month), Growth (up to 1,000, Rs 4,000)
# and Enterprise (priced with each school). Three months is 10% off, a year is
# two months free. Signup asks how many pupils and the plan follows. Raising an
# invoice no longer opens a school: paying it does, and an invoice unpaid
# fourteen days after it is due locks the school. Plans move only by us, extra
# room ends at the next renewal, and there is no hidden margin. Discount codes
# count billed months, are checked again on every invoice, take seats under a
# lock, give their months back when an invoice is voided, and log every event.
# New tables, columns and functions, replaced functions and guarded triggers
# and constraints, so re-pasting is a no-op.
emit supabase/bundles/56_three_plans_and_paying_first.sql \
     supabase/migrations/0155*.sql \
     supabase/migrations/0156*.sql

# --- 57 ----------------------------------------------------------------------
# The work goes on without the internet.
#
# The app keeps working offline for attendance, marks, fee collection with
# expenses, and admissions, and hands the work in when the connection comes
# back. This is the server half: devices and their seven-day leases, receipt
# numbers given to each device in advance, a log that applies every command
# exactly once, entries that know when they were made so an older one never
# overwrites a newer one, and work done before a school locked still recorded
# after it. The payment and admission functions keep their names and answers
# and now share one core with the offline path. New tables, columns and
# functions, replaced functions and guarded triggers, so re-pasting is a no-op.
emit supabase/bundles/57_the_work_goes_on_without_the_internet.sql \
     supabase/migrations/0157*.sql

# --- 58 ----------------------------------------------------------------------
# The app and the database keep in step, and when the app breaks we hear of it.
#
# fn_server_info tells the app, and the check that runs before every website
# deploy and Android release, which migration this database has reached and
# which app version it still accepts, so neither can ship code the database is
# not ready for. Migrations record themselves in the ledger from here on.
# app_errors keeps what broke in the app (scrubbed of anything personal, counted
# rather than copied, and readable only by the operator). Needs bundle 57 and
# says so if it is missing. New tables and functions, so re-pasting is a no-op.
emit supabase/bundles/58_the_app_and_the_database_keep_in_step.sql \
     supabase/migrations/0158*.sql \
     supabase/migrations/0159*.sql

# --- SHIPPED BUNDLES ARE FROZEN ----------------------------------------------
# This is the check that was missing, and its absence cost a real school fifteen
# migrations.
#
# Bundle 3's glob is 003[3-9]*. When it shipped it matched {0033, 0034}. As
# migrations 0035-0039 were written the SAME glob silently swallowed them, so the
# file a school had already pasted changed underneath them. Re-running it fails on
# 0033's "column family_id already exists", and because a bundle is ONE
# transaction the whole thing rolls back — 0035-0039 never arrive. Bundle 4 then
# cannot apply either, because it needs fee_structures.effective_from from 0035.
#
# The comment above bundle 5 already said "New work goes in a new bundle". A glob
# is not a promise. This manifest is.
MANIFEST=supabase/bundles/MANIFEST
if [ -f "$MANIFEST" ]; then
  fail=0
  while IFS='|' read -r bundle files; do
    [ -z "${bundle:-}" ] && continue
    now=$(grep -oE '^-- [0-9]{4}_[A-Za-z0-9_]+\.sql$' "$bundle" 2>/dev/null \
            | sed 's/^-- //' | tr '\n' ' ' | sed 's/ $//')
    if [ "$now" != "$files" ]; then
      echo "FROZEN BUNDLE CHANGED: $bundle"
      echo "  manifest: $files"
      echo "  now:      $now"
      fail=1
    fi
  done < "$MANIFEST"
  if [ "$fail" = 1 ]; then
    echo
    echo "A bundle a school has already pasted must never change. Put the new"
    echo "migrations in a NEW bundle and add a line to $MANIFEST."
    exit 1
  fi
  echo "  frozen bundles unchanged (per $MANIFEST)"
fi

# --- Every migration must be in exactly one bundle ---------------------------
# Without this, adding 0047 silently produces an install that is one migration
# behind and CI stays green. Compares by FILENAME, which each bundle stamps in
# its own section header.
# `|| true` inside the substitution is load-bearing. This script runs under
# `set -euo pipefail`, and grep exits 1 when it finds nothing — which is exactly
# the condition being detected. Without it, the script died SILENTLY on the
# first uncovered migration: exit 1, no message, the guard reporting nothing at
# all on the one case it exists for. Found by tracing it, not by reading it.
missing=()
for f in supabase/migrations/*.sql; do
  b=$(basename "$f")
  hits=$( { grep -l -F -x -- "-- $b" supabase/bundles/*.sql 2>/dev/null || true; } | wc -l )
  if [ "$hits" -ne 1 ]; then
    missing+=("$b (in $hits bundles, expected 1)")
  fi
done

if [ ${#missing[@]} -gt 0 ]; then
  echo
  echo "MIGRATIONS NOT IN EXACTLY ONE BUNDLE:"
  printf '  %s\n' "${missing[@]}"
  echo
  echo "A school installs from supabase/bundles/. A migration outside every bundle"
  echo "never reaches a real database, and the app calls functions that do not exist."
  echo "Add a glob above to cover it."
  exit 1
fi
echo "  every one of $(ls supabase/migrations/*.sql | wc -l) migrations is in exactly one bundle"

# --- What the app knows about the database it needs --------------------------
# web/src/lib/schemaBundles.ts, generated here so it cannot drift: CI regenerates
# and diffs it with the bundles.
#
# REQUIRED_SCHEMA is the newest migration in this checkout. A build of the app
# is written against every migration beside it, so that is the database it
# needs. The website's production build and the Android release ask the live
# database (fn_server_info, 0158) and refuse to ship while it is behind; the
# running app asks too, and says so instead of failing screen by screen; and the
# operator console names the bundle files to paste, from BUNDLES.
#
# A database can only be told "paste the bundles after the one you have" if
# every bundle holds an unbroken run of migrations, each starting where the one
# before ended. Checked here, so the console's advice cannot quietly go wrong.
SCHEMA_TS=web/src/lib/schemaBundles.ts
required=$(ls supabase/migrations/*.sql | sed -E 's#.*/([0-9]{4})_.*#\1#' | sort -n | tail -1)
rows=()
prev=0
for b in $(ls supabase/bundles/*.sql | awk -F/ '{print $NF}' | sort -n); do
  nums=$(grep -oE '^-- [0-9]{4}_[A-Za-z0-9_]+\.sql$' "supabase/bundles/$b" \
           | sed -E 's/^-- ([0-9]{4}).*/\1/' | sort -n)
  first=$((10#$(echo "$nums" | head -1)))
  last=$((10#$(echo "$nums" | tail -1)))
  count=$(echo "$nums" | wc -l)
  if [ "$first" -ne $((prev + 1)) ] || [ $((last - first + 1)) -ne "$count" ]; then
    echo
    echo "BUNDLE OUT OF SEQUENCE: $b holds $first to $last ($count files) after $prev."
    echo "Each bundle must take the migrations straight after the one before it,"
    echo "or the console cannot tell the operator which bundles a database lacks."
    exit 1
  fi
  rows+=("  ['$b', $first, $last],")
  prev=$last
done
if [ "$prev" -ne $((10#$required)) ]; then
  echo "THE LAST BUNDLE ENDS AT $prev, BUT THE NEWEST MIGRATION IS $required."
  exit 1
fi
{
  echo "// GENERATED by supabase/build-bundles.sh. Do not edit: run that script."
  echo "//"
  echo "// The newest migration this build of the app was written against, and which"
  echo "// bundle file in supabase/bundles/ holds which migrations, in paste order."
  echo "// Read by src/lib/serverInfo.ts, the operator console and"
  echo "// scripts/check-live-schema.mjs (the check before a production build)."
  echo
  echo "export const REQUIRED_SCHEMA = $((10#$required))"
  echo
  echo "/** [bundle file, first migration, last migration], oldest first. */"
  echo "export const BUNDLES: readonly (readonly [string, number, number])[] = ["
  printf '%s\n' "${rows[@]}"
  echo "]"
} > "$SCHEMA_TS"
echo "  $SCHEMA_TS: the app needs migration $((10#$required)), in ${#rows[@]} bundles"
