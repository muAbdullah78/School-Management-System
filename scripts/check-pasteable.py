#!/usr/bin/env python3
# =============================================================================
# The files a vendor pastes into the Supabase SQL editor must survive being
# pasted into the Supabase SQL editor.
#
# WHAT HAPPENED
#
# The vendor ran supabase/verify.sql, which is the file whose entire job is to
# be pasted into that editor, and got:
#
#     Error: Failed to run sql query: ERROR: 42P01: relation "the" does not exist
#
# There is no table called "the". Line 689 read:
#
#     -- decision now lives; the NEGATIVE one must hold in both,
#
# Something between the clipboard and the server cut the file at that
# semicolon, and handed Postgres a statement beginning "the NEGATIVE one must
# hold in both," — so Postgres did what it is asked and looked for a relation
# called "the".
#
# WHAT THIS CHECKS, AND WHAT IT DELIBERATELY DOES NOT
#
# A semicolon inside a `--` comment, at the top level of the file (not inside a
# $$ ... $$ body). Those are the ones that end a statement in a client that
# splits on semicolons without tracking comments, and they are free to remove
# because a comment changes nothing.
#
# NOT semicolons inside string literals, and that is a correction rather than an
# omission. The first attempt at this rewrote those too and turned a passing
# verify row into a FAIL, because some of those strings are not prose: verify.sql
# matches function bodies with patterns like `prosrc ~ '... ;'`, and a semicolon
# inside one of those is load bearing.
#
# NOT the bundles either. Every bundle has shipped and been pasted successfully,
# including ones carrying fifty of these inside function bodies, so the evidence
# is that the editor copes with them there. They are also generated from the
# migrations, and rewriting a RAISE message to satisfy a guard would change a
# sentence a school reads and break the tests that match on it. If a bundle ever
# does fail this way, the fix belongs in that bundle's migration, not here.
#
# THE SAME ERROR CAME BACK, AND THE CAUSE WAS NOT THE SEMICOLON
#
# In December the vendor pasted supabase/repair/detect.sql and got, word for
# word, the same error. detect.sql had no semicolon in any comment: the check
# below had kept it clean. The real mechanism is in the Supabase editor's own
# source (supabase/supabase, apps/studio/lib/sql-event-parser.ts and
# SQLEditor.utils.ts):
#
#   1. Before running a script, the editor looks for tables it creates without
#      Row Level Security. It does this with regular expressions, one of which
#      is  SELECT\s+.*?\s+INTO\s+(\w+)  applied to each whole statement.
#   2. detect.sql is one long SELECT, and a label in it read "the register is
#      not copied into the audit log". From the first SELECT to "into the",
#      the editor saw a new table called "the".
#   3. It then shows "Potential issue detected: This query creates a table
#      without enabling Row Level Security" with three buttons. "Run and
#      enable RLS" APPENDS  ALTER TABLE the ENABLE ROW LEVEL SECURITY;  to our
#      file, Postgres rightly says relation "the" does not exist, and the
#      whole paste rolls back.
#
# verify.sql had three of these ("into the", "into a", "into one") and that is
# almost certainly what the September report was too. The semicolon check is
# kept because it costs nothing, but it was never the cause.
#
# So the second check below runs a faithful copy of that editor logic over
# every file a person is told to paste, and fails if the editor would append an
# ALTER TABLE for a table the file does not really create. Appending one for a
# table the file DOES create is harmless (the table exists by then, and every
# table in this schema has RLS by the end of the install), so that is allowed.
#
# Usage:  python3 scripts/check-pasteable.py
# =============================================================================
import glob
import re
import sys

# The three files a human is told to paste by hand. Bundles are excluded above,
# with the reason.
FILES = [
    'supabase/verify.sql',
    'supabase/repair/detect.sql',
    'supabase/reset.sql',
]

# Everything a person is told to paste into the Supabase SQL editor: the three
# above, every bundle, every migration (detect.sql names one to run when it is
# missing), the repair and diagnostic files, and the demo-school seed.
PASTED_GLOBS = [
    'supabase/verify.sql',
    'supabase/reset.sql',
    'supabase/repair/*.sql',
    'supabase/bundles/*.sql',
    'supabase/migrations/*.sql',
    'supabase/sim/paste/*.sql',
]


