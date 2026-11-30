#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Does every image the deploy will pull exist at <public-sha>? Answered before anything touches the box.
#
#   check-images.sh <public-sha> [<assembled-env>]
#
# Ops builds nothing: the public repo's publish job builds or retags every `:<sha>` (design §2(a),
# "A release, step by step"). If one is missing, `compose pull` would fail on the box half-way, so
# refuse here. Read anonymously; these images are public. admin is alethialabs-io/web's (private)
# image and is not checked here. marketing and blog are checked when the assembled .env (second
# argument; only those two tag lines are read) still runs them at <sha>, and skipped once web's
# deploy has taken them over.
set -euo pipefail
sha="${1:?usage: check-images.sh <public-sha>}"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::the public sha must be 40 hex characters" >&2; exit 1; }

# The images deploy/prod/docker-compose.prod.yml pins to ALETHIA_IMAGE_TAG.
IMAGES=(console console-migrate docs runner)
if [ -n "${2:-}" ]; then
	for pair in marketing:ALETHIA_MARKETING_IMAGE_TAG blog:ALETHIA_BLOG_IMAGE_TAG; do
		tag="$(sed -n "s/^${pair#*:}=//p" "$2" | tail -n1)"
		if [ "$tag" = "$sha" ]; then IMAGES+=("${pair%%:*}"); else echo "- ${pair%%:*}: web's tag, not checked here"; fi
	done
fi
missing=0
for img in "${IMAGES[@]}"; do
	ref="ghcr.io/alethialabs-io/${img}:${sha}"
	if docker buildx imagetools inspect "$ref" >/dev/null 2>&1; then
		echo "✓ $ref"
	else
		echo "::error::$ref does not exist (or is not readable). The public publish job has not built or retagged it."
		missing=$((missing + 1))
	fi
done
[ "$missing" -eq 0 ] || exit 1
