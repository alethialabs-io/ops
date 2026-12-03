#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# THE REAL PRODUCTION ROLL from ops: ship the bundle to /opt/alethia-hosted and `up -d` it.
# Run only by .github/workflows/deploy.yml's `deploy` job. Nothing else may call this.
#
# PROVENANCE. The remote half is the public repo's deploy-console-assemble-env.sh REMOTE block at the
# commit in UPSTREAM.md, with three changes, each from the #7971 design:
#
#   1. The box is not a git clone any more. No `git fetch && git checkout -f <sha>`: the bundle
#      (scripts/ci/build-bundle.sh) plus the assembled .env go over ssh as a tar stream into
#      /opt/alethia-hosted/.incoming and are swapped in. Tar, not rsync, so the box needs nothing that
#      is not already in its base image.
#   2. web's image tags are applied on the runner (web-image-tags.sh), so the .env that arrives is
#      final. The read-back of the marketing tag for the smoke needs no second ssh.
#   3. The host key is pinned (lib-box.sh); there is no accept-new.
#
# Kept as it was: the prune before anything writes, the GHCR login over stdin and logout on exit, the
# pull, the migrate-log dump on a failed `up`, the ALETHIA_SOURCE_COMMIT provenance assertion, the
# Caddy force-recreate plus `caddy validate`, the mandatory cloudflared restart (#2747), and the
# served-URL poll.
#
# THE ENV CONTRACT:
#   OUT_DIR       the assemble step's outputs (env.deploy with web's tags applied, box-host, app-url)
#   BUNDLE_DIR    the bundle (build-bundle.sh)
#   IMAGE_TAG     the public commit (40 hex)
#   APPS_BUILT    "true" when the public publish job rebuilt the apps images for IMAGE_TAG
#   GHCR_PULL_TOKEN   optional; the job's github.token, for the private admin and console-hosted images
#   BUNDLE_DIR/RELEASE  optional; the release record (hosted-image.sh `record`). It becomes
#                     /opt/alethia-hosted/RELEASE, and a line of /opt/alethia-hosted/releases.log, only
#                     once the roll has succeeded, so neither ever names a release that is not running.
#   PROD_BOX_SSH_HOST_KEY   the pinned host key (repository variable)
#
# Never add `set -x`.
set -euo pipefail
: "${OUT_DIR?}" "${BUNDLE_DIR?}" "${IMAGE_TAG?}" "${APPS_BUILT?}"
[[ "$IMAGE_TAG" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::IMAGE_TAG must be 40 hex" >&2; exit 1; }
case "$APPS_BUILT" in true | false) ;; *) echo "::error::APPS_BUILT must be true or false" >&2; exit 1 ;; esac

# shellcheck source=scripts/ci/lib-box.sh
. "$(dirname "$0")/lib-box.sh"
box_init "$OUT_DIR"
APP_URL="$(head -n1 "$OUT_DIR/app-url")"

# Free disk FIRST — the box can fill so completely that even the few-KB upload fails. Running images
# are protected; rollback re-pulls from GHCR.
box 'df -h /; docker image prune -af || true; docker builder prune -af || true; df -h /'

# Ship: the bundle plus the final .env, into a staging directory. Nothing live changes yet.
install -m 600 "$OUT_DIR/env.deploy" "$BUNDLE_DIR/.env"
tar -C "$BUNDLE_DIR" -cf - . | box "set -eu; umask 077; rm -rf '$BOX_HOSTED_DIR/.incoming'; mkdir -p '$BOX_HOSTED_DIR/.incoming'; tar -C '$BOX_HOSTED_DIR/.incoming' -xf -"
rm -f "$BUNDLE_DIR/.env"

# Registry login for the pull, with THIS job's short-lived token, over ssh's STDIN, logged out when
# this script exits for any reason.
if [ -n "${GHCR_PULL_TOKEN:-}" ]; then
	printf '%s' "$GHCR_PULL_TOKEN" | box 'docker login ghcr.io -u github-actions --password-stdin >/dev/null'
	trap 'box "docker logout ghcr.io >/dev/null 2>&1" || true' EXIT