def offenders(path):
    """Semicolons in a top-level `--` comment, with their line numbers."""
    try:
        raw = open(path, encoding='utf-8').read()
    except OSError as e:
        return None, f'{path}: {e}'
    hits = []
    i, n, line = 0, len(raw), 1
    state, dollar = 'code', None
    while i < n:
        c = raw[i]
        if c == '\n':
            line += 1
        if state == 'dollar':
            if raw.startswith(dollar, i):
                i += len(dollar)
                state, dollar = 'code', None
                continue
            i += 1
            continue
        if state == 'comment':
            if c == '\n':
                state = 'code'
            elif c == ';':
                hits.append((line, raw[max(0, i - 46):i + 46].replace('\n', ' ').strip()))
            i += 1
            continue
        if state == 'string':
            if c == "'":
                if raw[i + 1:i + 2] == "'":
                    i += 2
                    continue
                state = 'code'
            i += 1
            continue
        m = re.match(r'\$[A-Za-z_]*\$', raw[i:])
        if m:
            dollar = m.group(0)
            state = 'dollar'
            i += len(dollar)
            continue
        if raw.startswith('--', i):
            state = 'comment'
            i += 2
            continue
        if c == "'":
            state = 'string'
            i += 1
            continue
        i += 1
    return hits, None


# --- A copy of the Supabase editor's RLS helper ------------------------------
# Ported line for line from supabase/supabase apps/studio/lib/sql-event-parser.ts
# (getTableEvents) and SQLEditor.utils.ts (getCreateTablesMissingRLS). re.ASCII
# because JavaScript's \w is ASCII-only, and the flags follow the JS ones.
_ID = r'(?:"(?:[^"]|"")+"|`(?:[^`]|``)+`|[\w]+)'
_SCHEMA = r'(?P<schema>(?:"[^"]+"|[\w]+)\.)?'
_F = re.I | re.ASCII
_CREATED = [
    re.compile(r'CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?' + _SCHEMA + r'(?P<table>' + _ID + r')', _F),
    re.compile(r'CREATE\s+TEMP(?:ORARY)?\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?' + _SCHEMA + r'(?P<table>' + _ID + r')', _F),
    re.compile(r'CREATE\s+UNLOGGED\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?' + _SCHEMA + r'(?P<table>' + _ID + r')', _F),
    re.compile(r'SELECT\s+.*?\s+INTO\s+' + _SCHEMA + r'(?P<table>' + _ID + r')', _F | re.S),
    re.compile(r'CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?' + _SCHEMA + r'(?P<table>' + _ID + r')\s+AS\s+SELECT', _F),
]
_DATA = [
    re.compile(r'INSERT\s+INTO\s+' + _SCHEMA + r'(?P<table>' + _ID + r')', _F),
    re.compile(r'COPY\s+' + _SCHEMA + r'(?P<table>' + _ID + r')\s+FROM', _F),
]
_RLS = [
    re.compile(r'ALTER\s+TABLE\s+(?:IF\s+EXISTS\s+)?(?:ONLY\s+)?' + _SCHEMA + r'(?P<table>' + _ID + r').*?ENABLE\s+ROW\s+LEVEL\s+SECURITY', _F),
    re.compile(r'ALTER\s+TABLE\s+(?:IF\s+EXISTS\s+)?(?:ONLY\s+)?' + _SCHEMA + r'(?P<table>' + _ID + r').*?ENABLE\s+RLS', _F),
]
_DETECTORS = [('created', _CREATED), ('data', _DATA), ('rls', _RLS)]
_TOKENS = re.compile(r"'([^']|'')*'|\"([^\"]|\"\")*\"|\$[a-zA-Z0-9_]*\$[\s\S]*?\$[a-zA-Z0-9_]*\$|;|[^'\"$;]+")


def _clean(identifier):
    if identifier is None:
        return None
    return re.sub(r'\.$', '', re.sub(r'["`\']', '', identifier))


def studio_appends(sql):
    """The tables the editor would append `ALTER TABLE ... ENABLE ROW LEVEL
    SECURITY` for, with the text it misread, as [(schema, table, snippet)]."""
    sql = re.sub(r'(\$[a-zA-Z0-9_]*\$)[\s\S]*?\1', r'\1\1', sql)
    sql = re.sub(r'--.*?$', '', sql, flags=re.M)
    sql = re.sub(r'/\*[\s\S]*?\*/', '', sql)
    statements, current = [], ''
    for m in _TOKENS.finditer(sql):
        t = m.group(0)
        if t == ';':
            if current.strip():
                statements.append(current.strip())
            current = ''
        else:
            current += t
    if current.strip():
        statements.append(current.strip())
    events, seen = [], set()
    for stmt in statements:
        for kind, patterns in _DETECTORS:
            hit = next((m for m in (p.search(stmt) for p in patterns) if m), None)
            if hit:
                break
        else:
            continue
        e = (kind, _clean(hit.group('schema')), _clean(hit.group('table')))
        if e in seen:
            continue
        seen.add(e)
        events.append((e, ' '.join(hit.group(0).split())[-90:]))
    rls = {(s or '', t) for (k, s, t), _ in events if k == 'rls' and t}
    return [(s, t, snip) for (k, s, t), snip in events
            if k == 'created' and t and (s or '', t) not in rls]


