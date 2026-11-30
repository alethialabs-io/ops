#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Compare two .env files WITHOUT printing a value.
#
#   env-digest.sh digest <env-file>          one line per key: `<KEY> <sha256 of the value>`, sorted
#   env-digest.sh compare <digest-a> <digest-b>   names the keys that differ; exit 0 iff none do
#   env-digest.sh --self-test
#
# The deploy dry run runs `digest` on the box over ssh (`bash -s -- digest /opt/alethia/.env`, with
# this file on stdin) and on the runner, keeps both digests in its 0600 temp dir, and prints only
# what `compare` prints: key NAMES and counts. A digest file is never echoed: a sha256 of a
# low-entropy value (a phone number, a flag) is guessable, so the digests are treated as secret too.
#
# Only `KEY=VALUE` lines count. Blank lines and `#` comments are ignored, and the order of lines does
# not matter (the public deploy appends the image-tag lines at the end).
set -euo pipefail

# sha256 of stdin, hex only. GNU coreutils on the box and the runner, shasum on a Mac.
sha() {
	if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi
}

digest() {
	local file="$1" line key
	[ -r "$file" ] || { echo "env-digest: cannot read $file" >&2; return 2; }
	while IFS= read -r line || [ -n "$line" ]; do
		case "$line" in '' | \#*) continue ;; esac
		[[ "$line" == *=* ]] || continue
		key="${line%%=*}"
		printf '%s %s\n' "$key" "$(printf '%s' "${line#*=}" | sha)"
	done <"$file" | LC_ALL=C sort
}

compare() {
	local a="$1" b="$2" only_a only_b changed dups
	dups="$( { cut -d' ' -f1 "$a" | LC_ALL=C sort | uniq -d; cut -d' ' -f1 "$b" | LC_ALL=C sort | uniq -d; } | LC_ALL=C sort -u)"
	only_a="$(LC_ALL=C join -v1 -j1 <(cut -d' ' -f1 "$a" | LC_ALL=C sort -u) <(cut -d' ' -f1 "$b" | LC_ALL=C sort -u) || true)"
	only_b="$(LC_ALL=C join -v2 -j1 <(cut -d' ' -f1 "$a" | LC_ALL=C sort -u) <(cut -d' ' -f1 "$b" | LC_ALL=C sort -u) || true)"
	changed="$(LC_ALL=C join -j1 "$a" "$b" | awk '$2 != $3 {print $1}' | LC_ALL=C sort -u)"
	local n=0
	if [ -n "$dups" ]; then echo "keys written more than once: $(echo "$dups" | tr '\n' ' ')"; n=1; fi
	if [ -n "$only_a" ]; then echo "only in the first:  $(echo "$only_a" | tr '\n' ' ')"; n=1; fi
	if [ -n "$only_b" ]; then echo "only in the second: $(echo "$only_b" | tr '\n' ' ')"; n=1; fi
	if [ -n "$changed" ]; then echo "different values:   $(echo "$changed" | tr '\n' ' ')"; n=1; fi
	if [ "$n" -eq 0 ]; then
		echo "identical: $(wc -l <"$a" | tr -d ' ') key(s), every value's digest equal"
		return 0
	fi
	return 1
}

self_test() {
	local fails=0 out rc
	tmp="$(mktemp -d)"
	trap 'rm -rf "$tmp"' EXIT
	run() { # name expected-rc a-content b-content [must-contain] [must-not-contain]
		printf '%s' "$3" > "$tmp/a"; printf '%s' "$4" > "$tmp/b"
		digest "$tmp/a" > "$tmp/da"; digest "$tmp/b" > "$tmp/db"
		rc=0; out="$(compare "$tmp/da" "$tmp/db")" || rc=$?
		if [ "$rc" -ne "$2" ] || { [ -n "${5:-}" ] && [[ "$out" != *"$5"* ]]; } || { [ -n "${6:-}" ] && [[ "$out" == *"$6"* ]]; }; then
			echo "FAIL  $1 (rc=$rc: $out)"; fails=$((fails + 1))
		else
			echo "ok    $1"
		fi
	}
	run "same lines, different order, comments and blanks: identical" 0 $'A=1\nB=s3cr3t\n' $'# c\nB=s3cr3t\n\nA=1\n' "identical"
	run "a changed value names the KEY and never the value" 1 $'A=1\nB=s3cr3t\n' $'A=1\nB=other\n' "B" "s3cr3t"
	run "...nor the other value" 1 $'B=s3cr3t\n' $'B=other\n' "different values" "other"
	run "a key only on one side is named" 1 $'A=1\nB=2\n' $'A=1\n' "only in the first:  B"
	run "an empty value differs from an absent key" 1 $'A=\n' $'\n' "only in the first:  A"
	run "a value containing = is compared whole" 1 $'A=x=1\n' $'A=x=2\n' "different values:   A"
	run "a duplicated key is named" 1 $'A=1\nA=1\n' $'A=1\n' "more than once: A"
	run "a key duplicated on one side and absent on the other is named" 1 $'A=1\nA=1\nB=1\n' $'B=1\n' "more than once: A"
	run "a missing trailing newline still counts the last line" 1 $'A=1\nB=2' $'A=1\nB=3\n' "different values:   B"
	digest "$tmp/a" > "$tmp/d"
	if grep -q 's3cr3t\|other\|x=' "$tmp/d"; then echo "FAIL  a digest file holds no value"; fails=$((fails + 1)); else echo "ok    a digest file holds no value"; fi
	if [ "$fails" -gt 0 ]; then echo "env-digest self-test: $fails case(s) failed"; exit 1; fi
	echo "env-digest self-test: all cases passed"
}

case "${1:-}" in
	digest) digest "${2:?usage: env-digest.sh digest <env-file>}" ;;
	compare) compare "${2:?usage: env-digest.sh compare <a> <b>}" "${3:?usage: env-digest.sh compare <a> <b>}" ;;
	--self-test) self_test ;;
	*) echo "usage: env-digest.sh digest <env-file> | compare <a> <b> | --self-test" >&2; exit 2 ;;
esac
