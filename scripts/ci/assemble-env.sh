#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Read alethia/prod/env from the vault and assemble the box's `.env` ON THE RUNNER. Nothing here
# touches the box: shipping and rolling are scripts/ci/deploy-roll.sh, and comparing with the live
# file is scripts/ci/deploy-dry-run.sh.
#
# PROVENANCE. Copied from alethialabs-io/alethialabs `scripts/ci/deploy-console-assemble-env.sh` at
# the commit in UPSTREAM.md. The vault read, the refusals and the `emit` block are unchanged; what
# changed is the end of the file. The public script went on to scp the file, `git checkout` the
# public tree on the box, and roll. Here it stops after writing:
#
#   $OUT_DIR/env.deploy   the .env (umask 077). The web image-tag lines are applied afterwards by
#                         scripts/ci/web-image-tags.sh, on the runner, not on the box.
#   $OUT_DIR/box-host     DEPLOY_HOST (not a secret)
#   $OUT_DIR/box-tunnel-host   DEPLOY_SSH_TUNNEL_HOST, or empty (not a secret)
#   $OUT_DIR/box-tunnel-token  DEPLOY_SSH_ACCESS_CLIENT_ID and _SECRET, one per line (0600)
#   $OUT_DIR/app-url      PUBLIC_APP_URL or its default (not a secret)
#   ~/.ssh/deploy_key     DEPLOY_SSH_PRIVATE_KEY (0600), as the public deploy wrote it
#
# Two public-side steps are gone on purpose:
#   - deploy/seaweedfs/s3.json is no longer rendered. The base docker-compose.yml at the pinned
#     commit renders the SeaweedFS identity from .env itself (`configs: seaweedfs-identity`), and no
#     compose file there mounts s3.json.
#   - APPS_BUILT is not read here. The roll reads it (deploy-roll.sh).
#
# THE ENV CONTRACT. Everything comes from the environment, never from interpolation:
#
#   ASM_SECRET_ID, ASM_REGION   job env (literals)
#   IMAGE_TAG                   the PUBLIC commit being deployed (40 hex), from the dispatch payload
#   OUT_DIR                     where the outputs above are written (the job's $RUNNER_TEMP/…)
#   AWS_* credentials           exported by aws-actions/configure-aws-credentials (OIDC)
#
# Do not add a GitHub expression (dollar-double-brace) to this file. A new input is a new `env:`
# entry on the step. Never add `set -x`: this file holds the whole vault in a variable.
#
# deploy/prod/README.md calls the `emit` list below "the real gate": a vault key reaches the box only
# if a line here writes it. scripts/ci/check-deploy-required-keys.py reads the `[ -n "$X" ] || … exit 1`
# gates from this file.

