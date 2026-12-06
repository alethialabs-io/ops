# ops

Private operations repo for Alethia Labs. It owns the **hosted production deploy** of
alethialabs.io: what runs on the production box, how it gets there, and the box's backups (#7971,
design option (a)). It builds nothing. The public monorepo `alethialabs-io/alethialabs` builds and
publishes every image; this repo pulls them by commit and rolls them out.

> **Status: copied, not live.** Everything here was copied from the public repo at the commit in
> [`UPSTREAM.md`](UPSTREAM.md) (cutover step 2, P3). Production is still deployed by the public
> repo's `Deploy Console` workflow from the `/opt/alethia` clone. Nothing in this repo has touched the
> box, and the real deploy here is disarmed until the founder schedules the first roll (P4).

## How a release reaches production (after the cutover)

1. A promotion merges into public `main`.
2. Public `deploy-console.yml` builds or retags every `ghcr.io/alethialabs-io/<img>:<sha>` and
   dispatches `alethialabs-io/hosted`, which builds `console-hosted` FROM `console@<digest>` and
   dispatches **`deploy.yml`** here with `console_sha`, `console_digest`, `console_hosted_digest`
   and `hosted_commit` (`workflow_dispatch`, App "Alethia Deploy Trigger", Actions: write on this
   repo only; design 2026-12-03 §3.1).
