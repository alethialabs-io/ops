# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
# shellcheck shell=bash
#
# The one door to the production box, sourced by deploy-roll.sh and deploy-dry-run.sh.
#
#   . scripts/ci/lib-box.sh
#   box_init "$OUT_DIR"        reads $OUT_DIR/box-host and PROD_BOX_SSH_HOST_KEY, sets BOX_HOST and
#                              BOX_SSH (an array). Refuses without a pinned host key.
#   box '<remote command>'     ssh root@$BOX_HOST with the pinned key and the deploy key
#
# The options are the public deploy's, minus accept-new host-key checking: here the host key is
# pinned (scripts/ci/box-known-hosts.sh) and the global known_hosts is ignored, so nothing on the
# runner image can widen what is trusted. BatchMode, so a refused key fails instead of prompting.

# The box's paths. The NEW hosted directory (#7971, design §2(a)) holds the bundle this repo ships;
# the OLD one is the public repo's anonymous clone, where alethialabs-io/web still writes its image
# tags until P5 moves them here.
BOX_HOSTED_DIR=/opt/alethia-hosted
# TODO(#7971 P5): web's deploy writes admin/marketing/blog.image.env into the old checkout. Once it
# dispatches ops instead (hosted.images.env), read the tags from BOX_HOSTED_DIR and drop this.
BOX_WEB_TAGS_DIR=/opt/alethia
export BOX_HOSTED_DIR BOX_WEB_TAGS_DIR

# Set up BOX_HOST and BOX_SSH from the assemble step's outputs.
box_init() {
	local out_dir="$1"
	BOX_HOST="$(head -n1 "$out_dir/box-host")"
	[ -n "$BOX_HOST" ] || { echo "::error::no DEPLOY_HOST from the assemble step"; return 1; }
	bash "$(dirname "${BASH_SOURCE[0]}")/box-known-hosts.sh" "$BOX_HOST" "$out_dir/known_hosts"
	BOX_SSH=(-i "$HOME/.ssh/deploy_key"
		-o BatchMode=yes
		-o StrictHostKeyChecking=yes
		-o "UserKnownHostsFile=$out_dir/known_hosts"
		-o GlobalKnownHostsFile=/dev/null
		-o ServerAliveInterval=30 -o ServerAliveCountMax=6)
}

# Run one command line on the box. Its stdin is the caller's. The command is built on the runner on
# purpose (it names box paths), so client-side expansion is the intent.
# shellcheck disable=SC2029
box() {
	ssh "${BOX_SSH[@]}" "root@${BOX_HOST}" "$@"
}