set -euo pipefail
: "${ASM_SECRET_ID?ASM_SECRET_ID is not set — run this from a job of deploy.yml or deploy-dry-run.yml}"
: "${ASM_REGION?ASM_REGION is not set — run this from a job of deploy.yml or deploy-dry-run.yml}"
: "${IMAGE_TAG?IMAGE_TAG is not set — run this from a job of deploy.yml or deploy-dry-run.yml}"
: "${OUT_DIR?OUT_DIR is not set — run this from a job of deploy.yml or deploy-dry-run.yml}"
[[ "$IMAGE_TAG" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::IMAGE_TAG must be a full 40-hex commit of the public repo."; exit 1; }
mkdir -p "$OUT_DIR" && chmod 700 "$OUT_DIR"
json="$(aws secretsmanager get-secret-value --secret-id "$ASM_SECRET_ID" --region "$ASM_REGION" --query SecretString --output text)"
val() { printf '%s' "$json" | jq -r --arg k "$1" '.[$k] // ""'; }

HOST="$(val DEPLOY_HOST)"
[ -n "$HOST" ] || { echo "::error::DEPLOY_HOST not in $ASM_SECRET_ID yet — run infra-cp-hetzner (provision) first."; exit 1; }
APP_URL="$(val PUBLIC_APP_URL)"; APP_URL="${APP_URL:-https://alethialabs.io}"
SERVER_TYPE="$(val HCLOUD_SERVER_TYPE)"; SERVER_TYPE="${SERVER_TYPE:-cax21}"
PUBLIC_PHONE="$(val ALETHIA_PUBLIC_PHONE)"
[ -n "$PUBLIC_PHONE" ] || { echo "::error::ALETHIA_PUBLIC_PHONE is required for the production company-information surface."; exit 1; }
# Instance secrets docker-compose.yml references as `${NAME:?…}` (#6803). `emit` writes an absent
# vault key as an empty value, which compose would refuse on the box after the images are built;
# refusing here, and in the preflight through deploy/prod/required-vault-keys.txt, says so first.
# Only presence is checked; no value is printed.
REQ_DB_PASSWORD="$(val ALETHIA_DB_PASSWORD)"
[ -n "$REQ_DB_PASSWORD" ] || { echo "::error::ALETHIA_DB_PASSWORD is required: docker-compose.yml refuses to render without it."; exit 1; }
REQ_APP_DB_PASSWORD="$(val ALETHIA_APP_DB_PASSWORD)"
[ -n "$REQ_APP_DB_PASSWORD" ] || { echo "::error::ALETHIA_APP_DB_PASSWORD is required: docker-compose.yml refuses to render without it."; exit 1; }
REQ_CRED_ENCRYPTION_KEY="$(val ALETHIA_CRED_ENCRYPTION_KEY)"
[ -n "$REQ_CRED_ENCRYPTION_KEY" ] || { echo "::error::ALETHIA_CRED_ENCRYPTION_KEY is required: docker-compose.yml refuses to render without it."; exit 1; }
REQ_OPENFGA_DB_PASSWORD="$(val OPENFGA_DB_PASSWORD)"
[ -n "$REQ_OPENFGA_DB_PASSWORD" ] || { echo "::error::OPENFGA_DB_PASSWORD is required: docker-compose.yml refuses to render without it."; exit 1; }
REQ_STORAGE_ACCESS_KEY_ID="$(val ALETHIA_STORAGE_ACCESS_KEY_ID)"
[ -n "$REQ_STORAGE_ACCESS_KEY_ID" ] || { echo "::error::ALETHIA_STORAGE_ACCESS_KEY_ID is required: docker-compose.yml refuses to render without it."; exit 1; }
REQ_STORAGE_SECRET_ACCESS_KEY="$(val ALETHIA_STORAGE_SECRET_ACCESS_KEY)"
[ -n "$REQ_STORAGE_SECRET_ACCESS_KEY" ] || { echo "::error::ALETHIA_STORAGE_SECRET_ACCESS_KEY is required: docker-compose.yml refuses to render without it."; exit 1; }
# The Cloudflare Access verification the staff app performs (alethialabs-io/web: apps/admin, #7765),
# and the console repeats on the token the staff app forwards to its privacy routes
# (packages/platform/src/access-jwt.ts, #7951).
# With either value empty the admin app admits NOBODY in production, so an absent key is not a
# degraded admin but a locked-out one, and the staff support surface goes with it. Refused here and
# in the preflight, through deploy/prod/required-vault-keys.txt, before any image is built — the
# previous admin keeps serving until the vault holds both. Presence only; no value is printed.
REQ_CF_ACCESS_TEAM_DOMAIN="$(val CF_ACCESS_TEAM_DOMAIN)"
[ -n "$REQ_CF_ACCESS_TEAM_DOMAIN" ] || { echo "::error::CF_ACCESS_TEAM_DOMAIN is required: the staff app (admin) refuses every request in production without it."; exit 1; }
REQ_CF_ACCESS_AUD="$(val CF_ACCESS_AUD)"
[ -n "$REQ_CF_ACCESS_AUD" ] || { echo "::error::CF_ACCESS_AUD is required: the staff app (admin) refuses every request in production without it."; exit 1; }
unset REQ_DB_PASSWORD REQ_APP_DB_PASSWORD REQ_CRED_ENCRYPTION_KEY REQ_OPENFGA_DB_PASSWORD REQ_STORAGE_ACCESS_KEY_ID REQ_STORAGE_SECRET_ACCESS_KEY REQ_CF_ACCESS_TEAM_DOMAIN REQ_CF_ACCESS_AUD
# The transport, chosen in the VAULT so switching between SES and an SMTP relay is a vault edit and
# a redeploy, not a PR (infra/email-ses-account/README.md, "Rollback"). Unset means ses: hosted
# production sends from the alethia-email account. Hosted production accepts only ses and smtp;
# `resend` is refused by name (the transport was removed). packages/email throws in hosted mode for
# a named provider without credentials, but SES with only a region would fall back to the AWS
# default chain, which the box does not have, and fail at the first send instead.
#
# Each transport's keys are refused here only when it is selected, so they are NOT in
# deploy/prod/required-vault-keys.txt (that list is unconditional). The preflight job runs the same
# conditional check before any image is built: scripts/ci/check-email-provider-keys.sh.
MAIL_PROVIDER="$(val EMAIL_PROVIDER)"; MAIL_PROVIDER="${MAIL_PROVIDER:-ses}"
EMAIL_PROVIDER_JSON="$json" bash "$(dirname "$0")/check-email-provider-keys.sh"
# The exact SNS topic(s) the console's SES webhook accepts (apps/console/lib/email/ses-events-topic.ts).
# Not a secret. The default is the events topic infra/email-ses-account creates; its checks.tftest.hcl
# pins the same literal. Emitted whichever transport is selected, so the webhook is ready before
# the subscription exists.
# The SALES provider (apps/console/lib/billing/provider/select.ts). The console FAILS CLOSED on it:
# unset or unknown means no provider, and billing goes dark even with Stripe keys present. So it is
# defaulted HERE, to stripe — production's provider until the Paddle go-live switch — and a vault value
# (stripe | paddle) overrides it. Anything else is refused before the .env is written, because a typo
# would silently take billing down on deploy.
SALES_PROVIDER="$(val BILLING_PROVIDER)"; SALES_PROVIDER="${SALES_PROVIDER:-stripe}"
case "$SALES_PROVIDER" in
  stripe|paddle) ;;
  *) echo "::error::BILLING_PROVIDER must be stripe or paddle (got '$SALES_PROVIDER')."; exit 1 ;;
