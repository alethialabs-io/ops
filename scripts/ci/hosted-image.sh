#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Deploying the console BY DIGEST, and console-hosted in SHADOW MODE (design 2026-12-03 §3.1, §3.4).
#
#   hosted-image.sh verify                    the dispatched digests are what they claim (registry reads)
#   hosted-image.sh apply  <env-file>         pin the console image in .env and apply the shadow rule
#   hosted-image.sh check  <env-file>         the shadow rule alone (apply runs it; so can anything else)
#   hosted-image.sh record <env-file> <out>   the release record (no value of any secret)
#   hosted-image.sh --self-test
#
# THE ENV CONTRACT (every value from `env:`, never interpolated into a script):
#   CONSOLE_SHA      the public commit (40 hex). Required; defaults to IMAGE_TAG (deploy.yml's job env).
#   CONSOLE_DIGEST   sha256:<64 hex> of ghcr.io/alethialabs-io/console:<CONSOLE_SHA>. Optional.
#   HOSTED_DIGEST    sha256:<64 hex> of ghcr.io/alethialabs-io/console-hosted. Optional; when given,
#                    the `app` service runs console-hosted@<digest>.
#   HOSTED_COMMIT    the alethialabs-io/hosted commit (40 hex) that built it. Optional.
#   HOSTED_CUTOVER_SIGNED_OFF   the repository variable of that name (apply, check).
#   GHCR_TOKEN       verify only: a token that can read the PRIVATE console-hosted package (the
#                    run's github.token with `packages: read`). Logged in over stdin, out at exit.
#   PLATFORM         verify only: default linux/amd64, the one platform the public console is built for.
#
# WHAT RUNS WHERE. `app` takes its image from ALETHIA_CONSOLE_IMAGE (deploy/prod/docker-compose.prod.yml),
# which falls back to the public console at ALETHIA_IMAGE_TAG, today's behaviour. `migrate` always stays
# the PUBLIC console-migrate:<CONSOLE_SHA>: the hosted overlay changes the server, not the schema.
#
# ── THE SHADOW RULE (founder ruling, 2026-12-03) ─────────────────────────────────────────────────
# Production may run console-hosted ONLY in shadow mode until the cutover is signed off. In shadow
# mode the private package computes every фактура beside the built-in issuer and can write nothing;
# the built-in port stays in effect (§3.4). Leaving shadow mode means the private package ISSUES real,
# numbered tax documents, which is the decision §5's exit criteria exist for. So:
#
#   console-hosted, HOSTED_CUTOVER_SIGNED_OFF unset/anything else  → ALETHIA_HOSTED_SHADOW=1
#   console-hosted, HOSTED_CUTOVER_SIGNED_OFF exactly `true`        → ALETHIA_HOSTED_SHADOW=0
#   the public console                                              → no ALETHIA_HOSTED_SHADOW line
#
# and `check` REFUSES every other combination: console-hosted with no shadow line (both absent),
# shadow=0 without the sign-off, shadow=1 with it (contradictory), any value but 0/1, a shadow line on
# the public console. The default is the safe side: only one exact repository value, set by a person,
# turns the package on. The console itself refuses to start on any value but 1, 0 or unset.
#
# Never add `set -x`.
set -euo pipefail

PREFIX=ghcr.io/alethialabs-io
CONSOLE_SHA="${CONSOLE_SHA:-${IMAGE_TAG:-}}"
HEX40='^[0-9a-f]{40}$'
DIGEST_RE='^sha256:[0-9a-f]{64}$'

die() { echo "::error::$*" >&2; exit 1; }

# Validate the dispatch inputs (all optional except the sha). Returns non-zero with a message.
validate_inputs() {
	[[ "${CONSOLE_SHA:-}" =~ $HEX40 ]] || { echo "::error::console_sha must be a full 40-hex commit of the public repo" >&2; return 1; }
	[ -z "${CONSOLE_DIGEST:-}" ] || [[ "$CONSOLE_DIGEST" =~ $DIGEST_RE ]] || { echo "::error::console_digest must be sha256:<64 hex>" >&2; return 1; }
	[ -z "${HOSTED_DIGEST:-}" ] || [[ "$HOSTED_DIGEST" =~ $DIGEST_RE ]] || { echo "::error::console_hosted_digest must be sha256:<64 hex>" >&2; return 1; }
	[ -z "${HOSTED_COMMIT:-}" ] || [[ "$HOSTED_COMMIT" =~ $HEX40 ]] || { echo "::error::hosted_commit must be a full 40-hex commit of alethialabs-io/hosted" >&2; return 1; }
	if [ -n "${HOSTED_COMMIT:-}" ] && [ -z "${HOSTED_DIGEST:-}" ]; then
		echo "::error::hosted_commit was given without console_hosted_digest; there is nothing to deploy it with" >&2
		return 1
	fi
}

