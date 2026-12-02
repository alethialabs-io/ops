# The company estate stacks: where they came from (#7970)

The company's own estate stacks, their workflows and their scripts were **copied, not moved**, from
the public monorepo (alethialabs-io/alethialabs#7970, maintainer rulings 2026-11-30: a fresh copy
with no history rewrite, the OIDC trust cut over in two applies, the e2e cloud-account stacks stay
public). Until phase 2 deletes them there, the public copies still run; the copies here are
**disarmed** where running both would double something (below).

- **repo:** `alethialabs-io/alethialabs`
- **branch:** `dev`
- **sha:** `60b0f8ff2111310581d31ee5de64535ea12bba08`
- **copied:** 2026-11-30
- **re-verified:** 2026-12-02 against public `dev` at `507edab4d` — every moved path is identical
  there apart from the changes listed below and release-version bumps (`CHANGELOG.md`/`version`, and
  dependency bumps in `packages/email` / `packages/eslint-config`) that the vendored copies here do
  not track. The public `dev` side of the first trust apply (#8237) carries the same IaC edits as
  `infra/aws-oidc` and `infra/backup-account` here.

This file is separate from [`UPSTREAM.md`](UPSTREAM.md), which records the #7971 deploy copy and
whose sha line `scripts/ci/render-check.sh` reads.

## What was copied, at the same paths

| Here | Changed |
|---|---|
| `infra/aws-oidc/**` | `spend-reporter.tf`, `variables.tf`, `checks.tf`, `README.md`: the spend reporter trusts one subject per repo in `spend_reporter_github_repos` (both repos). The deploy, cli-release and e2e subjects in `main.tf` still name the public repo only: those workflows stay public. |
| `infra/backup-account/**` | `oidc.tf`, `variables.tf`, `terraform.tfvars`, `checks.tftest.hcl`, `README.md`: `backup-reader` and `drill-launcher` trust one subject per repo in the new `github_repos` (both repos). `github_repo` now only names what the drill instance clones (still the public repo), so the launch template does not change. |
| `infra/books-archive/**`, `infra/email-ses-account/**` | Verbatim. `books-archive` pins the books repo by id. |
| `infra/.gitignore`, `.tflint.hcl`, `.trivy.yaml`, `.trivyignore`, `.github/actions/iac-checks/`, `scripts/ci/tofu-test-retry-fetch.sh`, `scripts/ci/chart-fetch-network-errors.txt` | Verbatim. What the `infra-*.yml` validate jobs use. |
| `.github/workflows/infra-{aws-oidc,backup-account,books-archive,email-ses-account}.yml` | Verbatim. Validate-only, no secrets, no backend. |
| `.github/workflows/spend-report.yml` | The job needs `OPS_ESTATE_ARMED=true`. The GCP step prefers `SPEND_GCP_WIF_PROVIDER` (the report's own provider, `infra/gcp-e2e`) over `E2E_GCP_WIF_PROVIDER`, which admits only the public repo. (The same GCP change is in the public copy.) |
| `.github/workflows/backup-status.yml` + `scripts/backup-status-result.mjs` | The header, and the `measure` job runs on a schedule only when `OPS_ESTATE_ARMED=true`; a `workflow_dispatch` always runs (read-only), which is how the apply session proves `backup-reader`'s trust. Needs the variables `BACKUP_READER_ROLE_ARN` and `BACKUP_S3_BUCKET` here. The public programme ledger reads its artifacts through the CI App (Actions: read). |
| `.github/workflows/restore-drill.yml` | The `drill` job needs `OPS_ESTATE_ARMED=true`. The evidence is collected into a checkout of public `dev` and the PR is opened there with the App token; there is no `github.token` fallback, because this repo's token cannot open a PR in another repo. The tracking issue opens here. |
| `scripts/spend-report/**` | Verbatim, except `scripts/spend-report/README.md`'s GCP apply step (the new provider and `SPEND_GCP_WIF_PROVIDER`), and public #8544 ported ahead of its merge: `tsconfig.json`'s `include` covers `../../packages/email/src` so `pnpm start` (tsx) compiles the layout with the automatic JSX runtime (#8468, "React is not defined"), plus the `pnpm start` test in `tests/render.test.tsx`. |
| `scripts/gmail-inbox/**` | Verbatim, without `node_modules`. Not a workspace member. |
| `scripts/ops/restore-drill{,-ec2,-launch}.sh` | Verbatim except two shellcheck directives in `restore-drill.sh`: `deploy/selfhost/` exists only in the public clone the drill instance runs from. |
| `packages/{email,typescript-config,eslint-config}/**`, `.nvmrc` | Verbatim at the copy sha. What the spend report imports. These are vendored snapshots: the public repo's release bumps do not reach them. |

New here: `package.json`, `pnpm-workspace.yaml`, `pnpm-lock.yaml` (resolved for these members only,
with the public repo's overrides; `next` is a root dev dependency so `next-runtime-env`'s peer
resolves to the public repo's 16.4.6), `.gitignore`, `.github/actionlint.yaml`.

## Not moved yet: these stay in the public repo, which is authoritative for them

The first copy (commits up to `e574c57` on this PR's branch) also carried these. They were taken out
again on 2026-12-02, so that no stack exists in two repos while only one of them is real. Each is
still read by something that runs from the public repo, and moving it means changing that reader
first. That is follow-up work on #7970.

| Path (public repo) | What still reads it there |
|---|---|
| `infra/github/**` | `scripts/ci/check-required-checks.mjs`, a required CI guard, parses `infra/github/variables.tf` and `main.tf` against `ci.yml`, `.mergify.yml` and `release-gate.yml`. `workflow-health.yml` and `merge-signal-health.sh` also read it. |
| `infra/sandbox/**` + `infra-sandbox.yml` | `pnpm env:box` / `env:reap` (`scripts/env.sh`, `TF_DIR=$MAIN_CHECKOUT/infra/sandbox`), the `.claude` hooks, and `packages/core/compat/go_toolchain_test.go`. The box builds the public repo. The first copy's `infra-sandbox.yml` had to fetch the public `go.work` (commit `ecc349d`). |
| `infra/email-ses/**` + `infra-email-ses.yml` | The public self-host docs promise it (`apps/docs/content/docs/self-host/email.mdx`: "The OpenTofu stack in `infra/email-ses/` creates all of the SES pieces on this page"; `.env.example`), and `infra/README.md` calls it the self-host reference. Only its `bootstrap/` is company infrastructure: it owns the platform account's GitHub OIDC provider and the shared state bucket. Splitting the two is a maintainer decision. |
| `infra/e2e-issuer/**`, `apps/e2e-issuer/**`, `infra-e2e-issuer.yml`, `deploy-e2e-issuer.yml`, `packages/workload-identity` | The required `check-e2e-issuer-health.mjs --static` in public CI compares `apps/e2e-issuer/wrangler.jsonc` and `infra/e2e-issuer`'s hostname with the e2e stacks' tfvars. The e2e runs that use the issuer are the product's, and they stay public. |

## Not copied

Local state, plans, `.terraform/`, lock files, `output/`, `tmp/`, and every gitignored
`*.auto.tfvars` / `backend.hcl` (personal addresses, the box's addresses). Each stack's
`backend.hcl.example` names the SAME S3 state as before (`alethia-tofu-state-270587882865`), so an
init here reads and writes the state the public copy used. Never apply the same stack from both
repos.

## GitHub settings this repo carries

| Name | Kind | Where |
|---|---|---|
| `spend-report` | environment | Restricted to `main`. Must exist, restricted, BEFORE any trust names it. |
| `e2e-issuer` | environment | Restricted to `main`. Vars `ALLOWED_REPOSITORIES`, `ALLOWED_WORKFLOW_REFS`; secrets `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_API_TOKEN`. Unused until the issuer moves (above); kept so that move only has to add `SIGNING_KEYS_JSON`. |
| `SPEND_REPORTER_ROLE_ARN`, `SPEND_REPORTER_E2E_ROLE_ARN`, `SPEND_AZURE_CLIENT_ID`, `E2E_AZURE_TENANT_ID`, `E2E_AZURE_SUBSCRIPTION_ID` | variables | spend-report |
| `BACKUP_DRILL_LAUNCHER_ROLE_ARN`, `BACKUP_DRILL_LAUNCH_TEMPLATE_ID`, `BACKUP_BUCKET` | variables | restore-drill |
| `E2E_ISSUER_URL`, `E2E_ISSUER_GITHUB_AUDIENCE` | variables | unused until the issuer moves |
| `OPS_ESTATE_ARMED` | variable | **Unset.** `true` arms `spend-report` and the `restore-drill` drill job, and puts `backup-status` back on its schedule. |

Set since the first copy (2026-12-02 listing): `HCLOUD_TOKEN` (spend report), `TAP_APP_ID`,
`TAP_APP_PRIVATE_KEY` (restore drill's evidence PR). Every secret and variable the moved workflows read is
now set here; nothing is missing. The TAP App must be installed on this repo AND on the public repo for
the restore drill's evidence PR.

## This repo's OIDC subject

This repo was created after GitHub's immutable-subject change, so its tokens carry
`repo:alethialabs-io@293964056/ops@1477720266:…`, not `repo:alethialabs-io/ops:…`
(`gh api repos/alethialabs-io/ops/actions/oidc/customization/sub`). Every trust above names that form.

## The cutover

**Observed 2026-12-02 (read-only `aws iam get-role`):** `alethia-spend-reporter` in the platform
account (`infra/aws-oidc`) and in the e2e account (`infra/aws-e2e`) already trust both
`repo:alethialabs-io/alethialabs:environment:spend-report` and
`repo:alethialabs-io@293964056/ops@1477720266:environment:spend-report`, so those two applies of step 1
are done. `backup-reader` and `drill-launcher` (`infra/backup-account`) could not be read (the backup
account's SSO session had lapsed), and the Azure federated credential and the GCP WIF binding
(`infra/azure-e2e`, `infra/gcp-e2e`) were not checked: treat those as NOT applied until a plan says
"No changes".

1. **Apply 1 (both repos trusted)**: `infra/aws-oidc` (from here), `infra/backup-account` (from
   here), and from the public repo `infra/aws-e2e`, `infra/azure-e2e`, `infra/gcp-e2e`. Then set
   `SPEND_GCP_WIF_PROVIDER` / `SPEND_GCP_SA_EMAIL` here if the GCP reader is wanted.
2. Set the secrets above. Set `OPS_ESTATE_ARMED=true` here in the same sitting as the public copies
   of `spend-report.yml`, `restore-drill.yml` and `backup-status.yml` are deleted (the public #7970 PR).
3. **Apply 2 (ops only)**: drop `alethialabs-io/alethialabs` from `spend_reporter_github_repos` and
   `github_repos`, once each workflow here has passed on `main`. (`github_repo`, the repo the drill
   instance clones, stays the public one.)
