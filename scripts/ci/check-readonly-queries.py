#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
"""Refuses a reviewed production query file that is not plainly a read.

Every file in queries/prod-readonly/ runs against production through
.github/workflows/prod-readonly-query.yml as the operator read role (alethia_readonly), inside a
READ ONLY transaction the workflow opens and rolls back. The role's privileges are the guarantee: it
reads only the ops_readonly views and can write nowhere. This check is the review aid in front of
that, so a file that could leave the transaction, change the session or reach the shell is refused
before it is ever dispatched:

  * the file name is a lower-case slug ending in .sql (it is the workflow's only input);
  * no psql meta-command (a line starting with a backslash: \\! would run a shell in the container,
    \\c would reconnect, \\set could re-enable autocommit);
  * every statement starts with SELECT or WITH;
  * no statement keyword that writes, changes privileges, controls the transaction or the session,
    or runs code (outside comments and string literals).

Usage: check-readonly-queries.py [DIR]      (default queries/prod-readonly)
       check-readonly-queries.py --self-test
"""

import os
import re
import sys
import tempfile

NAME = re.compile(r"^[a-z0-9][a-z0-9-]{0,62}\.sql$")
FORBIDDEN = {
    "INSERT", "UPDATE", "DELETE", "MERGE", "TRUNCATE", "UPSERT",
    "CREATE", "ALTER", "DROP", "COMMENT", "SECURITY",
    "GRANT", "REVOKE", "OWNER",
    "BEGIN", "START", "COMMIT", "ROLLBACK", "ABORT", "END", "SAVEPOINT", "RELEASE", "PREPARE",
    "SET", "RESET", "DISCARD", "LOCK", "LISTEN", "NOTIFY", "UNLISTEN", "LOAD",
    "COPY", "CALL", "DO", "EXECUTE", "DEALLOCATE",
    "VACUUM", "ANALYZE", "REINDEX", "CLUSTER", "REFRESH", "CHECKPOINT", "IMPORT",
}
FUNCTIONS = re.compile(
    r"\b(pg_read_file|pg_read_binary_file|pg_ls_dir|pg_stat_file|lo_import|lo_export|dblink\w*|"
    r"pg_terminate_backend|pg_cancel_backend|pg_reload_conf|set_config|pg_sleep\w*|nextval|setval)\s*\(",
    re.IGNORECASE,
)


def strip(sql):
    """Removes comments and literals so only SQL tokens are checked."""
    sql = re.sub(r"/\*.*?\*/", " ", sql, flags=re.DOTALL)
    sql = re.sub(r"--[^\n]*", " ", sql)
    sql = re.sub(r"\$([A-Za-z_]*)\$.*?\$\1\$", " '' ", sql, flags=re.DOTALL)
    sql = re.sub(r"'(?:[^']|'')*'", " '' ", sql)
    return sql


def problems(name, text):
    """Returns every reason the file is refused (empty when it is a plain read)."""
    out = []
    if not NAME.match(name):
        out.append(f"{name}: the name must be a lower-case slug ending in .sql")
    for n, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("\\"):
            out.append(f"{name}:{n}: psql meta-commands are not allowed")
    body = strip(text)
    if '"' in body:
        out.append(f"{name}: quoted identifiers are not allowed (they can hide a keyword)")
    statements = [s.strip() for s in body.split(";") if s.strip()]
    if not statements:
        out.append(f"{name}: no statement")
    for s in statements:
        first = s.split()[0].upper()
        if first not in ("SELECT", "WITH"):
            out.append(f"{name}: a statement starts with {first}; only SELECT and WITH run here")
        for word in re.findall(r"[A-Za-z_]+", s):
            if word.upper() in FORBIDDEN:
                out.append(f"{name}: '{word}' is not allowed in a read-only query")
        m = FUNCTIONS.search(s)
        if m:
            out.append(f"{name}: {m.group(1)}() is not allowed in a read-only query")
    return out


def check_dir(path):
    """Checks every file in `path`; returns the number of problems."""
    files = sorted(os.listdir(path))
    found = []
    for f in files:
        full = os.path.join(path, f)
        if not os.path.isfile(full):
            continue
        with open(full, encoding="utf-8") as fh:
            found += problems(f, fh.read())
    if not any(f.endswith(".sql") for f in files):
        found.append(f"{path}: no query files")
    for p in found:
        print(f"::error::{p}")
    if not found:
        print(f"✓ {len(files)} reviewed read-only query file(s) in {path}")
    return len(found)


def self_test():
    """Each case must be refused, or accepted, exactly as stated; the exit code is the verdict."""
    cases = [
        ("ok.sql", "SELECT 1;\n-- DELETE in a comment\nWITH a AS (SELECT 'drop') SELECT * FROM a;", True),
        ("ok-two.sql", "select org_id from ops_readonly.organizations where slug = 'set';", True),
        ("bad.sql", "DELETE FROM x;", False),
        ("bad.sql", "SELECT 1; COMMIT; DELETE FROM x;", False),
        ("bad.sql", "\\! id\nSELECT 1;", False),
        ("bad.sql", "SELECT 1;\nSET ROLE postgres;", False),
        ("bad.sql", "WITH d AS (DELETE FROM x RETURNING 1) SELECT * FROM d;", False),
        ("bad.sql", "SELECT pg_read_file('/etc/passwd');", False),
        ("bad.sql", 'SELECT * FROM "x"; ', False),
        ("Bad Name.sql", "SELECT 1;", False),
        ("empty.sql", "-- nothing", False),
        ("bad.sql", "SELECT $$x$$; DO $$ BEGIN END $$;", False),
    ]
    fails = 0
    for name, text, ok in cases:
        got = not problems(name, text)
        if got != ok:
            fails += 1
            print(f"FAIL: {name} {text!r} → accepted={got}, want {ok}")
    with tempfile.TemporaryDirectory() as d:
        if check_dir(d) == 0:
            fails += 1
            print("FAIL: an empty directory passed")
    if fails:
        print(f"check-readonly-queries self-test: {fails} failure(s)")
        return 1
    print(f"✓ check-readonly-queries self-test: {len(cases) + 1} cases behave")
    return 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(self_test())
    sys.exit(1 if check_dir(sys.argv[1] if len(sys.argv) > 1 else "queries/prod-readonly") else 0)
