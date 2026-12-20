#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Which IaC stacks does a change touch? ci.yml asks this so that each stack's validation runs only
# when it can matter, while `CI required` still gates on it whenever it does.
#
#   git diff --name-only A B | iac-changes.sh     one `<ci job id>=true|false` line per stack
#   iac-changes.sh --all                           every stack `=true` (diff unavailable)
#   iac-changes.sh --self-test
#
# The output lines go straight into $GITHUB_OUTPUT. The job ids are the keys `CI required` reads:
# a skipped infra leg is accepted ONLY when this script said `false` for it.
#
# Why this exists (2026-12-04): each infra-*.yml used to run on its own `pull_request: paths:`
# trigger, outside `CI required`, so a red `Validate + test + IaC checks` did not stop Mergify
# (ops#24 merged with a failing `tofu test`). Requiring that check by name instead would block every
# PR that does not touch the stack — a path-filtered check never reports. So the legs are reusable
# workflows called from ci.yml, and this script is the path filter.
set -euo pipefail

# <ci job id> <path prefix> — the job id is also the workflow file's basename.
STACKS=(
	"infra-alethia-org infra/alethia-org/"
	"infra-aws-oidc infra/aws-oidc/"
	"infra-azure-ci-runners infra/azure-ci-runners/"
	"infra-backup-account infra/backup-account/"
	"infra-books-archive infra/books-archive/"
	"infra-cp-hetzner infra/cp-hetzner/"
	"infra-email-ses-account infra/email-ses-account/"
	"infra-email-ses-bootstrap infra/email-ses/"
)

# A change to any of these re-validates every stack: the shared lint/scan config, the composite
# action, the caller, and this filter itself.
is_shared() {
	case "$1" in
	infra/.trivyignore | infra/.tflint.hcl | infra/.trivy.yaml) return 0 ;;
	.github/actions/iac-checks/*) return 0 ;;
	.github/workflows/ci.yml | scripts/ci/iac-changes.sh) return 0 ;;
	esac
	return 1
}

# Reads paths on stdin, prints one `<id>=true|false` line per stack.
classify() {
	local -a paths=()
	local p entry id prefix hit
	while IFS= read -r p || [ -n "$p" ]; do
		[ -n "$p" ] && paths+=("$p")
	done
	for entry in "${STACKS[@]}"; do
		id="${entry%% *}"
		prefix="${entry#* }"
		hit=false
		for p in "${paths[@]+"${paths[@]}"}"; do
			if is_shared "$p" || [[ "$p" == "$prefix"* ]] || [ "$p" = ".github/workflows/$id.yml" ]; then
				hit=true
				break
			fi
		done
		printf '%s=%s\n' "$id" "$hit"
	done
}

# Prints every stack as changed.
all() {
	local entry
	for entry in "${STACKS[@]}"; do printf '%s=true\n' "${entry%% *}"; done
}

# Exit code is the verdict.
self_test() {
	local fail=0 got entry id

	expect() { # <description> <stdin paths> <expected id=value, space separated>
		local want
		got="$(printf '%s' "$2" | classify)"
		for want in $3; do
			if ! grep -qxF "$want" <<<"$got"; then
				echo "✗ $1: expected $want"
				fail=1
				return
			fi
		done
		echo "✓ $1"
	}

	expect "an unrelated change runs no stack" "README.md
deploy/prod/compose.yml" \
		"infra-alethia-org=false infra-aws-oidc=false infra-backup-account=false infra-books-archive=false infra-cp-hetzner=false infra-email-ses-account=false infra-email-ses-bootstrap=false"
	expect "no paths runs no stack" "" "infra-cp-hetzner=false infra-email-ses-bootstrap=false"
	expect "infra/email-ses-account is not infra/email-ses" "infra/email-ses-account/main.tf" \
		"infra-email-ses-account=true infra-email-ses-bootstrap=false"
	expect "infra/email-ses is not infra/email-ses-account" "infra/email-ses/bootstrap/main.tf" \
		"infra-email-ses-bootstrap=true infra-email-ses-account=false"
	expect "a stack's own workflow file runs it" ".github/workflows/infra-books-archive.yml" \
		"infra-books-archive=true infra-backup-account=false"
	expect "shared config runs every stack" "infra/.tflint.hcl" \
		"infra-alethia-org=true infra-aws-oidc=true infra-backup-account=true infra-books-archive=true infra-cp-hetzner=true infra-email-ses-account=true infra-email-ses-bootstrap=true"
	expect "the composite action runs every stack" ".github/actions/iac-checks/action.yml" \
		"infra-aws-oidc=true infra-email-ses-bootstrap=true"
	expect "ci.yml runs every stack" ".github/workflows/ci.yml" "infra-cp-hetzner=true infra-books-archive=true"
	expect "a nested stack dir runs its parent stack" "infra/alethia-org/member-trust/main.tf" \
		"infra-alethia-org=true infra-aws-oidc=false"
	expect "a deep path matches" "infra/cp-hetzner/tests/main.tftest.hcl" "infra-cp-hetzner=true infra-aws-oidc=false"

	got="$(all)"
	if [ "$(grep -c '=true$' <<<"$got")" = "${#STACKS[@]}" ]; then echo "✓ --all marks every stack"; else
		echo "✗ --all"
		fail=1
	fi

	# Completeness, read from the tree: a stack added without wiring it in would otherwise never run.
	# Run from the repo root (CI does).
	if [ -d .github/workflows ]; then
		local wf
		for wf in .github/workflows/infra-*.yml; do
			id="$(basename "$wf" .yml)"
			if ! printf '%s\n' "${STACKS[@]}" | grep -q "^$id "; then
				echo "✗ $wf has no entry in STACKS"
				fail=1
			fi
		done
		for entry in "${STACKS[@]}"; do
			id="${entry%% *}"
			[ -f ".github/workflows/$id.yml" ] || { echo "✗ STACKS names $id but .github/workflows/$id.yml is missing"; fail=1; }
			[ -d "${entry#* }" ] || { echo "✗ STACKS names ${entry#* } but it is not a directory"; fail=1; }
			grep -qE "^  $id:\$" .github/workflows/ci.yml || { echo "✗ ci.yml has no job $id"; fail=1; }
			grep -qE "uses: \./\.github/workflows/$id\.yml\$" .github/workflows/ci.yml || { echo "✗ ci.yml does not call $id.yml"; fail=1; }
			# `CI required` must wait for it, or the leg is advisory again.
			awk '/^  required:/{f=1} f&&/needs:/{print; exit}' .github/workflows/ci.yml | grep -qw -- "$id" ||
				{ echo "✗ CI required does not need $id"; fail=1; }
			# The leg must not ALSO trigger on its own (a duplicate, unrequired run is what ops#24 merged past).
			if grep -qE '^  (pull_request|push|pull_request_target):' ".github/workflows/$id.yml"; then
				echo "✗ $id.yml still has its own pull_request/push trigger; it must be workflow_call only"
				fail=1
			fi
		done
		[ "$fail" = 0 ] && echo "✓ every infra-*.yml is a STACKS entry, a ci.yml leg and a CI required need"
	fi
	return "$fail"
}

case "${1:-}" in
--self-test) self_test ;;
--all) all ;;
"") classify ;;
*)
	echo "usage: iac-changes.sh [--all|--self-test] < paths" >&2
	exit 2
	;;
esac
