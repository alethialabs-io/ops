# infra/azure-ci-runners: self-hosted GitHub Actions runners for the PRIVATE repos

GitHub-hosted minutes on private repos cost money, and the org's Actions budget now blocks them.
Public repos (alethialabs, ops, web, harness, …) run free on GitHub-hosted runners and **must never**
use these. This stack runs the private repos' jobs (books, hosted, management) on Azure, paid from
Alethia's sponsored Azure credit, at about **$0 when idle**.

## What it is

- **Azure Container Apps job, event-driven** (resource group `alethia-ci-runners`, swedencentral,
  Consumption profile). KEDA's `github-runner` scaler checks every 30 s for queued jobs that ask for
  the `alethia-private` label in the listed repos and starts one container per queued job (at most
  `max_concurrent_runners`, default 4). Nothing runs while the queue is empty.
- **Ephemeral, one job per container.** Each container registers a single-use **JIT runner**, takes
  one job, and exits. Container Apps then deletes it, with its workspace. No secret, checkout or cache
  survives into the next job.
- **No personal token.** Registration and scaling use a GitHub App, *Alethia Private Runners*. Its
  private key is a Key Vault secret that a user-assigned identity reads; it never enters tofu state.
  The entrypoint uses the key once, revokes the short-lived token it minted, and replaces itself with
  a clean environment before the runner starts. Workflow code therefore cannot read the key or the
  identity header from `/proc`.
- **Who may use it is enforced on GitHub.** The org runner group `alethia-private` admits only
  `private_repositories`, refuses public repositories (`allows_public_repositories = false`), and the
  plan fails if a listed repository is not private. The runners register into that group by id.
- Stock runner image `ghcr.io/actions/actions-runner`, pinned by digest. The entrypoint adds `gh`
  (checksum-verified) and the `/opt/hostedtoolcache` directory that `setup-node`/`setup-python` use.

## Why this design (options compared)

