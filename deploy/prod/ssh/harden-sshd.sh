#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Make "key-only SSH" on the production box a control instead of an inherited property
# (alethialabs-io/harness#14).
#
#   bash harden-sshd.sh --status     the effective sshd settings; exit 0 when both are `no`
#   bash harden-sshd.sh --dry-run    what --apply would change; changes nothing
#   bash harden-sshd.sh --apply      writes the drop-in, validates, reloads sshd, re-reads; idempotent
#   bash harden-sshd.sh --self-test  hermetic, against a temp directory and stub sshd/systemctl
#
# Runs ON THE BOX, sent over the ssh connection's stdin by .github/workflows/box-sshd-hardening.yml
# (`bash -s -- --apply`), which reaches the box through the Cloudflare Tunnel like the deploy.
#
# WHY NOT CLOUD-INIT. The server's user_data is force-new: changing it would replace the box, and
# prevent_destroy + rebuild_protection make that plan fail (infra/cp-hetzner/README.md, "Delete
# protection"). So the setting is delivered to the running box instead, and re-delivering it is a
# no-op.
#
# THE DROP-IN. Ubuntu 24.04's /etc/ssh/sshd_config starts with `Include /etc/ssh/sshd_config.d/*.conf`,
# and for each keyword sshd keeps the FIRST value it reads. Files are read in lexical order, and the
# image's cloud-init writes 50-cloud-init.conf (which can say `PasswordAuthentication yes`), so the
# drop-in is named 00-… to be read first. The script refuses if the Include line is missing, because
# the file would then be silently ignored.
#
# SAFETY. sshd is RELOADED (SIGHUP), not restarted: established sessions, including the one running
# this script, stay up. The new file is validated with `sshd -t` before the reload; if validation
# fails, the previous file (or none) is put back and nothing is reloaded. Public-key auth, which the
# deploy uses, is not touched.
set -euo pipefail

DROPIN_DIR="${SSHD_DROPIN_DIR:-/etc/ssh/sshd_config.d}"
SSHD_CONFIG="${SSHD_CONFIG:-/etc/ssh/sshd_config}"
SSHD_BIN="${SSHD_BIN:-/usr/sbin/sshd}"
SYSTEMCTL_BIN="${SYSTEMCTL_BIN:-systemctl}"
DROPIN="$DROPIN_DIR/00-alethia-hardening.conf"

want_content() {
	cat <<'CONF'
# Managed by alethialabs-io/ops deploy/prod/ssh/harden-sshd.sh (alethialabs-io/harness#14).
# Read before 50-cloud-init.conf, so these values win. Edit the script, not this file.
PasswordAuthentication no
KbdInteractiveAuthentication no
CONF
}

# The two effective values, as sshd itself resolves them. Prints `<keyword> <value>` lines.
effective() {
	"$SSHD_BIN" -T 2>/dev/null | grep -E '^(passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|permitrootlogin) ' || true
}

# 0 when both password and keyboard-interactive auth are off.
hardened() {
	local eff
	eff="$(effective)"
	grep -qx 'passwordauthentication no' <<<"$eff" && grep -qx 'kbdinteractiveauthentication no' <<<"$eff"
}

include_present() {
	grep -Eq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$SSHD_CONFIG"
}

current_matches() {
	[ -f "$DROPIN" ] && [ "$(cat "$DROPIN")" = "$(want_content)" ]
}

cmd_status() {
	echo "effective sshd settings:"
	effective | sed 's/^/  /'
	if hardened; then
		echo "RESULT: PASS (password and keyboard-interactive auth are off)"
	else
		echo "RESULT: FAIL (password or keyboard-interactive auth is still on)"
		return 1
	fi
}

cmd_dry_run() {
	include_present || { echo "refusing: $SSHD_CONFIG has no 'Include /etc/ssh/sshd_config.d/*.conf'; a drop-in would be ignored" >&2; return 1; }
	if current_matches; then
		echo "would change nothing: $DROPIN is already current"
	else
		echo "would write $DROPIN (0644):"
		want_content | sed 's/^/  | /'
		echo "then: sshd -t, reload ssh, re-read the effective settings"
	fi
	# The values themselves must be accepted by this sshd.
	"$SSHD_BIN" -t -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no
	echo "sshd -t accepts both settings"
	cmd_status || true
}

cmd_apply() {
	include_present || { echo "refusing: $SSHD_CONFIG has no 'Include /etc/ssh/sshd_config.d/*.conf'; a drop-in would be ignored" >&2; return 1; }
	if current_matches; then
		echo "unchanged: $DROPIN is already current"
	else
		local backup="" tmp
		mkdir -p "$DROPIN_DIR"
		if [ -f "$DROPIN" ]; then
			backup="$DROPIN.bak.$(date -u +%Y%m%dT%H%M%SZ)"
			cp -p "$DROPIN" "$backup"
		fi
		tmp="$(mktemp "$DROPIN_DIR/.alethia-hardening.XXXXXX")"
		want_content >"$tmp"
		chmod 0644 "$tmp"
		mv -f "$tmp" "$DROPIN"
		if ! "$SSHD_BIN" -t; then
			echo "sshd -t rejected the new configuration; putting the previous state back" >&2
			if [ -n "$backup" ]; then mv -f "$backup" "$DROPIN"; else rm -f "$DROPIN"; fi
			return 1
		fi
		echo "wrote $DROPIN${backup:+ (previous copy: $backup)}"
		# Ubuntu names the unit `ssh`; other images `sshd`. Socket-activated and not running means the
		# next connection starts a daemon that reads the new file, so there is nothing to reload.
		local unit
		for unit in ssh sshd; do
			if "$SYSTEMCTL_BIN" is-active --quiet "$unit" 2>/dev/null; then
				"$SYSTEMCTL_BIN" reload "$unit"
				echo "reloaded $unit"
				break
			fi
		done
	fi
	cmd_status
}