esac
# Connector auto-pairing (lib/connectors/pairing-server.ts): the keyless setup script hands the ids it
# created back to the open connect sheet. ON by default here (founder ruling 2026-12-29: on everywhere,
# minimum friction). Not a secret, so it lives in this tracked script, not the vault; a vault value
# overrides (anything but "true" switches it off: the sheet omits --pair, POST /api/connectors/pair 404s).
PAIRING_ENABLED="$(val ALETHIA_CONNECTOR_PAIRING_ENABLED)"; PAIRING_ENABLED="${PAIRING_ENABLED:-true}"
SES_TOPIC_ARNS="$(val ALETHIA_SES_EVENTS_TOPIC_ARNS)"
SES_TOPIC_ARNS="${SES_TOPIC_ARNS:-arn:aws:sns:eu-central-1:604925221417:alethia-ses-events}"

# Sender addresses — vault first, apex fallback. The fallback domain MUST be one the
# provider has verified; a subdomain here is rejected at send time, long after this job
# has reported success. See the note at the emit site below.
AUTH_FROM="$(val AUTH_EMAIL_FROM)"; AUTH_FROM="${AUTH_FROM:-Alethia <no-reply@alethialabs.io>}"
GENERAL_FROM="$(val EMAIL_FROM)"; GENERAL_FROM="${GENERAL_FROM:-Alethia <hello@alethialabs.io>}"

# SSH private key from the vault (never touches the runner env / logs), and nothing else is written
# outside OUT_DIR.
mkdir -p ~/.ssh && chmod 700 ~/.ssh
( umask 077; val DEPLOY_SSH_PRIVATE_KEY > ~/.ssh/deploy_key )
chmod 600 ~/.ssh/deploy_key
[ -s ~/.ssh/deploy_key ] || { echo "::error::DEPLOY_SSH_PRIVATE_KEY is not in $ASM_SECRET_ID."; exit 1; }
# Not secrets: the host and the public URL, for the box helpers and the served-URL poll.
printf '%s\n' "$HOST" > "$OUT_DIR/box-host"
# The tunnel route to the box (lib-box.sh): its hostname (not a secret, may be empty) and the
# Access service token (0600, inside the 0700 OUT_DIR, like env.deploy).
printf '%s\n' "$(val DEPLOY_SSH_TUNNEL_HOST)" > "$OUT_DIR/box-tunnel-host"
( umask 077; printf '%s\n%s\n' "$(val DEPLOY_SSH_ACCESS_CLIENT_ID)" "$(val DEPLOY_SSH_ACCESS_CLIENT_SECRET)" > "$OUT_DIR/box-tunnel-token" )
printf '%s\n' "$APP_URL" > "$OUT_DIR/app-url"

