# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
# shellcheck shell=bash
#
# The one door to the production box, sourced by deploy-roll.sh and deploy-dry-run.sh.
#
#   . scripts/ci/lib-box.sh
#   box_init "$OUT_DIR"        reads $OUT_DIR/box-host, the tunnel route files and PROD_BOX_SSH_HOST_KEY,
#                              sets BOX_HOST, BOX_TARGET and BOX_SSH (an array). Refuses without a pinned
#                              host key.
#   box '<remote command>'     ssh root@$BOX_TARGET with the pinned key and the deploy key
#   bash lib-box.sh --self-test  the route choice, hermetically
#
# The options are the public deploy's, minus accept-new host-key checking: here the host key is
# pinned (scripts/ci/box-known-hosts.sh) and the global known_hosts is ignored, so nothing on the
# runner image can widen what is trusted. BatchMode, so a refused key fails instead of prompting.
#
# THE ROUTE (alethialabs-io/harness#14). Over the Cloudflare Tunnel when the vault holds
# DEPLOY_SSH_TUNNEL_HOST and its Access service token, else directly to DEPLOY_HOST. The repository
# variable DEPLOY_SSH_TRANSPORT forces one: `direct` (the fallback while the tunnel route is new) or
# `tunnel` (refuses rather than falling back). Over the tunnel, ssh connects to the tunnel hostname
# through `cloudflared access ssh`, and HostKeyAlias=DEPLOY_HOST makes it check the SAME pinned host
# key: the tunnel changes how the bytes travel, not which box is trusted. The token reaches
# cloudflared through TUNNEL_SERVICE_TOKEN_ID / _SECRET in the environment, never argv. Only the
# route name is logged.

# The box's paths. The NEW hosted directory (#7971, design §2(a)) holds the bundle this repo ships;
# the OLD one is the public repo's anonymous clone, where alethialabs-io/web still writes its image
# tags until P5 moves them here.
BOX_HOSTED_DIR=/opt/alethia-hosted
# TODO(#7971 P5): web's deploy writes admin/marketing/blog.image.env into the old checkout. Once it
# dispatches ops instead (hosted.images.env), read the tags from BOX_HOSTED_DIR and drop this.
BOX_WEB_TAGS_DIR=/opt/alethia
export BOX_HOSTED_DIR BOX_WEB_TAGS_DIR

BOX_CLOUDFLARED_VERSION="2026.11.1"
BOX_CLOUDFLARED_SHA256="97bb3b02d23a5980fc9c15a1a270e692da1923f103f920d5b16d4931d5ab55e7" # cloudflared-linux-amd64

# The pinned cloudflared, downloaded once and checked. Prints its path. CLOUDFLARED_BIN overrides
# it (the self-test's stub).
box_cloudflared() {
	if [ -n "${CLOUDFLARED_BIN:-}" ]; then printf '%s\n' "$CLOUDFLARED_BIN"; return 0; fi
	local dir="${RUNNER_TEMP:-$HOME}/cloudflared-${BOX_CLOUDFLARED_VERSION}" bin
	bin="$dir/cloudflared"
	if [ ! -x "$bin" ]; then
		mkdir -p "$dir"
		curl -fsSL --retry 3 -o "$bin.download" \
			"https://github.com/cloudflare/cloudflared/releases/download/${BOX_CLOUDFLARED_VERSION}/cloudflared-linux-amd64" || {
			echo "::error::could not download cloudflared ${BOX_CLOUDFLARED_VERSION}" >&2
			return 1
		}
		if ! printf '%s  %s\n' "$BOX_CLOUDFLARED_SHA256" "$bin.download" | sha256sum -c - >/dev/null 2>&1; then
			rm -f "$bin.download"
			echo "::error::cloudflared ${BOX_CLOUDFLARED_VERSION} does not match its pinned sha256" >&2
			return 1
		fi
		chmod 755 "$bin.download" && mv "$bin.download" "$bin"
	fi
	printf '%s\n' "$bin"
}

