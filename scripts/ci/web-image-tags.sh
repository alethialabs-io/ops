#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Apply alethialabs-io/web's image tags to an assembled .env, ON THE RUNNER.
#
#   web-image-tags.sh <env-file> <tags-dir>
#   web-image-tags.sh --self-test
#
# <tags-dir> holds copies of the box's admin.image.env, marketing.image.env and blog.image.env (each
# is one line `<KEY>=<sha>` written by web's deploy; they hold tags, not secrets). The contract is
# the public deploy's (deploy-console-assemble-env.sh, the REMOTE block), moved off the box so the
# deploy and the dry run apply it with the same code:
#
#   admin.image.env      REQUIRED. .env starts the `admin` profile, and without a tag compose would
#                        pull `admin:unset` and fail half-way through `up`.
#   marketing.image.env  optional; absent means the deploy's own tag stands (logged).
#   blog.image.env       optional; the same.
#
# Any file that is not exactly one line `<KEY>=<7..40 hex>` refuses, so a file can set its one tag
# and nothing else.
set -euo pipefail

# Replace KEY in $1 with the line from $2/$3, under the contract above. $4 = required|optional.
apply_one() {
	local env="$1" dir="$2" svc="$3" key="$4" need="$5" file line
	file="$dir/$svc.image.env"
	if [ ! -f "$file" ]; then
		if [ "$need" = required ]; then
			echo "::error::$svc.image.env is missing, so $svc has no image tag. Run the \"Deploy admin\" workflow in alethialabs-io/web (it writes the file), then re-run." >&2
			return 1
		fi
		echo "$svc image tag: no $svc.image.env, the deploy's own tag stands"
		return 0
	fi
	line="$(grep -E "^${key}=[0-9a-f]{7,40}\$" "$file" || true)"
	if [ "$(grep -cv '^[[:space:]]*$' "$file")" != 1 ] || [ -z "$line" ]; then
		echo "::error::$svc.image.env must hold exactly one line ${key}=<sha>; refusing" >&2
		return 1
	fi
	{ grep -v "^${key}=" "$env" || true; echo "$line"; } > "$env.tmp" || return 1
	mv -f "$env.tmp" "$env" || return 1
	echo "$svc image tag from $svc.image.env: ${line#*=}"
}

apply_all() {
	local env="$1" dir="$2"
	# Chained with &&, not left to `set -e`: errexit is OFF inside a function called from an `||`
	# (the self-test's), and a refusal must stop the chain however this is called.
	( umask 077
	  apply_one "$env" "$dir" admin ALETHIA_ADMIN_IMAGE_TAG required &&
	  apply_one "$env" "$dir" marketing ALETHIA_MARKETING_IMAGE_TAG optional &&
	  apply_one "$env" "$dir" blog ALETHIA_BLOG_IMAGE_TAG optional )
}

self_test() {
	local fails=0 rc
	tmp="$(mktemp -d)"
	trap 'rm -rf "$tmp"' EXIT
	local A=0123456789abcdef0123456789abcdef01234567 W=abcdef0
	base() { printf 'X=1\nALETHIA_IMAGE_TAG=%s\nALETHIA_MARKETING_IMAGE_TAG=%s\nALETHIA_BLOG_IMAGE_TAG=%s\n' "$A" "$A" "$A" > "$tmp/env"; rm -rf "$tmp/t"; mkdir -p "$tmp/t"; }
	expect() { # name expected-rc
		rc=0; apply_all "$tmp/env" "$tmp/t" >/dev/null 2>&1 || rc=$?
		[ "$rc" -eq 0 ] || rc=1
		if [ "$rc" -ne "$2" ]; then echo "FAIL  $1 (rc=$rc)"; fails=$((fails + 1)); else echo "ok    $1"; fi
	}
	has() { # name line
		if grep -qxF "$2" "$tmp/env"; then echo "ok    $1"; else echo "FAIL  $1"; fails=$((fails + 1)); fi
	}
	base; expect "no admin.image.env refuses" 1
	base; echo "ALETHIA_ADMIN_IMAGE_TAG=$W" > "$tmp/t/admin.image.env"; expect "admin only passes" 0
	has "...and the admin tag is in .env" "ALETHIA_ADMIN_IMAGE_TAG=$W"
	has "...and marketing keeps the deploy's own tag" "ALETHIA_MARKETING_IMAGE_TAG=$A"
	base; echo "ALETHIA_ADMIN_IMAGE_TAG=$W" > "$tmp/t/admin.image.env"; echo "ALETHIA_MARKETING_IMAGE_TAG=$W" > "$tmp/t/marketing.image.env"; expect "marketing file overrides" 0
	has "...with web's tag" "ALETHIA_MARKETING_IMAGE_TAG=$W"
	if [ "$(grep -c '^ALETHIA_MARKETING_IMAGE_TAG=' "$tmp/env")" = 1 ]; then echo "ok    ...exactly once"; else echo "FAIL  ...exactly once"; fails=$((fails + 1)); fi
	base; printf 'ALETHIA_ADMIN_IMAGE_TAG=%s\nEVIL=1\n' "$W" > "$tmp/t/admin.image.env"; expect "a second line refuses" 1
	base; echo "ALETHIA_ADMIN_IMAGE_TAG=latest" > "$tmp/t/admin.image.env"; expect "a non-hex tag refuses" 1
	base; echo "ALETHIA_IMAGE_TAG=$W" > "$tmp/t/admin.image.env"; expect "the wrong key refuses" 1
	base; echo "ALETHIA_ADMIN_IMAGE_TAG=$W" > "$tmp/t/admin.image.env"; echo "ALETHIA_BLOG_IMAGE_TAG=$W;rm" > "$tmp/t/blog.image.env"; expect "a malformed optional file refuses" 1
	if [ "$fails" -gt 0 ]; then echo "web-image-tags self-test: $fails case(s) failed"; exit 1; fi
	echo "web-image-tags self-test: all cases passed"
}

if [ "${1:-}" = "--self-test" ]; then
	self_test
	exit 0
fi
apply_all "${1:?usage: web-image-tags.sh <env-file> <tags-dir>}" "${2:?usage: web-image-tags.sh <env-file> <tags-dir>}"
