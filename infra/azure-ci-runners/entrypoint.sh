#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Entrypoint of one ephemeral runner (one Container Apps job execution = one GitHub job).
# Passed to the stock ghcr.io/actions/actions-runner image as `bash -c <this file>` (runner-job.tf).
#
# Stage 1 holds the GitHub App key. It mints a short-lived installation token (scoped down to
# self-hosted-runner admin), asks GitHub for a single-use JIT runner config pinned to the
# alethia-private runner group and label, revokes the token, and then REPLACES ITSELF (exec env -i)
# with stage 2. After that exec no process in the container has the App key or the managed-identity
# header in its environment, so workflow code cannot read them from /proc.
#
# Stage 2 runs the runner with that JIT config. It takes exactly one job and exits; the container
# then ends and Container Apps throws it away, workspace and all. A runner that gets no job within
# IDLE_LIMIT_SECONDS (another runner took it, or it was cancelled) exits instead of idling to the
# replica timeout.
set -euo pipefail

: "${APP_ID:?}" "${INSTALLATION_ID:?}" "${APP_KEY:?}" "${GH_ORG:?}" "${RUNNER_GROUP_ID:?}" "${RUNNER_LABELS:?}"
: "${GH_CLI_VERSION:?}" "${GH_CLI_SHA256:?}"
IDLE_LIMIT_SECONDS="${IDLE_LIMIT_SECONDS:-600}"
RUNNER_NAME="aca-${CONTAINER_APP_JOB_EXECUTION_NAME:-$(hostname)}"
export RUNNER_NAME

cd /home/runner

# --- Tools the stock image lacks -------------------------------------------------------------
# gh (the books / management workflows open and update issues with it), checksum-verified.
tmp="$(mktemp -d)"
curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 -o "$tmp/gh.tgz" \
	"https://github.com/cli/cli/releases/download/v${GH_CLI_VERSION}/gh_${GH_CLI_VERSION}_linux_amd64.tar.gz"
echo "${GH_CLI_SHA256}  $tmp/gh.tgz" | sha256sum -c - >/dev/null
tar -xzf "$tmp/gh.tgz" -C "$tmp"
# Container Apps sets no_new_privileges, so sudo cannot work here: tools go under $HOME.
install -d /home/runner/.local/bin /home/runner/hostedtoolcache
install -m 0755 "$tmp/gh_${GH_CLI_VERSION}_linux_amd64/bin/gh" /home/runner/.local/bin/gh
rm -rf "$tmp"
# setup-node / setup-python install into the tool cache that AGENT_TOOLSDIRECTORY names (below).

# --- Stage 1: App key -> JIT runner config ---------------------------------------------------
# The runner bundles Node (externals/node<N>); it signs the App JWT, so no extra tool is needed.
# externals/ also ships musl builds (node24_alpine) that cannot run on this glibc image.
node_bin="$(printf '%s\n' /home/runner/externals/node*/bin/node | grep -v _alpine | sort -V | tail -n 1)"
jit_file="$(mktemp)"
chmod 600 "$jit_file"
js="$(mktemp --suffix=.js)"
cat >"$js" <<'JS'
const crypto = require("crypto");
const env = process.env;
const b64 = (v) => Buffer.from(typeof v === "string" ? v : JSON.stringify(v)).toString("base64url");
const now = Math.floor(Date.now() / 1000);
const unsigned = `${b64({ alg: "RS256", typ: "JWT" })}.${b64({ iat: now - 60, exp: now + 540, iss: env.APP_ID })}`;
const jwt = `${unsigned}.${crypto.sign("RSA-SHA256", Buffer.from(unsigned), env.APP_KEY).toString("base64url")}`;
const headers = (auth) => ({
  Accept: "application/vnd.github+json",
  "X-GitHub-Api-Version": "2022-11-28",
  "User-Agent": "alethia-private-runner",
  Authorization: `Bearer ${auth}`,
});
(async () => {
  let r = await fetch(`https://api.github.com/app/installations/${env.INSTALLATION_ID}/access_tokens`, {
    method: "POST",
    headers: headers(jwt),
    body: JSON.stringify({ permissions: { organization_self_hosted_runners: "write" } }),
  });
  if (!r.ok) throw new Error(`installation token: HTTP ${r.status}`);
  const { token } = await r.json();
  try {
    r = await fetch(`https://api.github.com/orgs/${env.GH_ORG}/actions/runners/generate-jitconfig`, {
      method: "POST",
      headers: headers(token),
      body: JSON.stringify({
        name: env.RUNNER_NAME,
        runner_group_id: Number(env.RUNNER_GROUP_ID),
        labels: env.RUNNER_LABELS.split(","),
        work_folder: "_work",
      }),
    });
    if (!r.ok) throw new Error(`generate-jitconfig: HTTP ${r.status} ${(await r.text()).slice(0, 300)}`);
    process.stdout.write((await r.json()).encoded_jit_config);
  } finally {
    await fetch("https://api.github.com/installation/token", { method: "DELETE", headers: headers(token) });
  }
})().catch((e) => {
  console.error(e.message);
  process.exit(1);
});
JS
"$node_bin" "$js" >"$jit_file"
rm -f "$js"
echo "registered JIT runner ${RUNNER_NAME} in group ${RUNNER_GROUP_ID} with labels ${RUNNER_LABELS}"

# --- Stage 2: a clean environment, then the runner -------------------------------------------
read -r -d '' stage2 <<'STAGE2' || true
set -euo pipefail
cd /home/runner
jit="$(cat "$JIT_FILE")"
rm -f "$JIT_FILE"
unset JIT_FILE
log="$(mktemp)"
./run.sh --jitconfig "$jit" > >(tee "$log") 2>&1 &
pid=$!
unset jit
(
	sleep "$IDLE_LIMIT_SECONDS"
	if ! grep -q "Running job" "$log"; then
		echo "no job assigned within ${IDLE_LIMIT_SECONDS}s; stopping this runner"
		kill -TERM "$pid" 2>/dev/null || true
	fi
) &
wait "$pid"
STAGE2

exec env -i \
	HOME=/home/runner USER=runner LANG=C.UTF-8 \
	PATH=/home/runner/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
	DEBIAN_FRONTEND=noninteractive ImageOS=ubuntu24 \
	RUNNER_MANUALLY_TRAP_SIG=1 ACTIONS_RUNNER_PRINT_LOG_TO_STDOUT=1 \
	AGENT_TOOLSDIRECTORY=/home/runner/hostedtoolcache RUNNER_TOOL_CACHE=/home/runner/hostedtoolcache \
	JIT_FILE="$jit_file" IDLE_LIMIT_SECONDS="$IDLE_LIMIT_SECONDS" \
	/bin/bash -c "$stage2"