# The one platform manifest of <repo>@<ref-or-digest>, raw JSON. An index is resolved to PLATFORM.
platform_manifest() {
	local repo="$1" ref="$2" raw d sep="@"
	[[ "$ref" == sha256:* ]] || sep=":"
	raw="$(docker buildx imagetools inspect --raw "${repo}${sep}${ref}")" || return 1
	if printf '%s' "$raw" | jq -e '.manifests' >/dev/null; then
		d="$(printf '%s' "$raw" | jq -r --arg os "${PLATFORM%%/*}" --arg arch "${PLATFORM#*/}" \
			'[.manifests[] | select(.platform.os == $os and .platform.architecture == $arch)][0].digest // ""')"
		[ -n "$d" ] || { echo "::error::${repo}${sep}${ref} has no $PLATFORM manifest" >&2; return 1; }
		raw="$(docker buildx imagetools inspect --raw "${repo}@${d}")" || return 1
	fi
	printf '%s' "$raw"
}

# The image config (labels, env) of <ref>. imagetools prints one config for a single-platform image
# (an attestation manifest does not count) and a platform-keyed map for a multi-platform one.
image_config() {
	docker buildx imagetools inspect "$1" --format '{{json .Image}}' |
		jq --arg p "$PLATFORM" 'if has("config") then . else .[$p] end | .config // {}'
}

