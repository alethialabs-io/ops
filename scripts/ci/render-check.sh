#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Does the hosted stack RENDER: this repo's overlays over the public base compose at <public-sha>?
#
#   render-check.sh [<public-sha>]     default: the pinned commit in UPSTREAM.md
#
# Run by CI on every PR, with no secrets: every variable the compose files reference is set to a
# placeholder, so this proves the files fit together (the `!override`/`!reset` tags, the service
# names the overlays patch, the profiles), not that any vault holds anything. The design's drift
# check (#7971 P7) runs the same thing against the NEXT public sha before it deploys.
set -euo pipefail
here="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC2016 # the backticks are literal Markdown, not a command substitution
sha="${1:-$(sed -n 's/^- \*\*sha:\*\* `\([0-9a-f]\{40\}\)`$/\1/p' "$here/UPSTREAM.md")}"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::no 40-hex sha given and none found in UPSTREAM.md" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
bash "$here/scripts/ci/build-bundle.sh" "$sha" "$tmp/bundle" >/dev/null

cd "$tmp/bundle"
files=(docker-compose.yml deploy/prod/docker-compose.prod.yml deploy/prod/docker-compose.tunnel.yml)
# Every ${NAME…} the files reference, set to a placeholder. Tags get a hex placeholder because the
# deploy refuses anything else for them; ports a number, because compose validates them.
grep -ohE '\$\{[A-Z_][A-Z0-9_]*' "${files[@]}" | cut -c3- | LC_ALL=C sort -u | while read -r v; do
	case "$v" in
		# Left unset, so the render exercises the default the deploy uses when nothing pins the console
		# (the public console at ALETHIA_IMAGE_TAG). A pinned digest is hosted-image.sh's to check.
		ALETHIA_CONSOLE_IMAGE) ;;
		*IMAGE_TAG) echo "$v=$sha" ;;
		*_PORT) echo "$v=1" ;;
		*) echo "$v=placeholder" ;;
	esac
done > .env
echo "COMPOSE_PROFILES=admin" >> .env
n="$(wc -l < .env | tr -d ' ')"

docker compose -f "${files[0]}" -f "${files[1]}" -f "${files[2]}" config -q
services="$(docker compose -f "${files[0]}" -f "${files[1]}" -f "${files[2]}" config --services | LC_ALL=C sort | tr '\n' ' ')"
echo "✓ the hosted stack renders at $sha ($n variables set to placeholders)"
echo "  services: $services"
# The services production must run. A rename upstream that drops one is a red here, not a silent
# hole in production.
for want in app migrate postgres seaweedfs caddy cloudflared docs blog marketing admin runner; do
	case " $services " in
		*" $want "*) ;;
		*) echo "::error::service '$want' is missing from the rendered hosted stack at $sha"; exit 1 ;;
	esac
done
echo "✓ every production service is present"