fi

box "IMAGE_TAG='${IMAGE_TAG}' APPS_BUILT='${APPS_BUILT}' HOSTED='${BOX_HOSTED_DIR}' bash -s" <<'REMOTE'
set -euo pipefail
cd "$HOSTED"
# Swap the staged bundle in. The previous deploy/ is kept beside it until the next roll, so a
# hand rollback of the overlay files is one `mv` away.
rm -rf deploy.prev
[ ! -d deploy ] || mv deploy deploy.prev
mv .incoming/deploy deploy
mv -f .incoming/docker-compose.yml docker-compose.yml
mv -f .incoming/BUNDLE BUNDLE
# The release record waits beside BUNDLE until the roll has succeeded (the end of this block).
rm -f RELEASE.pending
[ ! -f .incoming/RELEASE ] || mv -f .incoming/RELEASE RELEASE.pending
mv -f .incoming/.env .env
chmod 600 .env
rmdir .incoming 2>/dev/null || rm -rf .incoming
cat BUNDLE
cf="-f docker-compose.yml -f deploy/prod/docker-compose.prod.yml -f deploy/prod/docker-compose.tunnel.yml"
echo "disk before prune:"; df -h / 2>/dev/null || true
docker image prune -af || true
docker builder prune -af || true
echo "disk after prune:"; df -h / 2>/dev/null || true
# console-hosted is a PRIVATE package, readable by this run's token only once the package grants
# alethialabs-io/ops access. Pulled first and alone, so a refused pull says why instead of failing
# somewhere inside `compose pull`. The image reference is not a secret; nothing else of .env is read.
console_image="$(sed -n 's/^ALETHIA_CONSOLE_IMAGE=//p' .env | tail -n1)"
hosted_shadow="$(sed -n 's/^ALETHIA_HOSTED_SHADOW=//p' .env | tail -n1)"
case "$console_image" in
  ghcr.io/alethialabs-io/console-hosted@sha256:*)
    if ! docker pull -q "$console_image" >/dev/null; then
      echo "::error::the box could not pull $console_image with this run's token. If the digest exists, the private console-hosted package has not granted alethialabs-io/ops read access (package settings → Manage Actions access). Nothing was restarted."
      exit 1
    fi
    echo "✓ pulled $console_image (shadow: ${hosted_shadow:-unset})" ;;
esac
# shellcheck disable=SC2086
docker compose $cf pull
# If `up` fails, the culprit is almost always the one-shot `migrate` service; dump its logs.
# shellcheck disable=SC2086
if ! docker compose $cf up -d --remove-orphans; then
  echo "::group::migrate logs (deploy failed)"
  docker logs alethia-migrate-1 --tail 200 2>&1 || true
  echo "::endgroup::"
  echo "::group::compose ps"
  docker compose $cf ps || true
  echo "::endgroup::"
  exit 1
fi
# Provenance from the running app container, so a stale image tagged as this commit cannot turn
# the deploy green (#2746).
# shellcheck disable=SC2086
app_id="$(docker compose $cf ps -q app)"
deployed_commit="$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$app_id" \
  | sed -n 's/^ALETHIA_SOURCE_COMMIT=//p' | head -n1)"
if [ -z "$deployed_commit" ]; then
  echo "::error::Running console carries no ALETHIA_SOURCE_COMMIT provenance."
  exit 1
fi
if [ "$APPS_BUILT" = true ] && [ "$deployed_commit" != "$IMAGE_TAG" ]; then
  echo "::error::Running console provenance '${deployed_commit:-missing}' does not match promoted SHA '$IMAGE_TAG'."
  exit 1