verify() {
	validate_inputs
	PLATFORM="${PLATFORM:-linux/amd64}"
	local resolved console_cfg source_commit built_from_sha=false hosted_cfg label base_layers hosted_layers n
	# The run's token, over stdin, logged out when this exits for any reason (deploy-roll.sh does the
	# same on the box). The runner is ephemeral; the logout is for anyone running this elsewhere.
	if [ -n "${GHCR_TOKEN:-}" ]; then
		printf '%s' "$GHCR_TOKEN" | docker login ghcr.io -u github-actions --password-stdin >/dev/null
		trap 'docker logout ghcr.io >/dev/null 2>&1 || true' EXIT
	fi

	# 1. The console digest is the one console:<sha> resolves to. Given → must match; absent → resolved.
	resolved="$(docker buildx imagetools inspect "$PREFIX/console:$CONSOLE_SHA" --format '{{json .Manifest}}' | jq -r '.digest // ""')" ||
		die "$PREFIX/console:$CONSOLE_SHA does not exist (or is not readable)"
	[[ "$resolved" =~ $DIGEST_RE ]] || die "could not resolve $PREFIX/console:$CONSOLE_SHA to a digest"
	if [ -n "${CONSOLE_DIGEST:-}" ] && [ "$CONSOLE_DIGEST" != "$resolved" ]; then
		die "console_digest $CONSOLE_DIGEST is not what $PREFIX/console:$CONSOLE_SHA resolves to ($resolved). Refusing: the dispatched digest is not the image of that commit."
	fi
	CONSOLE_DIGEST="$resolved"
	console_cfg="$(image_config "$PREFIX/console@$CONSOLE_DIGEST")"
	source_commit="$(printf '%s' "$console_cfg" | jq -r '(.Env // [])[] | select(startswith("ALETHIA_SOURCE_COMMIT=")) | sub("^ALETHIA_SOURCE_COMMIT="; "")' | head -n1)"
	[ "$source_commit" != "$CONSOLE_SHA" ] || built_from_sha=true
	echo "✓ console@$CONSOLE_DIGEST is console:$CONSOLE_SHA (ALETHIA_SOURCE_COMMIT=${source_commit:-none}; built from that commit: $built_from_sha)"

	# 2. console-hosted: readable by this run, labelled for this console, built FROM this console.
	if [ -n "${HOSTED_DIGEST:-}" ]; then
		hosted_cfg="$(image_config "$PREFIX/console-hosted@$HOSTED_DIGEST" 2>/dev/null)" || die \
			"$PREFIX/console-hosted@$HOSTED_DIGEST is not readable by this ops run. Either the digest does not exist, or the PRIVATE console-hosted package has not granted alethialabs-io/ops read access (package settings → Manage Actions access → add repository alethialabs-io/ops, role Read). That grant is a person's step in the GitHub UI."
		label() { printf '%s' "$hosted_cfg" | jq -r --arg k "$1" '(.Labels // {})[$k] // ""'; }
		[ "$(label org.opencontainers.image.source)" = "https://github.com/alethialabs-io/hosted" ] ||
			die "console-hosted@$HOSTED_DIGEST does not say it was built by alethialabs-io/hosted (org.opencontainers.image.source='$(label org.opencontainers.image.source)')"
		[ "$(label io.alethialabs.console.commit)" = "$CONSOLE_SHA" ] ||
			die "console-hosted@$HOSTED_DIGEST was built for console commit '$(label io.alethialabs.console.commit)', not $CONSOLE_SHA. Refusing to pair it with another console's migrate."
		label="$(label io.alethialabs.hosted.commit)"
		if [ -n "${HOSTED_COMMIT:-}" ]; then
			[ "$label" = "$HOSTED_COMMIT" ] || die "console-hosted@$HOSTED_DIGEST carries io.alethialabs.hosted.commit='$label', not the dispatched hosted_commit $HOSTED_COMMIT"
		elif [[ "$label" =~ $HEX40 ]]; then
			HOSTED_COMMIT="$label"
		fi
		printf '%s' "$hosted_cfg" | jq -e '(.Env // []) | index("ALETHIA_REQUIRE_HOSTED_MODULE=1")' >/dev/null ||
			die "console-hosted@$HOSTED_DIGEST does not bake ALETHIA_REQUIRE_HOSTED_MODULE=1; it could start without its package"
		# FROM console@<digest>: the overlay's layers start with exactly the console's layers.
		base_layers="$(platform_manifest "$PREFIX/console" "$CONSOLE_DIGEST" | jq -c '[.layers[].digest]')"
		hosted_layers="$(platform_manifest "$PREFIX/console-hosted" "$HOSTED_DIGEST" | jq -c '[.layers[].digest]')"
		n="$(printf '%s' "$base_layers" | jq 'length')"
		if [ "$n" -eq 0 ] || ! jq -en --argjson b "$base_layers" --argjson h "$hosted_layers" '($h | length) > ($b | length) and $h[0:($b | length)] == $b' >/dev/null; then
			die "console-hosted@$HOSTED_DIGEST is not built FROM console@$CONSOLE_DIGEST: its first $n layer(s) are not that image's layers ($PLATFORM)"
		fi
		echo "✓ console-hosted@$HOSTED_DIGEST: built by alethialabs-io/hosted at ${HOSTED_COMMIT:-an unrecorded commit}, for console $CONSOLE_SHA, FROM console@$CONSOLE_DIGEST ($n base layers), package mandatory"
	fi

	if [ -n "${GITHUB_OUTPUT:-}" ]; then
		{
			echo "console_digest=$CONSOLE_DIGEST"
			echo "hosted_commit=${HOSTED_COMMIT:-}"
			echo "console_built_from_sha=$built_from_sha"
		} >> "$GITHUB_OUTPUT"
	fi
}

# The ALETHIA_CONSOLE_IMAGE / ALETHIA_HOSTED_SHADOW lines of an env file (the last of each wins in
# compose, so `check` refuses duplicates instead of guessing).
env_values() { sed -n "s/^$1=//p" "$2"; }

