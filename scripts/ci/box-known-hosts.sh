#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Write the production box's PINNED host key to a known_hosts file, or refuse.
#
#   PROD_BOX_SSH_HOST_KEY="<line>" box-known-hosts.sh <host> <out-file>
#   box-known-hosts.sh --self-test
#
# WHY. The public deploy connected with accept-new host-key checking against an empty
# known_hosts (deploy-console-assemble-env.sh), so every deploy trusted whichever key answered first
# on a fresh runner — that is, every run. A DNS or routing hijack of DEPLOY_HOST would have been
# handed the whole production .env. Ops never does that: there is no fallback here, and an unset or
# malformed value refuses.
#
# THE VALUE is the repository variable PROD_BOX_SSH_HOST_KEY (a public key, not a secret): one or
# more known_hosts lines `<host> <type> <base64>`. `backup-box-setup.yml` in the public repo already
# reads the same variable name.
#
# TODO(#7971 P3): the value cannot come from tofu output today. `infra/cp-hetzner` outputs the IPs,
# the tunnel id and the tunnel token, and no host key: the hcloud API does not expose one, and the
# server's `user_data` cannot change (prevent_destroy + rebuild_protection fail the plan). Until the
# box IaC moves to ops (P8) and can publish it, capture it out of band from a trusted path (the
# Hetzner console, `cat /etc/ssh/ssh_host_ed25519_key.pub` on the box) and set the variable by hand.
# Never fill it from an `ssh-keyscan` over the network: that is accept-new with extra steps.
#
# Only `<host>`'s lines are written, and at least one must exist, so a value pinned for another box
# refuses here instead of failing as an opaque ssh error.
set -euo pipefail

ALLOWED_TYPES='ssh-ed25519|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|ecdsa-sha2-nistp521|ssh-rsa'

# Print the lines of $1 (the variable's value) whose host field names $2, or fail.
pinned_lines() {
	local value="$1" host="$2" line hosts type key found=0
	while IFS= read -r line || [ -n "$line" ]; do
		line="${line%$'\r'}"
		[ -n "${line//[[:space:]]/}" ] || continue
		case "$line" in \#*) continue ;; esac
		read -r hosts type key _rest <<<"$line"
		if [ -z "${key:-}" ] || ! [[ "$type" =~ ^($ALLOWED_TYPES)$ ]] || ! [[ "$key" =~ ^[A-Za-z0-9+/]+=*$ ]]; then
			echo "::error::PROD_BOX_SSH_HOST_KEY holds a line that is not '<host> <key-type> <base64>'." >&2
			return 1
		fi
		case "$hosts" in \|1\|*)
			echo "::error::PROD_BOX_SSH_HOST_KEY holds a hashed host name; write the plain host so it can be checked." >&2
			return 1 ;;
		esac
		local h
		IFS=',' read -r -a hs <<<"$hosts"
		for h in "${hs[@]}"; do
			if [ "$h" = "$host" ] || [ "$h" = "[$host]:22" ]; then
				printf '%s %s %s\n' "$host" "$type" "$key"
				found=$((found + 1))
				break
			fi
		done
	done <<<"$value"
	if [ "$found" -eq 0 ]; then
		echo "::error::PROD_BOX_SSH_HOST_KEY pins no key for the vault's DEPLOY_HOST. Re-capture the box's host key (see the header of scripts/ci/box-known-hosts.sh)." >&2
		return 1
	fi
}

self_test() {
	local fails=0 out rc
	local K="AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GUJl"
	check() { # name expected-rc value host [expected-output]
		rc=0
		out="$(pinned_lines "$3" "$4" 2>/dev/null)" || rc=$?
		[ "$rc" -eq 0 ] || rc=1
		if [ "$rc" -ne "$2" ] || { [ -n "${5:-}" ] && [ "$out" != "$5" ]; }; then
			echo "FAIL  $1 (rc=$rc out=$out)"
			fails=$((fails + 1))
		else
			echo "ok    $1"
		fi
	}
	check "unset refuses" 1 "" "203.0.113.7"
	check "a pinned ed25519 line for the host passes" 0 "203.0.113.7 ssh-ed25519 $K" "203.0.113.7" "203.0.113.7 ssh-ed25519 $K"
	check "a comma host list passes and is narrowed to the host" 0 "box.example,203.0.113.7 ssh-ed25519 $K" "203.0.113.7" "203.0.113.7 ssh-ed25519 $K"
	check "the bracketed :22 form passes" 0 "[203.0.113.7]:22 ssh-ed25519 $K" "203.0.113.7" "203.0.113.7 ssh-ed25519 $K"
	check "a key pinned for ANOTHER host refuses" 1 "198.51.100.1 ssh-ed25519 $K" "203.0.113.7"
	check "a prefix of the host does not match" 1 "203.0.113.70 ssh-ed25519 $K" "203.0.113.7"
	check "an unknown key type refuses" 1 "203.0.113.7 ssh-dss $K" "203.0.113.7"
	check "a line with no key refuses" 1 "203.0.113.7 ssh-ed25519" "203.0.113.7"
	check "a key with shell characters refuses" 1 "203.0.113.7 ssh-ed25519 AAAA\$(id)" "203.0.113.7"
	check "a hashed host refuses" 1 "|1|abc=|def= ssh-ed25519 $K" "203.0.113.7"
	check "comments and blank lines are skipped" 0 $'# pinned 2026-11-30\n\n203.0.113.7 ssh-ed25519 '"$K" "203.0.113.7" "203.0.113.7 ssh-ed25519 $K"
	check "CRLF line endings are tolerated" 0 "203.0.113.7 ssh-ed25519 $K"$'\r' "203.0.113.7" "203.0.113.7 ssh-ed25519 $K"
	check "an ssh option cannot ride in as a host" 1 "-oProxyCommand=x ssh-ed25519 $K" "203.0.113.7"
	if [ "$fails" -gt 0 ]; then
		echo "box-known-hosts self-test: $fails case(s) failed"
		exit 1
	fi
	echo "box-known-hosts self-test: all cases passed"
}

if [ "${1:-}" = "--self-test" ]; then
	self_test
	exit 0
fi

host="${1:?usage: box-known-hosts.sh <host> <out-file>}"
out="${2:?usage: box-known-hosts.sh <host> <out-file>}"
if [ -z "${PROD_BOX_SSH_HOST_KEY:-}" ]; then
	echo "::error::The repository variable PROD_BOX_SSH_HOST_KEY is unset. Ops never connects with accept-new; pin the box's host key first (see the header of scripts/ci/box-known-hosts.sh)." >&2
	exit 1
fi
lines="$(pinned_lines "$PROD_BOX_SSH_HOST_KEY" "$host")"
( umask 077; printf '%s\n' "$lines" > "$out" )
echo "host key: pinned ($(wc -l <"$out" | tr -d ' ') line(s) for the deploy host)"