def code_only(raw):
    """The file with comments, string literals and dollar-quoted bodies blanked:
    what Postgres executes at the top level, which is where a CREATE TABLE has
    to be for the table to exist when the editor's appended line runs."""
    out, i, n = [], 0, len(raw)
    while i < n:
        if raw.startswith('--', i):
            j = raw.find('\n', i)
            i = n if j < 0 else j
            continue
        if raw.startswith('/*', i):
            j = raw.find('*/', i + 2)
            i = n if j < 0 else j + 2
            out.append(' ')
            continue
        c = raw[i]
        if c == "'":
            j = i + 1
            while j < n:
                if raw[j] == "'":
                    if raw[j + 1:j + 2] == "'":
                        j += 2
                        continue
                    break
                j += 1
            out.append("''")
            i = j + 1
            continue
        m = re.match(r'\$[A-Za-z_][A-Za-z0-9_]*\$|\$\$', raw[i:])
        if m:
            tag = m.group(0)
            j = raw.find(tag, i + len(tag))
            i = n if j < 0 else j + len(tag)
            out.append(' $$ ')
            continue
        out.append(c)
        i += 1
    return ''.join(out)


def false_rls_appends(path):
    """Tables the editor would append an ALTER TABLE for that the file never
    really creates (or creates and then drops), so the paste would fail."""
    raw = open(path, encoding='utf-8').read()
    code = code_only(raw)
    bad = []
    for schema, table, snippet in studio_appends(raw):
        name = (r'(?:"?' + re.escape(schema) + r'"?\.)?' if schema else r'(?:\w+\.)?') \
            + r'"?' + re.escape(table) + r'"?(?![\w"])'
        created = re.search(r'\bcreate\s+(?:(?:global|local)\s+)?(?:temp(?:orary)?\s+|unlogged\s+)?'
                            r'table\s+(?:if\s+not\s+exists\s+)?' + name + r'[^;]*', code, re.I)
        dropped = created and re.search(r'\bdrop\s+table\s+(?:if\s+exists\s+)?' + name,
                                        code[created.end():], re.I)
        on_commit = created and re.search(r'on\s+commit\s+drop', created.group(0), re.I) \
            and re.search(r'^\s*(?:commit|end)\s*;', code[created.end():], re.I | re.M)
        if not created or dropped or on_commit:
            bad.append((f'{schema + "." if schema else ""}{table}', snippet))
    return bad


def pasted_files():
    seen = []
    for pattern in PASTED_GLOBS:
        for path in sorted(glob.glob(pattern)):
            if path not in seen:
                seen.append(path)
    return seen


def rls_helper_check():
    files = pasted_files()
    if len(files) < 150:
        print(f'FAIL: found only {len(files)} pasted files; expected the bundles, the '
              'migrations and the seed. Is the script running from the repository root?')
        return 1
    bad = 0
    for path in files:
        for table, snippet in false_rls_appends(path):
            bad += 1
            print(f'{path}: the Supabase editor would append '
                  f'"ALTER TABLE {table} ENABLE ROW LEVEL SECURITY"')
            print(f'    because it read: ...{snippet}')
    if bad:
        print()
        print('The Supabase SQL editor scans a script for CREATE TABLE and SELECT ... INTO')
        print('with regular expressions that also read the inside of string literals. When')
        print('it thinks a table is created without RLS it offers "Run and enable RLS", which')
        print('appends the ALTER TABLE above, and the paste fails with')
        print('    ERROR: 42P01: relation "<name>" does not exist')
        print('and rolls back. Reword the text it misread: "copied to the audit log" rather')
        print('than "copied into the audit log". See the header of this file.')
        return 1
    print(f'check-pasteable: ok ({len(files)} pasted file(s), none would make the '
          'Supabase editor append an ALTER TABLE for a table it does not create)')
    return 0


def main():
    bad = 0
    for path in FILES:
        hits, err = offenders(path)
        if err:
            print('FAIL:', err)
            return 1
        if hits:
            bad += len(hits)
            print(f'{path}: {len(hits)} semicolon(s) inside a comment')
            for line, ctx in hits[:6]:
                print(f'    line {line}: ...{ctx}...')
            if len(hits) > 6:
                print(f'    ... and {len(hits) - 6} more')
    if bad:
        print()
        print('A semicolon inside a comment ends the statement in any client that')
        print('splits on semicolons without tracking comments, and the text after it')
        print('is then parsed as SQL. Use a comma. Not a full stop with a capital:')
        print('that turned "supabase/tests/orphan_data.sql" into "Supabase/tests/..."')
        print('inside a comment telling somebody which file to open.')
        return 1
    print(f'check-pasteable: ok ({len(FILES)} hand-pasted file(s), no semicolon '
          'inside a comment)')
    return rls_helper_check()


if __name__ == '__main__':
    sys.exit(main())
