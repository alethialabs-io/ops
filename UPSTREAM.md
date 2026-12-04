# Where this repo's files came from

The hosted deploy was **copied, not moved**, from the public monorepo (#7971, cutover step 2 / P3).
Until cutover step 8 deletes them there, the public copies still run production; these do not.

- **repo:** `alethialabs-io/alethialabs`
- **branch:** `dev`
- **sha:** `60b0f8ff2111310581d31ee5de64535ea12bba08`
- **copied:** 2026-11-30

`scripts/ci/render-check.sh` reads the sha line above, so keep its exact form.

| Here | There | Changed |
|---|---|---|
| `deploy/prod/**` | `deploy/prod/**` | The backup units' `ExecStart` and `backup.sh`'s `ALETHIA_DIR` default point at `/opt/alethia-hosted`; the backup docs' paths follow. Everything else verbatim. |
| `deploy/analytics/**` | `deploy/analytics/**` | Verbatim. |
| `scripts/ci/assemble-env.sh` | `scripts/ci/deploy-console-assemble-env.sh` | Vault read, refusals and the `emit` block verbatim. It stops after writing the `.env` on the runner: no scp, no `git checkout` on the box, no `s3.json` (the base compose renders the SeaweedFS identity from `.env` at this sha). |
| `scripts/ci/check-deploy-required-keys.py` | same path | Reads `assemble-env.sh`. |
| `scripts/ci/check-email-provider-keys.sh` | same path | Verbatim. |
| `scripts/ci/deploy-roll.sh` | the REMOTE block of `deploy-console-assemble-env.sh` | Bundle over a tar stream into `/opt/alethia-hosted` instead of `git checkout`; web's image tags applied on the runner; pinned host key. Prune, GHCR login, pull/up, migrate-log dump, provenance, Caddy, cloudflared and the served-URL poll kept. |
| `scripts/deploy-failure-report.mjs` | same path | Wiring reads ops' `resolve` job instead of `changes`/`retag-unchanged`; SHA is the public sha; titles name the ops deploy. |
| `.github/workflows/deploy.yml` | jobs `deploy`, `smoke`, `report-failure` of `.github/workflows/deploy-console.yml` | Dispatched (`workflow_dispatch` only) with `console_sha` and optional console / console-hosted digests; deploys the console by digest and console-hosted in shadow mode (`scripts/ci/hosted-image.sh`); builds nothing; gated on `OPS_DEPLOY_ARMED`. |
| `.github/workflows/backup-box-setup.yml` | same path | `BOX_DIR=/opt/alethia-hosted/deploy/prod/backup`; host key must be pinned; in-flight check covers both deploys. |

New here (no public counterpart): `scripts/ci/{box-known-hosts,lib-box,fetch-web-tags,web-image-tags,env-digest,build-bundle,check-images,deploy-dry-run,render-check}.sh`,
`.github/workflows/{deploy-dry-run,ci}.yml`, `.mergify.yml`.

**Not copied, and still read from the public repo at the deployed sha:** the base
`docker-compose.yml` (fetched by `build-bundle.sh`), and the smoke
(`apps/console/scripts/e2e/post-deploy-smoke.ts` and its helpers, checked out by the `smoke` job).

When the public copies change before cutover step 8, port the change here and bump the sha above.

## Moved later: `infra/cp-hetzner` (cutover step 7, 2026-12-04)

| Here | There | Changed |
|---|---|---|
| `infra/cp-hetzner/**` | `infra/cp-hetzner/**` at public `main` `c48d6bd4f` (identical at `dev` `c1aba7528`) | Comments and README only: CI validates and the stack is applied by hand (README, "Applying"); same backend, same state, so nothing was migrated. |
| `.github/workflows/infra-cp-hetzner.yml` | same path | Validate-only. The public copy's `apply` job (`tofu apply -auto-approve` on push to `main`, then the `DEPLOY_HOST`/`TUNNEL_TOKEN` vault write-back) is not copied; the write-back is step 5 of the README's runbook. |