fi
echo "✓ running console carries ALETHIA_SOURCE_COMMIT=$deployed_commit (apps rebuilt: $APPS_BUILT)"
# A console pinned by digest: the running container IS that image, and console-hosted runs with the
# shadow value the deploy decided (hosted-image.sh `check` refused every other combination on the
# runner; this proves the container got it).
if [ -n "$console_image" ]; then
  running_id="$(docker inspect --format '{{.Image}}' "$app_id")"
  pinned_id="$(docker image inspect --format '{{.Id}}' "$console_image")"
  if [ "$running_id" != "$pinned_id" ]; then
    echo "::error::the running console is image $running_id, not $console_image ($pinned_id)."
    exit 1
  fi
  running_shadow="$(docker inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$app_id" | sed -n 's/^ALETHIA_HOSTED_SHADOW=//p' | head -n1)"
  if [ "$running_shadow" != "$hosted_shadow" ]; then
    echo "::error::the running console has ALETHIA_HOSTED_SHADOW='${running_shadow}', but the deploy shipped '${hosted_shadow}'."
    exit 1
  fi
  echo "✓ running console is $console_image (ALETHIA_HOSTED_SHADOW=${running_shadow:-unset})"
fi
# Caddy bind-mounts one file; recreate it on every release so routing changes take effect.
# shellcheck disable=SC2086
docker compose $cf up -d --force-recreate --no-deps caddy
# shellcheck disable=SC2086
docker compose $cf exec -T caddy caddy validate --config /etc/caddy/Caddyfile
# ...and RESTART CLOUDFLARED, because the recreate above gave caddy a new IP and cloudflared keeps
# pooled connections to the old one: every request 502s until it re-resolves (#2747).
# shellcheck disable=SC2086
docker compose $cf restart cloudflared
docker image prune -f
# The release is running: record it beside BUNDLE (the current one) and in the append-only history.
if [ -f RELEASE.pending ]; then
  mv -f RELEASE.pending RELEASE
  { printf '%s ' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; tr '\n' ' ' < RELEASE; echo; } >> releases.log
  echo "release record:"; cat RELEASE
fi
REMOTE

# Which marketing build is live, for the smoke's `marketing-build-id` check. The .env that was
# shipped is final (web's tags were applied on the runner), so it is read here, not from the box.
marketing_tag="$(sed -n 's/^ALETHIA_MARKETING_IMAGE_TAG=\([0-9a-f]\{7,40\}\)$/\1/p' "$OUT_DIR/env.deploy" | tail -n1)"
if [[ "$marketing_tag" =~ ^[0-9a-f]{7,40}$ ]]; then
	echo "marketing is serving image tag $marketing_tag"
	[ -z "${GITHUB_OUTPUT:-}" ] || echo "marketing_image_tag=$marketing_tag" >> "$GITHUB_OUTPUT"
else
	echo "::warning::no ALETHIA_MARKETING_IMAGE_TAG in the shipped .env; the smoke keeps its default expectation"
fi

# DID THE SITE COME BACK? Polled: edge → cloudflared → caddy → app, the path a visitor takes.
echo "Verifying ${APP_URL} actually serves..."
served=0
last=000
for attempt in $(seq 1 10); do
	last="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 "$APP_URL/" || echo 000)"
	case "$last" in
		2* | 3*) served=1; echo "✓ ${APP_URL} returned $last after ${attempt} attempt(s)"; break ;;
	esac
	echo "  attempt ${attempt}/10: HTTP ${last} — retrying in 10s"
	sleep 10
done
if [ "$served" -ne 1 ]; then
	echo "::error::Deploy finished but ${APP_URL} never served a 2xx/3xx (last HTTP ${last}). The"
	echo "::error::containers are up — suspect the tunnel: cloudflared holding a stale caddy address."
	echo "::group::compose ps"
	box "cd '$BOX_HOSTED_DIR' && docker compose -f docker-compose.yml -f deploy/prod/docker-compose.prod.yml -f deploy/prod/docker-compose.tunnel.yml ps" || true
	echo "::endgroup::"
	exit 1
fi