# ── self-test ─────────────────────────────────────────────────────────────────────────────────────
self_test() {
	local t fails=0 rc out
	t="$(mktemp -d)"
	mkdir -p "$t/bin" "$t/etc/sshd_config.d"
	# Stub sshd: -t fails when STUB_T_FAIL=1; -T resolves the two keywords first-match over the
	# drop-ins in lexical order (as sshd does), defaulting to yes.
	cat >"$t/bin/sshd" <<'STUB'
#!/usr/bin/env bash
case "$1" in
	-t) [ "${STUB_T_FAIL:-0}" = 1 ] && exit 1; exit 0 ;;
	-T)
		for k in PasswordAuthentication KbdInteractiveAuthentication; do
			v="$(cat "$SSHD_DROPIN_DIR"/*.conf 2>/dev/null | awk -v k="$k" '$1==k {print tolower($2); exit}')"
			printf '%s %s\n' "$(tr '[:upper:]' '[:lower:]' <<<"$k")" "${v:-yes}"
		done
		echo "pubkeyauthentication yes"
		;;
esac
STUB
	# shellcheck disable=SC2016 # expanded by the stub, on purpose
	printf '#!/usr/bin/env bash\n[ "$1" = is-active ] && exit 0\necho "systemctl $*" >>"%s/systemctl.log"\n' "$t" >"$t/bin/systemctl"
	chmod +x "$t/bin/sshd" "$t/bin/systemctl"
	printf 'Include /etc/ssh/sshd_config.d/*.conf\n' >"$t/etc/sshd_config"
	printf 'PasswordAuthentication yes\n' >"$t/etc/sshd_config.d/50-cloud-init.conf"

	run() { # args...; env from caller
		SSHD_DROPIN_DIR="$t/etc/sshd_config.d" SSHD_CONFIG="$t/etc/sshd_config" SSHD_BIN="$t/bin/sshd" \
			SYSTEMCTL_BIN="$t/bin/systemctl" bash "$SELF" "$@" 2>&1
	}
	check() { # name want-rc got-rc [must-contain] [output]
		if [ "$2" != "$3" ] || { [ -n "${4:-}" ] && ! grep -qF -- "$4" <<<"${5:-}"; }; then
			echo "FAIL: $1 (rc $3)"
			fails=$((fails + 1))
		else
			echo "ok: $1"
		fi
	}
	expect() { # name command...: the command's exit code is the verdict
		local name="$1"
		shift
		if "$@"; then echo "ok: $name"; else echo "FAIL: $name"; fails=$((fails + 1)); fi
	}
	mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
	local f="$t/etc/sshd_config.d/00-alethia-hardening.conf"

	rc=0; out="$(run --status)" || rc=$?
	check "status fails while cloud-init allows passwords" 1 "$rc" "RESULT: FAIL" "$out"

	rc=0; out="$(run --dry-run)" || rc=$?
	check "dry-run succeeds" 0 "$rc" "would write" "$out"
	expect "dry-run wrote nothing" [ ! -e "$f" ]

	rc=0; out="$(STUB_T_FAIL=1 run --apply)" || rc=$?
	check "apply refuses when sshd -t fails" 1 "$rc" "putting the previous state back" "$out"
	expect "a rejected first write leaves no drop-in" [ ! -e "$f" ]

	rc=0; out="$(run --apply)" || rc=$?
	check "apply writes, reloads and passes" 0 "$rc" "RESULT: PASS" "$out"
	expect "sshd reloaded" grep -qs 'systemctl reload ssh' "$t/systemctl.log"
	expect "drop-in is 0644" [ "$(mode_of "$f")" = 644 ]

	: >"$t/systemctl.log"
	rc=0; out="$(run --apply)" || rc=$?
	check "a second apply is a no-op" 0 "$rc" "unchanged" "$out"
	expect "no reload on a no-op" [ ! -s "$t/systemctl.log" ]

	printf 'PasswordAuthentication yes\n' >"$f"
	rc=0; out="$(STUB_T_FAIL=1 run --apply)" || rc=$?
	check "a rejected rewrite refuses" 1 "$rc" "" ""
	expect "a rejected rewrite restores the previous file" grep -qx 'PasswordAuthentication yes' "$f"

	printf '# no include\n' >"$t/etc/sshd_config"
	rc=0; out="$(run --apply)" || rc=$?
	check "apply refuses without the Include line" 1 "$rc" "refusing" "$out"

	rm -rf "$t"
	if [ "$fails" -ne 0 ]; then
		echo "harden-sshd self-test: $fails check(s) failed"
		return 1
	fi
	echo "harden-sshd self-test: all checks passed"
}

case "${1:-}" in
	--status) cmd_status ;;
	--dry-run) cmd_dry_run ;;
	--apply) cmd_apply ;;
	--self-test)
		SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
		self_test
		;;
	*)
		echo "usage: harden-sshd.sh --status | --dry-run | --apply | --self-test" >&2
		exit 2
		;;
esac
