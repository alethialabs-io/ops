#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Assemble the hosted bundle on the runner: everything /opt/alethia-hosted holds except `.env`.
#
#   build-bundle.sh <public-sha> <bundle-dir>
#
# The box stops being a git clone of the public repo (#7971, design §2(a)). What it runs is:
#
#   docker-compose.yml          the PUBLIC base compose file, fetched at <public-sha>, the same commit
#                               the images were built at, so base and images never skew
#   deploy/prod/…               THIS repo's overlays, Caddyfiles and backup scripts
#
# The paths keep the public layout on purpose: the overlays mount `./deploy/prod/Caddyfile.tunnel`
# relative to the project directory (the first -f file's), and the backup units run
# /opt/alethia-hosted/deploy/prod/backup/backup.sh. The compose project is `name: alethia`, so the
# volumes stay `alethia_*` whichever directory runs `up`.
#
# Fetched anonymously from raw.githubusercontent.com: the public repo needs no token, and a 40-hex
# commit is immutable, so the content is what that commit holds.
set -euo pipefail

sha="${1:?usage: build-bundle.sh <public-sha> <bundle-dir>}"
out="${2:?usage: build-bundle.sh <public-sha> <bundle-dir>}"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::the public sha must be 40 hex characters" >&2; exit 1; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PUBLIC_REPO="${PUBLIC_REPO:-alethialabs-io/alethialabs}"

rm -rf "$out"
mkdir -p "$out/deploy/prod/backup/ops"
chmod 700 "$out"

curl -fsSL --retry 3 --max-time 60 \
	"https://raw.githubusercontent.com/${PUBLIC_REPO}/${sha}/docker-compose.yml" -o "$out/docker-compose.yml"
grep -q '^name: alethia$' "$out/docker-compose.yml" || {
	echo "::error::the public docker-compose.yml at $sha does not declare 'name: alethia'; the volumes would not be production's. Refusing." >&2
	exit 1
}

for f in docker-compose.prod.yml docker-compose.tunnel.yml Caddyfile Caddyfile.tunnel; do
	cp "$here/deploy/prod/$f" "$out/deploy/prod/$f"
done
cp "$here"/deploy/prod/backup/*.sh "$here"/deploy/prod/backup/*.service "$here"/deploy/prod/backup/*.timer \
	"$out/deploy/prod/backup/"
cp "$here"/deploy/prod/backup/ops/*.sh "$out/deploy/prod/backup/ops/"

# What was bundled, for the log and for the box (no value of any kind is in here).
{
	echo "public_sha=$sha"
	echo "ops_sha=${GITHUB_SHA:-local}"
	echo "built_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$out/BUNDLE"
echo "bundle for $sha:"
(cd "$out" && find . -type f | LC_ALL=C sort | sed 's/^/  /')
