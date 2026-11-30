#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Read alethialabs-io/web's image-tag files from the box and apply them to the assembled .env.
#
#   OUT_DIR=… fetch-web-tags.sh
#
# READS ONLY. Each file is one line `<KEY>=<sha>` (a tag, not a secret). An absent file stays absent,
# and web-image-tags.sh decides what that means (admin is required; marketing and blog fall back to
# the deploy's own tag). Shared by deploy.yml and deploy-dry-run.sh, so both apply the same tags.
set -euo pipefail
: "${OUT_DIR?OUT_DIR is not set}"
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/ci/lib-box.sh
. "$here/lib-box.sh"
box_init "$OUT_DIR"
mkdir -p "$OUT_DIR/web-tags"
for svc in admin marketing blog; do
	box "cat '$BOX_WEB_TAGS_DIR/$svc.image.env' 2>/dev/null || true" > "$OUT_DIR/web-tags/$svc.image.env"
	[ -s "$OUT_DIR/web-tags/$svc.image.env" ] || rm -f "$OUT_DIR/web-tags/$svc.image.env"
done
bash "$here/web-image-tags.sh" "$OUT_DIR/env.deploy" "$OUT_DIR/web-tags"