check() {
	local env="$1" images shadows image="" shadow="" hosted=false cutover="${HOSTED_CUTOVER_SIGNED_OFF:-}"
	images="$(env_values ALETHIA_CONSOLE_IMAGE "$env" | wc -l | tr -d ' ')"
	shadows="$(env_values ALETHIA_HOSTED_SHADOW "$env" | wc -l | tr -d ' ')"
	[ "$images" -le 1 ] || { echo "::error::ALETHIA_CONSOLE_IMAGE is written $images times" >&2; return 1; }
	[ "$shadows" -le 1 ] || { echo "::error::ALETHIA_HOSTED_SHADOW is written $shadows times" >&2; return 1; }
	image="$(env_values ALETHIA_CONSOLE_IMAGE "$env")"
	shadow="$(env_values ALETHIA_HOSTED_SHADOW "$env")"
	if [ -n "$image" ]; then
		[[ "$image" =~ ^ghcr\.io/alethialabs-io/console(-hosted)?@sha256:[0-9a-f]{64}$ ]] ||
			{ echo "::error::ALETHIA_CONSOLE_IMAGE must be ghcr.io/alethialabs-io/console[-hosted]@sha256:<64 hex>" >&2; return 1; }
		[[ "$image" != */console-hosted@* ]] || hosted=true
	fi
	if [ "$hosted" = false ]; then
		[ "$shadows" -eq 0 ] || { echo "::error::ALETHIA_HOSTED_SHADOW is set but the console is not console-hosted; shadow mode exists only for the hosted package" >&2; return 1; }
		return 0
	fi
	case "$shadow" in
		1)
			[ "$cutover" != true ] || { echo "::error::contradictory: HOSTED_CUTOVER_SIGNED_OFF is 'true' but ALETHIA_HOSTED_SHADOW=1" >&2; return 1; }
			;;
		0)
			[ "$cutover" = true ] || { echo "::error::refusing: console-hosted with ALETHIA_HOSTED_SHADOW=0 issues real фактури from the private package, and HOSTED_CUTOVER_SIGNED_OFF is not 'true' (the cutover is not signed off)" >&2; return 1; }
			;;
		"")
			echo "::error::refusing: console-hosted with neither ALETHIA_HOSTED_SHADOW nor a signed-off cutover. Production runs console-hosted in shadow mode until HOSTED_CUTOVER_SIGNED_OFF is exactly 'true'." >&2
			return 1
			;;
		*)
			echo "::error::ALETHIA_HOSTED_SHADOW must be 1 or 0" >&2
			return 1
			;;
	esac
}

apply() {
	local env="$1" cutover="${HOSTED_CUTOVER_SIGNED_OFF:-}"
	validate_inputs || return 1
	# Run in a subshell, so this umask does not reach the caller (the self-test).
	(
		umask 077
		{ grep -vE '^(ALETHIA_CONSOLE_IMAGE|ALETHIA_HOSTED_SHADOW)=' "$env" || true; } > "$env.tmp"
		if [ -n "${HOSTED_DIGEST:-}" ]; then
			echo "ALETHIA_CONSOLE_IMAGE=$PREFIX/console-hosted@$HOSTED_DIGEST" >> "$env.tmp"
			if [ "$cutover" = true ]; then
				echo "ALETHIA_HOSTED_SHADOW=0" >> "$env.tmp"
			else
				[ -z "$cutover" ] || echo "::warning::HOSTED_CUTOVER_SIGNED_OFF is '$cutover', not exactly 'true': shadow mode stays on" >&2
				echo "ALETHIA_HOSTED_SHADOW=1" >> "$env.tmp"
			fi
		elif [ -n "${CONSOLE_DIGEST:-}" ]; then
			echo "ALETHIA_CONSOLE_IMAGE=$PREFIX/console@$CONSOLE_DIGEST" >> "$env.tmp"
		fi
		mv -f "$env.tmp" "$env"
	) || return 1
	check "$env" || return 1
	echo "console image: $(env_values ALETHIA_CONSOLE_IMAGE "$env" | grep . || echo "$PREFIX/console:$CONSOLE_SHA (by tag)")"
	echo "hosted shadow mode: $(env_values ALETHIA_HOSTED_SHADOW "$env" | grep . || echo n/a)"
}

