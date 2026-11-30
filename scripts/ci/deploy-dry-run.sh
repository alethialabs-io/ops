#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# THE DRY RUN (#7971 cutover step 2, P3): would an ops deploy produce what production runs today?
# Run only by .github/workflows/deploy-dry-run.yml. It CHANGES NOTHING on the box.
#
# What it does on the box is READ, over the pinned-host-key ssh, and nothing else:
#   - the three web image-tag files (one sha each, not secrets);
#   - a per-key sha256 digest of /opt/alethia/.env, computed ON THE BOX by env-digest.sh.
# No value of the live .env leaves the box; the digests stay in OUT_DIR (0700) and are never
# printed. No file on the box is written, no container is touched, and nothing is staged into
# /opt/alethia-hosted (that is the real deploy's first step, P4).
#
# On the runner:
#   1. the bundle for the sha (the public base compose at that sha + this repo's overlays);
#   2. the .env, from the vault (assemble-env.sh, already run by the workflow) plus web's tags;
#   3. `docker compose … config -q` over the bundle: does the stack render? (-q prints nothing on
#      success; a failure names the variable, not its value);
#   4. the digest comparison: key NAMES that differ, or "identical".
#
# Exit 0 only when the stack renders AND the digests are identical.
#
# THE ENV CONTRACT: OUT_DIR, BUNDLE_DIR, IMAGE_TAG (40 hex; the workflow resolves it before the
# assemble step), PROD_BOX_SSH_HOST_KEY. Never add `set -x`.
set -euo pipefail
: "${OUT_DIR?}" "${BUNDLE_DIR?}" "${IMAGE_TAG?}"
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=scripts/ci/lib-box.sh
. "$here/lib-box.sh"
box_init "$OUT_DIR"

verdict=0

# 1. The bundle.
bash "$here/build-bundle.sh" "$IMAGE_TAG" "$BUNDLE_DIR"

# 2. web's tags, read from the box (tags only), applied on the runner.
mkdir -p "$OUT_DIR/web-tags"
for svc in admin marketing blog; do
	box "cat '$BOX_WEB_TAGS_DIR/$svc.image.env' 2>/dev/null || true" > "$OUT_DIR/web-tags/$svc.image.env"
	[ -s "$OUT_DIR/web-tags/$svc.image.env" ] || rm -f "$OUT_DIR/web-tags/$svc.image.env"
done
bash "$here/web-image-tags.sh" "$OUT_DIR/env.deploy" "$OUT_DIR/web-tags"
bash "$here/check-images.sh" "$IMAGE_TAG" "$OUT_DIR/env.deploy" || verdict=1

# 3. Does the stack render with this .env? Rendered in the bundle, where the box would render it.
install -m 600 "$OUT_DIR/env.deploy" "$BUNDLE_DIR/.env"
echo "::group::docker compose config -q"
if (cd "$BUNDLE_DIR" && docker compose -f docker-compose.yml -f deploy/prod/docker-compose.prod.yml \
	-f deploy/prod/docker-compose.tunnel.yml config -q); then
	echo "✓ the hosted stack renders (docker compose config -q)"
else
	echo "::error::docker compose config -q failed for the bundle at $IMAGE_TAG"
	verdict=1
fi
echo "::endgroup::"
rm -f "$BUNDLE_DIR/.env"

# 4. The digests. The live one is computed on the box; only digests travel.
box "bash -s -- digest /opt/alethia/.env" < "$here/env-digest.sh" > "$OUT_DIR/live.digest"
bash "$here/env-digest.sh" digest "$OUT_DIR/env.deploy" > "$OUT_DIR/assembled.digest"
echo "comparing the assembled .env (first) with the live /opt/alethia/.env (second), by key name:"
if bash "$here/env-digest.sh" compare "$OUT_DIR/assembled.digest" "$OUT_DIR/live.digest"; then
	echo "✓ the .env an ops deploy would ship is the one production runs"
else
	echo "::error::the assembled .env differs from the live one (key names above; no values printed). If the only difference is ALETHIA_IMAGE_TAG, the dry run used a sha prod is not running."
	verdict=1
fi
rm -f "$OUT_DIR/live.digest" "$OUT_DIR/assembled.digest"

exit "$verdict"