| | Idle cost | Fit | Verdict |
|---|---|---|---|
| **(a) Container Apps jobs + KEDA `github-runner`** ([Microsoft tutorial](https://learn.microsoft.com/azure/container-apps/tutorial-ci-cd-runners-jobs), [KEDA scaler](https://keda.sh/docs/latest/scalers/github-runner/)) | **$0**: billed per second only while a job runs; no environment fee on the Consumption profile | Microsoft's own pattern; ephemeral by construction; GitHub App auth supported by the scaler. **No Docker** ("Container apps and jobs don't support running Docker in containers"). | **Chosen** |
| (b) AKS + Actions Runner Controller | A cluster: at least one always-on node (~$30–70/month) plus control-plane tier | Supports Docker-in-Docker, but far too heavy for three repos | Rejected |
| (c) One small B-series or spot VM | B2s ~$30/month if left on; spot can be evicted | Docker works; but a long-lived host reuses its disk between jobs unless rebuilt, and someone must stop it | Rejected as the default; it stays the option for Docker jobs (below) |

**Price** (Azure retail API, swedencentral, Consumption): $0.000024 per vCPU-second and $0.000003
per GiB-second. A 2 vCPU / 4 GiB runner costs **$0.216 per hour**, so **100 CI hours = $21.60**.
Each subscription gets 180,000 vCPU-s and 360,000 GiB-s free per month, which is about **25 runner-hours
free** at this size (shared with any other Container Apps use on the subscription). Log Analytics is
capped at 0.1 GB/day. Key Vault reads are fractions of a cent. Budget alert: $25/month on the
resource group (50 % and 80 % actual, 100 % forecast).

The sponsorship credit covers first-party Azure meters. Container Apps is first-party, but check
`isAzureCreditEligible` on the first day's usage rows, as was done for fal on 2026-12-05, before
relying on it.

**What GitHub still bills with self-hosted runners on private repos** ([GitHub docs](https://docs.github.com/billing/concepts/product-billing/github-actions)):
self-hosted runner minutes are free (a $0.002/min platform charge was announced in Dec 2025 and
postponed; it is not in the current billing docs). Still billed: **artifact storage** beyond the
plan's included amount (Team: 2 GB, shared with Packages; then $0.25/GB-month), and **cache** beyond
10 GB per repo ($0.07/GB-month). `hosted` uploads a 14-day `hosted-dist` artifact on every run; keep
retention short.

## What it cannot run: Docker

Container Apps has no Docker daemon, and it sets `no_new_privileges`, so **`sudo` cannot work** in a
runner (it exits with 'The "no new privileges" flag is set'). Workflows on these runners install
nothing system-wide: tools go under `$HOME` or `$RUNNER_TEMP`. Two private jobs needed one or the other:

- `hosted` CI's `integration` job uses a Postgres **service container**. Its workflow PR replaces the
  service with a rootless Postgres 17 started in the job from zonky's self-contained binaries (Maven
  Central, version and SHA-256 pinned in the workflow).
- `hosted`'s `overlay-image.yml` builds, pulls and boot-checks a container image. It **stays on
  `ubuntu-latest`** for now (so it remains blocked while the GitHub budget is exhausted). The planned
  follow-up is a second, Docker-capable pool: the same KEDA job, labelled `alethia-private-docker`,
  that creates a single-use spot VM per job (cloud-init registers a JIT runner, the VM deletes itself
  on exit). It needs a role assignment for the job identity, which `alethia-agent-ops` (Contributor)
  cannot grant, so the founder would have to grant it once.

## Turning it on

The plan is in two steps because Container Apps checks the Key Vault reference when the job is
created.

**Step 1: the base (this PR's plan).** 9 resources: the resource group, log workspace, Container Apps
environment, runner identity, Key Vault with two access policies, budget, and the GitHub runner
group.

```bash
cd infra/azure-ci-runners
cp backend.hcl.example backend.hcl
printf 'budget_alert_emails = ["<address>"]\n' > emails.auto.tfvars
cat > /tmp/runners-tofu.sh <<'SH'
#!/bin/bash
set -euo pipefail
GITHUB_TOKEN="$(gh auth token)"; export GITHUB_TOKEN    # needs admin:org
tofu "$@"
SH
chmod +x /tmp/runners-tofu.sh
python3 ../../../app/scripts/creds.py azure-alethia -- ~/.alethia/bin/az-alethia /tmp/runners-tofu.sh init -backend-config=backend.hcl
python3 ../../../app/scripts/creds.py azure-alethia -- ~/.alethia/bin/az-alethia /tmp/runners-tofu.sh plan -out=tfplan
# read the plan, then:
python3 ../../../app/scripts/creds.py azure-alethia -- ~/.alethia/bin/az-alethia /tmp/runners-tofu.sh apply tfplan
```

**Step 2: the GitHub App (founder, in the browser, ~3 minutes).** Go to
<https://github.com/organizations/alethialabs-io/settings/apps/new>:

- Name: `Alethia Private Runners`. Homepage: `https://alethialabs.io`. Webhook: **untick Active**.
- Repository permissions: **Actions: Read-only**, **Metadata: Read-only** (the scaler reads queued jobs).
- Organization permissions: **Self-hosted runners: Read and write** (JIT registration).
- Where can it be installed: **Only on this account**. Create, note the **App ID**, then **Generate a
  private key** (it downloads a `.pem`).
- Install it on the org with **Only select repositories**: `books`, `hosted`, `management`. The
  installation id is the number at the end of the installation's settings URL.

Then upload the key, without printing it, and delete the download:

```bash
python3 ../../../app/scripts/creds.py azure-alethia -- ~/.alethia/bin/az-alethia \
  az keyvault secret set --vault-name kv-alethia-ci-runners --name github-app-private-key \
  --file ~/Downloads/<the .pem> -o none
rm ~/Downloads/<the .pem>
```

**Step 3: the runner job.** Set `github_app_id` and `github_app_installation_id` in
`terraform.tfvars` (they are not secrets), plan, read, apply. That adds one resource,
`azurerm_container_app_job.runner`.

**Step 4: the workflows.** Merge the per-repo PRs that switch `runs-on` to
`[self-hosted, alethia-private]`. Watch the first run:
`az containerapp job execution list -n caj-alethia-private-runner -g alethia-ci-runners -o table`.

## Rollback

- **Back to GitHub-hosted for one repo:** revert its workflow PR (`runs-on: ubuntu-latest`). Nothing on
  Azure needs to change.
- **Stop all runners, keep the setup:** comment out `github_app_id` in `terraform.tfvars`, plan and
  apply. Only the job is destroyed; queued jobs wait. Faster, without tofu:
  `az containerapp job delete -n caj-alethia-private-runner -g alethia-ci-runners` (the next apply
  recreates it).
- **Remove everything:** `tofu plan -destroy -out=tfplan`, read it, `tofu apply tfplan`. The Key Vault
  stays soft-deleted for 7 days (recoverable); `az keyvault purge --name kv-alethia-ci-runners` to
  free the name sooner. Delete the GitHub App in the org settings, which also invalidates its key.
- A leaked App key: revoke it under the App's *Private keys*, generate a new one, `az keyvault secret
  set` again. The job reads the versionless secret, so no apply is needed. Jobs pick it up within ~30
  minutes, or immediately on a re-apply.

## Files

| File | What |
|---|---|
| `main.tf` | Resource group, log workspace, Container Apps environment, identity, Key Vault, budget |
| `github.tf` | The `alethia-private` runner group and the private-only precondition |
| `runner-job.tf` | The event-driven Container Apps job and its KEDA scaler |
| `entrypoint.sh` | One runner's life: App key → JIT config → clean env → one job → exit |
| `checks.tftest.hcl` | Credential-free posture tests (CI): public repo refused, scale to zero, App auth, digest pin |
