#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Runs ONE reviewed query file against production, as the operator read role, and leaves the result
# ENCRYPTED for the operator. Called by .github/workflows/prod-readonly-query.yml; never by hand.
#
#   QUERY_NAME   the file's slug: queries/prod-readonly/<QUERY_NAME>.sql (checked out at main)
#   OUT_DIR      a 0700 working directory; the encrypted result is written to $OUT_DIR/result.csv.age
#   AGE_RECIPIENT  the operator's age public key (repository variable PROD_READONLY_QUERY_AGE_RECIPIENT)
#   ASM_SECRET_ID, ASM_REGION, PROD_BOX_SSH_HOST_KEY, DEPLOY_SSH_TRANSPORT  as for deploy-dry-run.yml
#
# What it guarantees, layer by layer:
#   * only a checked-in file runs, and it passed scripts/ci/check-readonly-queries.py here too;
#   * it runs as alethia_readonly (alethialabs: lib/db/programmables.sql), which reads only the
#     ops_readonly views and can write nowhere — the guarantee;
#   * inside BEGIN … READ ONLY with a statement and lock timeout, rolled back at the end;
#   * psql reads the SQL from stdin with ON_ERROR_STOP; the role's password stays on the box (read
#     from the box's .env there, handed to psql through the environment, never an argument);
#   * the result never touches a log or an unencrypted artifact: it is encrypted to AGE_RECIPIENT on
#     the runner and the plaintext is deleted. This repository is public, so its logs and artifacts
#     are readable by anyone; only row and byte counts are printed.
#
# Never run this under `set -x`.
set -euo pipefail

: "${QUERY_NAME:?QUERY_NAME is not set}"
: "${OUT_DIR:?OUT_DIR is not set}"
: "${AGE_RECIPIENT:?AGE_RECIPIENT is not set (repository variable PROD_READONLY_QUERY_AGE_RECIPIENT)}"
: "${ASM_SECRET_ID:?ASM_SECRET_ID is not set}"
: "${ASM_REGION:?ASM_REGION is not set}"

[[ "$QUERY_NAME" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || { echo "::error::query must be a lower-case slug"; exit 1; }
[[ "$AGE_RECIPIENT" =~ ^age1[0-9a-z]{58}$ ]] || { echo "::error::PROD_READONLY_QUERY_AGE_RECIPIENT is not an age public key"; exit 1; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
file="$here/queries/prod-readonly/$QUERY_NAME.sql"
[ -f "$file" ] || { echo "::error::no reviewed query queries/prod-readonly/$QUERY_NAME.sql at this ref"; exit 1; }
python3 "$here/scripts/ci/check-readonly-queries.py" "$here/queries/prod-readonly"
command -v age >/dev/null || { echo "::error::age is not installed"; exit 1; }

mkdir -p "$OUT_DIR" && chmod 700 "$OUT_DIR"

# The route to the box, and nothing else from the vault: the host, the deploy key and the tunnel.
json="$(aws secretsmanager get-secret-value --secret-id "$ASM_SECRET_ID" --region "$ASM_REGION" --query SecretString --output text)"
val() { printf '%s' "$json" | jq -r --arg k "$1" '.[$k] // ""'; }
host="$(val DEPLOY_HOST)"
[ -n "$host" ] || { echo "::error::DEPLOY_HOST is not in the vault"; exit 1; }
mkdir -p ~/.ssh && chmod 700 ~/.ssh
( umask 077; val DEPLOY_SSH_PRIVATE_KEY > ~/.ssh/deploy_key )
[ -s ~/.ssh/deploy_key ] || { echo "::error::DEPLOY_SSH_PRIVATE_KEY is not in the vault"; exit 1; }
printf '%s\n' "$host" > "$OUT_DIR/box-host"
printf '%s\n' "$(val DEPLOY_SSH_TUNNEL_HOST)" > "$OUT_DIR/box-tunnel-host"
( umask 077; printf '%s\n%s\n' "$(val DEPLOY_SSH_ACCESS_CLIENT_ID)" "$(val DEPLOY_SSH_ACCESS_CLIENT_SECRET)" > "$OUT_DIR/box-tunnel-token" )
unset json

# shellcheck source=scripts/ci/lib-box.sh
. "$here/scripts/ci/lib-box.sh"
box_init "$OUT_DIR"

# The SQL psql receives: the reviewed file, inside a read-only transaction that is rolled back.
{
	printf '%s\n' "BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;"
	printf '%s\n' "SET LOCAL statement_timeout = '60s';"
	printf '%s\n' "SET LOCAL lock_timeout = '5s';"
	cat "$file"
	printf '\n%s\n' "ROLLBACK;"
} > "$OUT_DIR/query.sql"

# On the box: the live stack's postgres container, the read role's password from the box's own .env
# (exported, so `docker exec -e PGPASSWORD` takes it from the environment, not from an argument),
# and psql over TCP so the password is actually checked (scram), never the socket's trust rule.
# shellcheck disable=SC2016 # expanded on the box, on purpose
remote='set -euo pipefail
# The live stack is the one running postgres: /opt/alethia (the public deploy) today, /opt/alethia-hosted
# once ops deploys. Its compose working directory holds the .env the deploy wrote.
cid="$(docker ps -q --filter label=com.docker.compose.service=postgres)"
[ "$(printf "%s\n" "$cid" | grep -c .)" = 1 ] || { echo "expected exactly one running postgres container" >&2; exit 3; }
dir="$(docker inspect -f "{{ index .Config.Labels \"com.docker.compose.project.working_dir\" }}" "$cid")"
case "$dir" in /opt/alethia | /opt/alethia-hosted) ;; *) echo "postgres is not the production stack" >&2; exit 3 ;; esac
pw="$(grep -m1 "^ALETHIA_READONLY_DB_PASSWORD=" "$dir/.env" | cut -d= -f2- || true)"
[ -n "$pw" ] || { echo "the operator read role has no password on this box yet (deploy the release that adds it)" >&2; exit 3; }
db="$(grep -m1 "^ALETHIA_DB_NAME=" "$dir/.env" | cut -d= -f2- || true)"
export PGPASSWORD="$pw"
exec docker exec -i -e PGPASSWORD "$cid" psql -h 127.0.0.1 -U alethia_readonly -d "${db:-alethia}" -X -q -v ON_ERROR_STOP=1 --csv -f -'

( umask 077; box "bash -c $(printf '%q' "$remote")" < "$OUT_DIR/query.sql" > "$OUT_DIR/result.csv" )

lines="$(wc -l < "$OUT_DIR/result.csv" | tr -d ' ')"
bytes="$(wc -c < "$OUT_DIR/result.csv" | tr -d ' ')"
age -r "$AGE_RECIPIENT" -o "$OUT_DIR/result.csv.age" "$OUT_DIR/result.csv"
rm -f "$OUT_DIR/result.csv" "$OUT_DIR/query.sql"
echo "✓ $QUERY_NAME: $lines line(s), $bytes byte(s) of CSV, encrypted to the operator's key"