# Set up BOX_HOST, BOX_TARGET and BOX_SSH from the assemble step's outputs.
box_init() {
	local out_dir="$1" tunnel="" id="" secret="" bin
	BOX_HOST="$(head -n1 "$out_dir/box-host")"
	[ -n "$BOX_HOST" ] || { echo "::error::no DEPLOY_HOST from the assemble step"; return 1; }
	bash "$(dirname "${BASH_SOURCE[0]}")/box-known-hosts.sh" "$BOX_HOST" "$out_dir/known_hosts"
	BOX_SSH=(-i "$HOME/.ssh/deploy_key"
		-o BatchMode=yes
		-o StrictHostKeyChecking=yes
		-o "UserKnownHostsFile=$out_dir/known_hosts"
		-o GlobalKnownHostsFile=/dev/null
		-o ServerAliveInterval=30 -o ServerAliveCountMax=6)

	[ -f "$out_dir/box-tunnel-host" ] && tunnel="$(head -n1 "$out_dir/box-tunnel-host")"
	case "${DEPLOY_SSH_TRANSPORT:-}" in
		direct) tunnel="" ;;
		tunnel) [ -n "$tunnel" ] || {
			echo "::error::DEPLOY_SSH_TRANSPORT=tunnel but the vault has no DEPLOY_SSH_TUNNEL_HOST"
			return 1
		} ;;
		"") ;;
		*)
			echo "::error::DEPLOY_SSH_TRANSPORT must be tunnel, direct or empty"
			return 1
			;;
	esac
	if [ -z "$tunnel" ]; then
		BOX_TARGET="$BOX_HOST"
		echo "box ssh route: direct"
		return 0
	fi
	[[ "$tunnel" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]] || {
		echo "::error::DEPLOY_SSH_TUNNEL_HOST is not a hostname"
		return 1
	}
	if [ -f "$out_dir/box-tunnel-token" ]; then
		{ IFS= read -r id || true; IFS= read -r secret || true; } <"$out_dir/box-tunnel-token"
	fi
	if [ -z "$id" ] || [ -z "$secret" ]; then
		echo "::error::the tunnel route needs DEPLOY_SSH_ACCESS_CLIENT_ID and DEPLOY_SSH_ACCESS_CLIENT_SECRET in the vault"
		return 1
	fi
	bin="$(box_cloudflared)" || return 1
	export TUNNEL_SERVICE_TOKEN_ID="$id" TUNNEL_SERVICE_TOKEN_SECRET="$secret"
	BOX_SSH+=(-o "ProxyCommand=$bin access ssh --hostname %h" -o "HostKeyAlias=$BOX_HOST")
	BOX_TARGET="$tunnel"
	echo "box ssh route: tunnel"
}

# Run one command line on the box. Its stdin is the caller's. The command is built on the runner on
# purpose (it names box paths), so client-side expansion is the intent.
# shellcheck disable=SC2029
box() {
	ssh "${BOX_SSH[@]}" "root@${BOX_TARGET}" "$@"
}

# Hermetic: the route choice against temp OUT_DIRs and a stub cloudflared. Each case runs box_init
# in a child bash and reports what it chose; the exit code is the verdict.
box_self_test() {
	local t fails=0 rc out
	t="$(mktemp -d)"
	export PROD_BOX_SSH_HOST_KEY="203.0.113.7 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GUJl"
	mk() { # dir tunnel-host token-id token-secret
		rm -rf "${t:?}/$1"
		mkdir -p "$t/$1"
		printf '203.0.113.7\n' >"$t/$1/box-host"
		printf '%s\n' "$2" >"$t/$1/box-tunnel-host"
		printf '%s\n%s\n' "$3" "$4" >"$t/$1/box-tunnel-token"
	}
	# What the child reports: the target, every ssh option, and whether a token id was exported.
	# shellcheck disable=SC2016 # expanded by the child bash, on purpose
	local probe='. "$1"; box_init "$2" || exit $?; printf "TARGET=%s\n" "$BOX_TARGET"; printf "OPT=%s\n" "${BOX_SSH[@]}"; [ -n "${TUNNEL_SERVICE_TOKEN_ID:-}" ] && echo TOKEN-EXPORTED; true'
	check() { # name want-rc want-target dir [mode] [must-contain]
		rc=0
		out="$(DEPLOY_SSH_TRANSPORT="${5:-}" CLOUDFLARED_BIN=/stub/cloudflared HOME="$t" bash -c "$probe" _ "$SELF" "$t/$4" 2>&1)" || rc=$?
		if [ "$rc" != "$2" ] || { [ "$2" = 0 ] && ! grep -qx "TARGET=$3" <<<"$out"; } || { [ -n "${6:-}" ] && ! grep -qF -- "$6" <<<"$out"; }; then
			echo "FAIL: $1 (rc $rc)"
			fails=$((fails + 1))
		else
			echo "ok: $1"
		fi
	}
	mk direct "" "" ""
	mk full ssh.example.com id.access s3cr3t-value
	mk notoken ssh.example.com "" ""
	mk badhost "x -oProxyCommand=evil" id s
	check "no tunnel host -> direct" 0 203.0.113.7 direct
	check "tunnel host + token -> tunnel" 0 ssh.example.com full "" "OPT=ProxyCommand=/stub/cloudflared access ssh --hostname %h"
	check "the tunnel checks the SAME pinned host key" 0 ssh.example.com full "" "OPT=HostKeyAlias=203.0.113.7"
	check "the token is exported" 0 ssh.example.com full "" "TOKEN-EXPORTED"
	check "DEPLOY_SSH_TRANSPORT=direct forces direct" 0 203.0.113.7 full direct
	check "forced tunnel without a host refuses" 1 "" direct tunnel
	check "tunnel without the token refuses" 1 "" notoken
	check "an ssh option cannot ride in as the tunnel host" 1 "" badhost
	check "an unknown transport refuses" 1 "" full sideways
	if DEPLOY_SSH_TRANSPORT="" CLOUDFLARED_BIN=/stub/cloudflared HOME="$t" bash -c '. "$1"; box_init "$2"' _ "$SELF" "$t/full" 2>&1 |
		grep -q -e s3cr3t-value -e ssh.example.com; then
		echo "FAIL: output carries the token or the hostname"
		fails=$((fails + 1))
	else
		echo "ok: output names only the route"
	fi
	rm -rf "$t"
	if [ "$fails" -ne 0 ]; then
		echo "lib-box self-test: $fails check(s) failed"
		return 1
	fi
	echo "lib-box self-test: all checks passed"
}

if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "${1:-}" = "--self-test" ]; then
	SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
	box_self_test
fi