record() {
	local env="$1" out="$2" image shadow
	image="$(env_values ALETHIA_CONSOLE_IMAGE "$env")"
	shadow="$(env_values ALETHIA_HOSTED_SHADOW "$env")"
	{
		echo "console_sha=$CONSOLE_SHA"
		echo "console_digest=${CONSOLE_DIGEST:-}"
		echo "console_image=${image:-$PREFIX/console:$CONSOLE_SHA}"
		echo "console_migrate_image=$PREFIX/console-migrate:$CONSOLE_SHA"
		echo "console_hosted_digest=${HOSTED_DIGEST:-}"
		echo "hosted_commit=${HOSTED_COMMIT:-}"
		echo "hosted_shadow=${shadow:-n/a}"
		echo "ops_run=${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-local}"
		echo "recorded_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	} > "$out"
	echo "release record:"
	sed 's/^/  /' "$out"
	if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
		{
			echo "### Release record"
			echo
			echo "| field | value |"
			echo "|---|---|"
			# shellcheck disable=SC2016 # literal Markdown backticks
			sed 's/^\([^=]*\)=\(.*\)$/| \1 | `\2` |/' "$out"
		} >> "$GITHUB_STEP_SUMMARY"
	fi
}

self_test() {
	local fails=0 rc tmp
	tmp="$(mktemp -d)"
	# shellcheck disable=SC2064
	trap "rm -rf '$tmp'" EXIT
	local S=0123456789abcdef0123456789abcdef01234567 H=89abcdef0123456789abcdef0123456789abcdef
	local D=sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
	local E=sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
	base() { printf 'X=1\nALETHIA_IMAGE_TAG=%s\n' "$S" > "$tmp/env"; }
	# name expected-rc  CONSOLE_DIGEST HOSTED_DIGEST CUTOVER [HOSTED_COMMIT]
	apply_case() {
		rc=0
		CONSOLE_SHA="$S" CONSOLE_DIGEST="$3" HOSTED_DIGEST="$4" HOSTED_CUTOVER_SIGNED_OFF="$5" HOSTED_COMMIT="${6:-}" \
			apply "$tmp/env" >/dev/null 2>&1 || rc=1
		if [ "$rc" -ne "$2" ]; then echo "FAIL  $1 (rc=$rc)"; fails=$((fails + 1)); else echo "ok    $1"; fi
	}
	has() { if grep -qxF "$2" "$tmp/env"; then echo "ok    $1"; else echo "FAIL  $1"; fails=$((fails + 1)); fi; }
	lacks() { if grep -q "^$2=" "$tmp/env"; then echo "FAIL  $1"; fails=$((fails + 1)); else echo "ok    $1"; fi; }
	# name expected-rc env-content cutover
	check_case() {
		printf '%s' "$3" > "$tmp/env"
		rc=0; HOSTED_CUTOVER_SIGNED_OFF="$4" check "$tmp/env" >/dev/null 2>&1 || rc=1
		if [ "$rc" -ne "$2" ]; then echo "FAIL  $1 (rc=$rc)"; fails=$((fails + 1)); else echo "ok    $1"; fi
	}

	base; apply_case "sha only: nothing pinned" 0 "" "" ""
	lacks "...no console image line" ALETHIA_CONSOLE_IMAGE
	lacks "...no shadow line" ALETHIA_HOSTED_SHADOW
	base; apply_case "a console digest pins the public console" 0 "$D" "" ""
	has "...by digest" "ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console@$D"
	lacks "...and no shadow line" ALETHIA_HOSTED_SHADOW
	base; apply_case "console-hosted with no sign-off" 0 "$D" "$E" "" "$H"
	has "...runs console-hosted by digest" "ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console-hosted@$E"
	has "...in SHADOW mode" "ALETHIA_HOSTED_SHADOW=1"
	base; apply_case "console-hosted, sign-off 'false'" 0 "$D" "$E" "false"
	has "...still shadow" "ALETHIA_HOSTED_SHADOW=1"
	base; apply_case "console-hosted, sign-off 'TRUE' (not exact)" 0 "$D" "$E" "TRUE"
	has "...still shadow" "ALETHIA_HOSTED_SHADOW=1"
	base; apply_case "console-hosted, sign-off exactly 'true'" 0 "$D" "$E" "true"
	has "...package in effect" "ALETHIA_HOSTED_SHADOW=0"
	base; printf 'ALETHIA_HOSTED_SHADOW=0\nALETHIA_CONSOLE_IMAGE=x\n' >> "$tmp/env"; apply_case "stale lines are replaced, not doubled" 0 "$D" "$E" ""
	if [ "$(grep -c '^ALETHIA_HOSTED_SHADOW=' "$tmp/env")" = 1 ] && grep -qx 'ALETHIA_HOSTED_SHADOW=1' "$tmp/env"; then echo "ok    ...exactly one shadow line, =1"; else echo "FAIL  ...exactly one shadow line, =1"; fails=$((fails + 1)); fi
	base; rc=0; CONSOLE_SHA=abc apply "$tmp/env" >/dev/null 2>&1 || rc=1; if [ "$rc" = 1 ]; then echo "ok    a non-hex sha refuses"; else echo "FAIL  a non-hex sha refuses"; fails=$((fails + 1)); fi
	base; apply_case "a malformed console digest refuses" 1 "sha256:xyz" "" ""
	base; apply_case "a malformed hosted digest refuses" 1 "" "sha256:$S" ""
	base; apply_case "hosted_commit without a hosted digest refuses" 1 "" "" "" "$H"
	base; apply_case "a malformed hosted_commit refuses" 1 "" "$E" "" "main"

	check_case "public console: no lines is fine" 0 $'X=1\n' ""
	check_case "public console with a shadow line refuses" 1 $'ALETHIA_HOSTED_SHADOW=1\n' ""
	check_case "hosted, BOTH absent (no shadow, no sign-off) refuses" 1 "ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console-hosted@$E"$'\n' ""
	check_case "hosted, no shadow line, signed off, still refuses (explicit 0 required)" 1 "ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console-hosted@$E"$'\n' "true"
	check_case "hosted, shadow=0 without sign-off refuses" 1 "ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console-hosted@$E"$'\nALETHIA_HOSTED_SHADOW=0\n' ""
	check_case "hosted, shadow=1 with sign-off refuses (contradictory)" 1 "ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console-hosted@$E"$'\nALETHIA_HOSTED_SHADOW=1\n' "true"
	check_case "hosted, shadow=yes refuses" 1 "ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console-hosted@$E"$'\nALETHIA_HOSTED_SHADOW=yes\n' ""
	check_case "hosted, two shadow lines refuse" 1 "ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console-hosted@$E"$'\nALETHIA_HOSTED_SHADOW=1\nALETHIA_HOSTED_SHADOW=0\n' ""
	check_case "an image by tag refuses" 1 $'ALETHIA_CONSOLE_IMAGE=ghcr.io/alethialabs-io/console-hosted:latest\nALETHIA_HOSTED_SHADOW=1\n' ""
	check_case "an image from another registry refuses" 1 "ALETHIA_CONSOLE_IMAGE=docker.io/evil/console-hosted@$E"$'\nALETHIA_HOSTED_SHADOW=1\n' ""

	base; CONSOLE_SHA="$S" CONSOLE_DIGEST="$D" HOSTED_DIGEST="$E" HOSTED_COMMIT="$H" HOSTED_CUTOVER_SIGNED_OFF="" apply "$tmp/env" >/dev/null 2>&1
	CONSOLE_SHA="$S" CONSOLE_DIGEST="$D" HOSTED_DIGEST="$E" HOSTED_COMMIT="$H" GITHUB_STEP_SUMMARY="" record "$tmp/env" "$tmp/RELEASE" >/dev/null
	for want in "console_sha=$S" "console_digest=$D" "console_hosted_digest=$E" "hosted_commit=$H" "hosted_shadow=1" \
		"console_image=ghcr.io/alethialabs-io/console-hosted@$E" "console_migrate_image=ghcr.io/alethialabs-io/console-migrate:$S"; do
		if grep -qxF "$want" "$tmp/RELEASE"; then echo "ok    record: $want"; else echo "FAIL  record: $want"; fails=$((fails + 1)); fi
	done
	if grep -q '^X=' "$tmp/RELEASE"; then echo "FAIL  record carries no .env value"; fails=$((fails + 1)); else echo "ok    record carries no .env value"; fi

	if [ "$fails" -gt 0 ]; then echo "hosted-image self-test: $fails case(s) failed"; exit 1; fi
	echo "hosted-image self-test: all cases passed"
}

case "${1:-}" in
	verify) verify ;;
	apply) apply "${2:?usage: hosted-image.sh apply <env-file>}" ;;
	check) check "${2:?usage: hosted-image.sh check <env-file>}" ;;
	record)
		validate_inputs
		record "${2:?usage: hosted-image.sh record <env-file> <out>}" "${3:?usage: hosted-image.sh record <env-file> <out>}"
		;;
	--self-test) self_test ;;
	*) echo "usage: hosted-image.sh verify | apply <env> | check <env> | record <env> <out> | --self-test" >&2; exit 2 ;;
esac