# Assemble .env on the runner. Internal service URLs (Postgres/SeaweedFS) come from the compose
# files, not here.
umask 077
emit() { printf '%s=%s\n' "$1" "$(val "${2:-$1}")"; }
{
  echo "NEXT_PUBLIC_APP_URL=$APP_URL"
  echo "BETTER_AUTH_URL=$APP_URL"
  echo "NEXT_PUBLIC_SITE_URL=$APP_URL"
  echo "NEXT_PUBLIC_LEGAL_URL=$APP_URL"
  # This IS the hosted control plane. Without it deploymentMode() defaults to "self-managed"
  # (lib/billing/config.ts), which hides the feedback widget and exposes self-managed runner /
  # fleet UI to customers. Constant here — the box is always hosted.
  echo "ALETHIA_DEPLOYMENT_MODE=hosted"
  emit ALETHIA_PUBLIC_PHONE
  emit BETTER_AUTH_SECRET
  # Stable Next.js Server Actions encryption key — shared by console/admin/marketing (one
  # .env, one env_file). Unset ⇒ random per build ⇒ "Server Action was not found" skew when
  # a page is open across a deploy. Generated once into the vault by bootstrap-secrets.sh.
  emit NEXT_SERVER_ACTIONS_ENCRYPTION_KEY
  emit CLI_JWT_SECRET
  # Auth brute-force rate-limit kill-switch (default on; set =0 in the vault to disable).
  # Emit so the disable path actually reaches the console.
  emit ALETHIA_AUTH_RATE_LIMIT
  emit ALETHIA_CRED_ENCRYPTION_KEY
  # config_snapshot authenticity HMAC (lib/runners/snapshot-sig.ts). Absent → signing off.
  emit ALETHIA_SNAPSHOT_HMAC_KEY
  # Credential-encryption key id (keyring) for ONLINE key rotation. Defaults to "1" if the
  # vault key is absent (secrets.ts falls back), so this emit is safe even when unset.
  emit ALETHIA_CRED_ENCRYPTION_KID
  # To ROTATE the credential key with no downtime: add the previous active key to the vault as
  # ALETHIA_CRED_ENCRYPTION_KEY_<oldkid>, add an `emit ALETHIA_CRED_ENCRYPTION_KEY_<oldkid>`
  # line here, set the new active key + bump ALETHIA_CRED_ENCRYPTION_KID, deploy, then run
  # `pnpm -C apps/console run db:reencrypt` on the box. Drop the retired key + its emit line once every
  # row has been re-encrypted. See lib/crypto/secrets.ts for the runbook + ordering.
  echo "ALETHIA_DB_USER=alethia"
  echo "ALETHIA_DB_NAME=alethia"
  emit ALETHIA_DB_PASSWORD
  emit ALETHIA_APP_DB_PASSWORD
  # The operator read role's password (alethia_readonly); migrate grants it LOGIN only when set.
  emit ALETHIA_READONLY_DB_PASSWORD
  emit OPENFGA_DB_PASSWORD
  emit ALETHIA_STORAGE_ACCESS_KEY_ID
  emit ALETHIA_STORAGE_SECRET_ACCESS_KEY
  echo "ALETHIA_STORAGE_AUTO_CREATE_BUCKETS=true"
  emit TUNNEL_TOKEN
  # PostHog — the all-in-one suite (analytics + replay + web vitals). One external project key;
  # host defaults to eu.i.posthog.com. When set, the console runs PostHog (leave Umami unset).
  emit NEXT_PUBLIC_POSTHOG_KEY
  emit NEXT_PUBLIC_POSTHOG_HOST
  # Structured logs → PostHog Logs over OTLP (lib/observability/otel.ts). Unset ⇒ emitted empty
  # ⇒ the logs provider never registers (the pino→OTel bridge stays a no-op). Endpoint is
  # https://eu.i.posthog.com/i/v1/logs; headers carry `Authorization=Bearer <phc_ project key>`.
  emit OTEL_EXPORTER_OTLP_LOGS_ENDPOINT
  emit OTEL_EXPORTER_OTLP_LOGS_HEADERS
  # --- Operability suite (the ~19-PR program). Every one is OFF unless its value is set in the
  # vault: unset ⇒ emitted empty ⇒ the code's gate treats it as disabled (like the AI keys /
  # analytics above). Without these lines the vault vars could never reach the box's .env, so
  # the whole suite would be un-enable-able in prod (the prod-env-emit-gaps trap). ---
  # Generic OTel collector seam and first-party operational controls. Hosted production does
  # not configure the dormant Sentry/GlitchTip adapter.
  emit OTEL_EXPORTER_OTLP_ENDPOINT
  emit OTEL_SERVICE_NAME
  emit ALETHIA_PLATFORM_ALERT_ORG_ID
  emit ALETHIA_LOG_LEVEL
  # Break-glass privileged-recovery surface — DEFAULT-OFF (404 unless ENABLED="true"): the master
  # switch, the operator allowlist (distinct from support staff), the CF-Access proxy secret, and
  # the orphan-clean arm flag (still 501 even when armed). State-surgery's runner arm flag +
  # ALETHIA_CANCEL_GRACE_SECONDS live in the runner's env, not the console .env.
  emit ALETHIA_BREAKGLASS_ENABLED
  emit BREAKGLASS_OPERATORS
  emit BREAKGLASS_ACCESS_PROXY_SECRET
  emit ALETHIA_BREAKGLASS_ORPHAN_CLEAN_ENABLED
  # Connector auto-pairing: defaulted to "true" above, a vault value overrides. The public Deploy
  # Console job emits the same line; without it here, arming this deploy would turn pairing off.
  echo "ALETHIA_CONNECTOR_PAIRING_ENABLED=$PAIRING_ENABLED"
  # Reconcile/GC tunables — safe code defaults (converge 5m; log 30d; fleet_actions 90d), set
  # only to override.
  emit ALETHIA_CONVERGE_MIN_AGE_MINUTES
  emit ALETHIA_JOB_LOG_RETENTION_DAYS
  emit ALETHIA_FLEET_ACTION_RETENTION_DAYS
  # Managed runner fleet is OFF by default (no warm Hetzner VMs billed when there
  # are no prod users). A non-"hcloud" value makes the in-app scaler a no-op
  # (getFleetProvider → ManualFleetProvider). Re-enable purely from the vault by
  # setting FLEET_PROVIDER=hcloud in alethia/prod/env — no code change/redeploy-PR needed.
  FLEET_PROVIDER_VAL="$(val FLEET_PROVIDER)"
  echo "FLEET_PROVIDER=${FLEET_PROVIDER_VAL:-manual}"
  echo "HCLOUD_TOKEN=$(val HCLOUD_FLEET_TOKEN)"   # runtime fleet token (not the CP token)
  emit FLEET_POOLS                                 # declarative warm-pool set → seedFleetPoolsFromEnv on boot
  emit HCLOUD_SSH_KEYS
  echo "HCLOUD_SERVER_TYPE=$SERVER_TYPE"
  echo "FLEET_RUNNER_IMAGE_TAG=latest"
  echo "FLEET_RUNNER_SLOTS=1"
  emit ALETHIA_RUNNER_BOOTSTRAP_TOKEN
  emit ALETHIA_CRON_SECRET
  # The public status page (#7148, packages/status + infra/status). The probe token is the bearer
  # status.alethialabs.io's Worker presents to /api/health for one boolean per component — the SAME
  # value infra/status binds as the Worker's STATUS_PROBE_TOKEN. The URL drives every status link
  # (sign-in line, sidebar, support hub, email footer); EMPTY HIDES THEM, so until the page is live
  # the vault leaves it unset and no link points at a host that does not answer.
  emit ALETHIA_STATUS_PROBE_TOKEN
  emit NEXT_PUBLIC_STATUS_URL
  emit RELEASE_API_SECRET
  # Workload-identity OIDC issuer signing key (lib/oidc/issuer.ts) — powers keyless Azure +
  # Alibaba federation. Auto-generated by bootstrap-secrets.sh; served via /api/oidc JWKS.
  emit ALETHIA_OIDC_SIGNING_KEY
  # Second, published-but-not-signing key set ONLY during a rotation (scripts/rotate-oidc-key.sh)
  # so the outgoing key keeps verifying in-flight assertions through the overlap. Empty otherwise.
  emit ALETHIA_OIDC_SIGNING_KEY_PREVIOUS
  # Signs the evidence receipt (packages/core/verify, SigningKeyFromEnv). Auto-generated by
  # bootstrap-secrets.sh. Absent, signing degrades SILENTLY: the apply still succeeds and
  # still attaches a receipt, but with algorithm:"none" — evidence that proves nothing.
  emit ALETHIA_RECEIPT_SIGNING_KEY
  # Evidence receipt Rekor anchoring (#885, lib/evidence/receipt-anchor.ts). The anchor key
  # (ECDSA-P256) is auto-generated by bootstrap-secrets.sh; the flag/URL/log-key are set in
  # the vault by the operator to enable + point at a log. All empty ⇒ anchoring stays off.
  emit ALETHIA_REKOR_ANCHOR_ENABLED
  emit ALETHIA_REKOR_URL
  emit ALETHIA_REKOR_LOG_PUBLIC_KEY
  emit ALETHIA_RECEIPT_ANCHOR_KEY
  emit GITHUB_CLIENT_ID
  emit GITHUB_CLIENT_SECRET
  emit GOOGLE_CLIENT_ID
  emit GOOGLE_CLIENT_SECRET
  # GitLab + Bitbucket go through the genericOAuth plugin; without these the
  # plugin isn't mounted and /api/auth/sign-in/oauth2 404s. Names match what
  # lib/config/auth.ts reads (GitLab = APPLICATION_ID, Bitbucket = KEY).
  emit GITLAB_APPLICATION_ID
  emit GITLAB_SECRET
  emit BITBUCKET_KEY
  emit BITBUCKET_SECRET
  # AWS is KEYLESS and issuer-direct (like GCP/Azure/Alibaba): the customer's IAM role trusts the
  # Alethia OIDC issuer (an IAM OIDC provider), so the console + runner federate straight in via
  # AssumeRoleWithWebIdentity with a minted assertion — no platform AWS account, no static key,
  # nothing to emit. Availability tracks the OIDC issuer (cloud-connect-setup.ts). Only AWS_REGION
  # is set (the SDK wants a default region for the global STS call).
  echo "AWS_REGION=us-east-1"
  # Azure is KEYLESS + customer-side (like GCP/AWS/Alibaba): the customer creates a
  # user-assigned managed identity in their own subscription (its client id stored per
  # connection), and the console + runner authenticate AS it via a minted OIDC assertion —
  # no platform Entra app, no tenant/secret, NOTHING to emit. Availability tracks the OIDC
  # issuer (cloud-connect-setup.ts).
  # Alibaba is KEYLESS + ACCOUNT-FREE: the console assumes the customer RAM role via
  # AssumeRoleWithOIDC with a minted assertion (issuer above) — Alethia holds no Alibaba
  # account / AccessKey, so nothing is emitted; availability tracks the OIDC issuer.
  # GCP needs NO separate secret either — the customer WIF pool trusts the Alethia issuer
  # directly, so the console/runner mint a subject token (audience alethia-gcp-wif). Availability
  # tracks the OIDC issuer (cloud-connect-setup.ts).
  # AI: direct-to-provider (no Vercel AI Gateway). OPENAI_API_KEY is only used for openai/*
  # model overrides (emit tolerates empty). The paid AI tiers (Plus/Max) stay dark until
  # STRIPE_PRICE_AI_* below are set.
  #
  # ⚠️ A KEY IS NO LONGER ENOUGH (#2373). isAiConfigured() FAILS CLOSED until each provider
  # in use also has its DPA, transfer mechanism, retention and no-training commitment
  # recorded — a prompt carries the customer's infrastructure and code, and it does not
  # leave the system until what happens to it is written down. These MUST be emitted: the
  # list is hard-coded, so a variable missing from it never reaches prod and the assistant
  # would be dark with no vault value able to turn it on.
  #
  # The values are PUBLISHED on /ai-transparency, so a placeholder in the vault becomes a
  # false public statement.
  emit ANTHROPIC_API_KEY
  emit OPENAI_API_KEY
  emit ALETHIA_AI_ANTHROPIC_DPA
  emit ALETHIA_AI_ANTHROPIC_TRANSFER
  emit ALETHIA_AI_ANTHROPIC_RETENTION
  emit ALETHIA_AI_ANTHROPIC_NO_TRAINING
  emit ALETHIA_AI_OPENAI_DPA
  emit ALETHIA_AI_OPENAI_TRANSFER
  emit ALETHIA_AI_OPENAI_RETENTION
  emit ALETHIA_AI_OPENAI_NO_TRAINING
  # The free-AI kill switch and the free tier's platform-wide daily ceiling (apps/console/lib/abuse/,
  # docs/ops/incident-response-runbook.md §7.2). Written ONLY when the vault holds a non-empty value,
  # so an absent key stays absent from the box's .env and the console's own default applies: not
  # paused, and the ceiling in lib/abuse/limits.ts. (An empty value also reads as the default today —
  # isFreeAiSwitchedOff and parseAbuseLimitOverride both ignore it — but absent does not depend on
  # that staying true.) Optional, so NOT in deploy/prod/required-vault-keys.txt.
  [ -z "$(val ALETHIA_FREE_AI_PAUSED)" ] || emit ALETHIA_FREE_AI_PAUSED
  [ -z "$(val ALETHIA_FREE_AI_GLOBAL_DAILY_CREDITS)" ] || emit ALETHIA_FREE_AI_GLOBAL_DAILY_CREDITS
  emit STRIPE_SECRET_KEY
  emit STRIPE_WEBHOOK_SECRET
  emit NEXT_PUBLIC_STRIPE_PUBLISHABLE_KEY
  emit STRIPE_PRICE_PRO
  # Metered (usage-based) prices for managed-runner minutes — without these the usage is
  # metered but never charged through Stripe (lib/billing/config.ts meterPriceIdForPlan).
  emit STRIPE_PRICE_METER_PRO
  emit STRIPE_PRICE_METER_ENTERPRISE
  # Standalone AI subscription prices — unset ⇒ AI Plus/Max stay dark (AI Free needs none).
  emit STRIPE_PRICE_AI_PLUS
  emit STRIPE_PRICE_AI_MAX
  # Stripe Tax toggle — emit so the vault can flip automatic_tax on WITHOUT editing this
  # workflow. Unset ⇒ emitted empty ⇒ isStripeTaxEnabled() false (lib/billing/config.ts),
  # so tax stays off. Set STRIPE_TAX_ENABLED=true in the vault ONLY after the Stripe
  # account's Tax origin + registrations are configured, else Checkout errors on session create.
  emit STRIPE_TAX_ENABLED
  # The sales provider, validated above (defaults to stripe). Existing subscriptions keep following
  # their own row's provider whatever this says.
  echo "BILLING_PROVIDER=$SALES_PROVIDER"
  # Paddle Billing (merchant of record). Emitted empty until the vault holds them; an empty
  # PADDLE_API_KEY means Paddle is not configured (lib/billing/paddle/config.ts). When set, the key
  # prefix, PADDLE_ENVIRONMENT and the client token must agree or the console refuses the config.
  emit PADDLE_ENVIRONMENT
  emit PADDLE_API_KEY
  emit PADDLE_WEBHOOK_SECRET
  emit NEXT_PUBLIC_PADDLE_CLIENT_TOKEN
  emit PADDLE_PRICE_PRO
  emit PADDLE_PRICE_AI_PLUS
  emit PADDLE_PRICE_AI_MAX
  emit PADDLE_PRODUCT_RUNNER_MINUTES
  emit PADDLE_PRODUCT_AI_CREDITS
  # 1 turns on the Paddle overage sweeper (lib/billing/paddle/overage-sweeper.ts); empty = off.
  emit ALETHIA_PADDLE_OVERAGE_SWEEP
  # 1 turns on the daily Paddle transaction-mirror backfill (lib/billing/events/backfill.ts); empty = off.
  emit ALETHIA_PADDLE_TRANSACTION_BACKFILL
  # Transactional email: the vault-selected transport (ses unless the vault says smtp; validated
  # above). Both transports' keys are emitted so the two stay one vault edit apart. The SES ones
  # are the alethia-email account's (infra/email-ses-account); the SMTP ones are empty unless the
  # vault holds a relay, which the app ignores under EMAIL_PROVIDER=ses.
  echo "EMAIL_PROVIDER=$MAIL_PROVIDER"
  emit ALETHIA_SES_REGION
  emit ALETHIA_SES_ACCESS_KEY_ID
  emit ALETHIA_SES_SECRET_ACCESS_KEY
  emit ALETHIA_SES_AUTH_CONFIG_SET
  emit ALETHIA_SES_GENERAL_CONFIG_SET
  emit SMTP_HOST
  emit SMTP_PORT
  emit SMTP_USER
  emit SMTP_PASS
  emit SMTP_SECURE
  echo "ALETHIA_SES_EVENTS_TOPIC_ARNS=$SES_TOPIC_ARNS"
  # Support: staff Slack ping on a new case/reply (lib/support/slack-notify.ts). Unset → no-op.
  emit SUPPORT_SLACK_WEBHOOK_URL
  # Admin staff dashboard @ admin.alethialabs.io (source in the private alethialabs-io/web
  # repo; it runs on this box from this .env): the staff allowlist, the Cloudflare Access team
  # domain + application AUD the app verifies the Access token against (both empty ⇒ admin
  # admits nobody in production), and the console URL its case deep-links target.
  # COMPOSE_PROFILES activates the profiled `admin` service on the box (docker compose reads it
  # from this .env).
  emit SUPPORT_STAFF_EMAILS
  emit CF_ACCESS_TEAM_DOMAIN
  emit CF_ACCESS_AUD
  echo "NEXT_PUBLIC_CONSOLE_URL=$APP_URL"
  echo "COMPOSE_PROFILES=admin"
  # Platform-operator plane (Enterprise onboarding, the staff app's /orgs → console internal
  # routes). The dedicated provisioning bearer is [auto] (bootstrap-secrets.sh, NOT the cron
  # secret); the operator + system-user are the maintainer's own account (const, not
  # secrets); the Stripe Product for enterprise line items comes from the vault ([ext]).
  emit PLATFORM_PROVISION_SECRET
  echo "PLATFORM_ADMIN_EMAILS=borislav@alethialabs.io"
  echo "PLATFORM_SYSTEM_USER_EMAIL=borislav@alethialabs.io"
  emit STRIPE_ENTERPRISE_PRODUCT_ID
  # SENDER ADDRESSES COME FROM THE VAULT. They used to be hardcoded here, on two
  # SUBDOMAINS (no-reply@auth. and hello@mail.), and that silently broke every send:
  # the provider of the day (Resend, since removed) verified each domain SEPARATELY, so
  # mail from an unverified subdomain was rejected at the provider, after the deploy
  # reported success.
  #
  # Hardcoding them here also meant the vault's own AUTH_EMAIL_FROM / EMAIL_FROM were dead
  # values that DISAGREED with what shipped (no-reply@ vs hello@) — two sources of truth,
  # one of them inert and neither obviously so.
  #
  # Vault-driven with an apex fallback (the same `${X:-default}` shape this job already
  # uses for PUBLIC_APP_URL and HCLOUD_SERVER_TYPE). The alethia-email SES identity is the
  # apex (infra/email-ses-account/identity.tf), so the apex fallback is a verified sender.
  echo "AUTH_EMAIL_FROM=$AUTH_FROM"
  echo "EMAIL_FROM=$GENERAL_FROM"
  echo "ALETHIA_IMAGE_TAG=$IMAGE_TAG"
  # No ALETHIA_ADMIN_IMAGE_TAG here: this repo no longer builds the admin image. Its tag is
  # whatever alethialabs-io/web last shipped, read from the box's admin.image.env and applied on
  # the runner by scripts/ci/web-image-tags.sh.
  # The marketing and blog images' tags, the same way and for the same reason (#7969): both apps
  # are moving to alethialabs-io/web, whose deploy records its tags in marketing.image.env and
  # blog.image.env on the box. Until a file is there, this deploy's own tag stands, which is
  # exactly what both services ran before they had a variable of their own.
  echo "ALETHIA_MARKETING_IMAGE_TAG=$IMAGE_TAG"
  echo "ALETHIA_BLOG_IMAGE_TAG=$IMAGE_TAG"
} > "$OUT_DIR/env.deploy"

echo "assembled $(grep -c '=' "$OUT_DIR/env.deploy") .env line(s) for $IMAGE_TAG (names and values not printed)"