3. [`deploy.yml`](.github/workflows/deploy.yml) here:
   - **`resolve`**: refuses unless `OPS_DEPLOY_ARMED` is `true`, validates the inputs, checks the
     sha is on public `main`, checks every image exists at that sha, and verifies the digests
     (`scripts/ci/hosted-image.sh verify`: `console:<sha>` resolves to `console_digest`;
     `console-hosted@<digest>` is readable, labelled for `console_sha`/`hosted_commit`, and built
     FROM that console). No secrets.
   - **`deploy`** (`environment: production`): OIDC into the read-only vault role, assembles
     `.env` on the runner, applies web's image tags, pins the console by digest, applies the
     **shadow rule**, ships the bundle to `/opt/alethia-hosted` over ssh with a **pinned** host key,
     and rolls: pull, up, provenance (and the running console's image and shadow value), Caddy,
     cloudflared, served-URL poll.
   - **`smoke`**: the 13-check post-deploy smoke, from a checkout of the public repo at the sha.
   - **`report-failure`**: opens or updates an issue here.
4. Rollback: dispatch `deploy.yml` by hand with an earlier `console_sha` (and its digests, if it ran
   console-hosted). Migrations are forward-only.

### console-hosted runs in shadow mode until the cutover is signed off

With `console_hosted_digest`, `app` runs `ghcr.io/alethialabs-io/console-hosted@<digest>`;
`migrate` stays the public `console-migrate:<console_sha>`. By founder ruling (2026-12-03) it runs
with `ALETHIA_HOSTED_SHADOW=1` (the private package computes every фактура beside the built-in issuer
and writes nothing) unless the repository variable `HOSTED_CUTOVER_SIGNED_OFF` is exactly `true`,
which turns the package on (`=0`). Every other combination refuses the deploy. The rule and its
reason are in [`scripts/ci/hosted-image.sh`](scripts/ci/hosted-image.sh). The package is private:
it must grant this repo read access (package settings, Manage Actions access) before any run here
can verify or pull it.

### What is on the box

`/opt/alethia-hosted/` is a **bundle**, not a git clone:

| Path | From |
|---|---|
| `docker-compose.yml` | the public repo, at the deployed sha |
| `deploy/prod/{docker-compose.prod.yml,docker-compose.tunnel.yml,Caddyfile,Caddyfile.tunnel}` | this repo |
| `deploy/prod/backup/**` | this repo (systemd units run `backup.sh` from here after P6) |
| `.env` | the vault, assembled on the runner (0600) |
| `BUNDLE` | which public sha and which ops sha were shipped |
| `RELEASE`, `releases.log` | the release record (console sha and digest, hosted commit and digest, shadow), written once the roll succeeded; the log appends one line per release |

The compose project is `name: alethia`, so the volumes stay `alethia_*` whichever directory runs
`up`. `/opt/alethia` (the old public clone) stays on disk until 30 days after cutover step 8 (P10).

## Workflows

| Workflow | Trigger | Reaches the box? |
|---|---|---|
| [`ci.yml`](.github/workflows/ci.yml) | PRs and pushes to `main` | No. shellcheck, actionlint, every script self-test, and a compose render at the pinned public sha. `CI required` is the one required check. |
| [`deploy.yml`](.github/workflows/deploy.yml) | `workflow_dispatch` only (alethialabs-io/hosted's deploy job, or a person) | Yes, but **only when `OPS_DEPLOY_ARMED=true`**. Unset today. |
| [`deploy-dry-run.yml`](.github/workflows/deploy-dry-run.yml) | `workflow_dispatch` only | Reads only: three web image-tag files and per-key digests of the live `.env`. Writes nothing. |
| [`backup-box-setup.yml`](.github/workflows/backup-box-setup.yml) | `workflow_dispatch` only | Yes (`mode=apply` installs the backup units). Works only after P4 has put the bundle on the box. |
| [`box-sshd-hardening.yml`](.github/workflows/box-sshd-hardening.yml) | `workflow_dispatch` only | Yes (`mode=apply` writes an sshd drop-in that turns password and keyboard-interactive auth off, and reloads sshd). Over the tunnel only. See [`infra/cp-hetzner/README.md`](infra/cp-hetzner/README.md), "sshd". |

CI fails if any of the last three gains a `push`, `schedule` or `pull_request` trigger, or if
anything in the repo falls back to accepting a host key on first use.

### The dry run

`deploy-dry-run.yml` answers "would an ops deploy ship exactly what production runs?" without
changing anything. It assembles `.env` from the vault (no value printed), builds the bundle, checks
the images, runs `docker compose … config -q`, and compares the assembled `.env` with the live
`/opt/alethia/.env` **by per-key sha256 digest computed on the box**. It prints only key names. Green
means the stack renders and every key and value matches. `console_sha` defaults to the newest successful
public Deploy Console run's commit. Given deploy.yml's optional digest inputs, it also verifies them,
applies the console pin and the shadow rule to the assembled `.env`, renders that, and prints the
release record; the keys the pin adds are named and left out of the comparison.

## The company estate (#7970)

This repo also owns the company's own estate stacks, their workflows and their scripts, moved from
the public repo at the same paths: `infra/{aws-oidc,backup-account,books-archive,email-ses-account}`,
`infra/email-ses/bootstrap`, `scripts/spend-report`, `scripts/gmail-inbox`, and copies of `scripts/ops/restore-drill*.sh` (the drill
instance still clones and runs the public ones). By maintainer ruling (2026-12-03) `infra/github`, the E2E
issuer and the self-host SES reference stack (`infra/email-ses` outside `bootstrap/`) stay public;
`infra/sandbox` moves to the harness repo (alethialabs-io/alethialabs#8567).
[`UPSTREAM-7970.md`](UPSTREAM-7970.md) lists every file, every change, the GitHub settings and the
OIDC cutover. The e2e cloud-account stacks (`infra/{aws,azure,gcp}-e2e`) stay public.

| Workflow | Trigger | Reaches a cloud? |
|---|---|---|
| `infra-*.yml` | PRs and pushes touching the stack | No. Validate, test and IaC checks with no backend and no secrets. Applies are by hand: `tofu plan -out=tfplan`, read it, `tofu apply tfplan`. |
| [`spend-report.yml`](.github/workflows/spend-report.yml) | weekly schedule, `workflow_dispatch` | Yes, read-only billing APIs over OIDC. **Disarmed** until `OPS_ESTATE_ARMED=true`. |
| [`restore-drill.yml`](.github/workflows/restore-drill.yml) | weekly schedule, `workflow_dispatch`; its hermetic self-test on PRs | Yes, launches the drill instance. **Disarmed** until `OPS_ESTATE_ARMED=true`. |
| [`backup-status.yml`](.github/workflows/backup-status.yml) | daily schedule, `workflow_dispatch` | Reads the backup pointer over OIDC. Scheduled runs only when armed; a dispatch always runs. |

Each stack's `backend.hcl.example` names the same S3 state the public copy used. **Never apply the
same stack from both repos.**

### The production box's IaC (`infra/cp-hetzner`, #7971 cutover step 7)

[`infra/cp-hetzner`](infra/cp-hetzner/README.md) is the hosted control-plane box itself: the Hetzner
server, data volume, firewall and Primary IPs, and its Cloudflare tunnel, DNS and Access. It moved
here on 2026-12-04 with the same state (`hetzner/terraform.tfstate`); the first plan from this repo
read *No changes*. Its workflow validates only. It is applied by hand from a reviewed plan, with the
runbook in its README, and never with `-auto-approve`. The public repo's apply job is removed by
alethialabs-io/alethialabs#8070; the public directory itself is deleted later (alethialabs-io/alethialabs#8072), once an apply
from here has proven this path.

## Configuration

Nothing here is a secret. Secrets stay in the AWS vault `alethia/prod/env`, read over OIDC.

| Name | Kind | What |
|---|---|---|
| `production` | environment | Restricted to `main` by a deployment branch policy. No secrets. |
| `DEPLOY_READER_ROLE_ARN` | variable | The `alethia-deploy-reader` role. Its trust must name `repo:alethialabs-io/ops:environment:production` first (public #8068). |
| `PROD_BOX_SSH_HOST_KEY` | variable | The box's known_hosts line(s), `<host> <type> <base64>`. Required: unset refuses. See [`scripts/ci/box-known-hosts.sh`](scripts/ci/box-known-hosts.sh) for how to capture it. |
| `DEPLOY_SSH_TRANSPORT` | variable, optional | The ssh route to the box ([`scripts/ci/lib-box.sh`](scripts/ci/lib-box.sh)). Empty: over the Cloudflare Tunnel when the vault holds `DEPLOY_SSH_TUNNEL_HOST` and its Access token, else direct to `DEPLOY_HOST`. `direct` forces the old route, which now times out: public 22 is closed (alethialabs-io/harness#14); `tunnel` refuses rather than falling back. Over the tunnel the same pinned host key is checked (`HostKeyAlias`). See [`infra/cp-hetzner/README.md`](infra/cp-hetzner/README.md), "Deploy SSH over the tunnel". |
| `OPS_DEPLOY_ARMED` | variable | `true` arms `deploy.yml`. Set it for P4 only, by a person. |
| `BACKUP_S3_BUCKET`, `BACKUP_S3_SSE_KMS_KEY_ID`, `BACKUP_AGE_RECIPIENTS` | variables | For `backup-box-setup.yml` (outputs of `infra/backup-account`). |
| `PUBLIC_APP_URL` | variable, optional | The smoke's base URL. Default `https://alethialabs.io`. |

## Scripts

All in `scripts/ci/`. Each that has logic has a `--self-test` that CI runs.

| Script | Does |
|---|---|
| `assemble-env.sh` | Vault to `.env` on the runner. The `emit` list is the gate: a vault key reaches the box only if a line names it. |
| `check-deploy-required-keys.py` | `deploy/prod/required-vault-keys.txt` and `assemble-env.sh`'s refusals name the same keys. |
| `check-email-provider-keys.sh` | The vault-selected email transport has its keys. |
| `fetch-web-tags.sh`, `web-image-tags.sh` | Read `alethialabs-io/web`'s admin/marketing/blog tags from the box and apply them to the `.env`. |
| `build-bundle.sh` | Public `docker-compose.yml` at the sha plus this repo's overlays. |
| `check-images.sh` | Every image the stack pulls exists at the sha. |
| `box-known-hosts.sh`, `lib-box.sh` | The pinned-host-key ssh door to the box, over the tunnel or direct. |
| `deploy-roll.sh` | The real roll. Called only by `deploy.yml`. |
| `deploy-dry-run.sh`, `env-digest.sh` | The dry run, and the value-free `.env` comparison. |
| `render-check.sh` | The compose render CI runs. |

Never add `set -x` to any of them: several hold the whole vault in a variable.

## Landing changes

Open a non-draft PR into `main`. Mergify ([`.mergify.yml`](.mergify.yml), the same shape as
`alethialabs-io/web`'s) queues it when it has no unresolved review threads and squash-merges it once
`CI required` passes. Do not merge by hand. A merge changes what the **next** deploy ships but
deploys nothing by itself.

While the public copies still exist, a change to them must be ported here and the sha in
[`UPSTREAM.md`](UPSTREAM.md) bumped.
