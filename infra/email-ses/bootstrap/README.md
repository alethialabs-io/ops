<!--
SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
SPDX-License-Identifier: AGPL-3.0-only
-->

# infra/email-ses/bootstrap

The company half of the SES stack, in the Alethia platform account (**270587882865**,
`eu-central-1`). It moved here from the public repo in alethialabs-io/alethialabs#7970 (maintainer
ruling 2026-12-03); the self-host SES reference stack, `infra/email-ses` outside this directory,
stays public. Its retirement runbook, [`../RETIRE.md`](../RETIRE.md), moved here too. Same path, same state
(`alethia-tofu-state-270587882865` · `ses-bootstrap/terraform.tfstate`): never apply it from both
repos.

It owns:

- the account's **GitHub Actions OIDC provider**, which seven other roles trust;
- the shared **state bucket** `alethia-tofu-state-270587882865` that most of the account's stacks
  keep their state in;
- the retired SES pieces: the deploy role `alethia-ses-deployer`, the send policy on
  `alethia-ses-sender` and the `alethia-ses-smtp-gmail` user. [`RETIRE.md`](../RETIRE.md)
  step 3 destroys exactly these five resources with `-target`, from this directory.

**Never run an untargeted `tofu destroy` here**, and never an untargeted `tofu apply` once step 3 has
run: it would recreate the retired resources.

CI is validate-only (`.github/workflows/infra-email-ses-bootstrap.yml`): fmt, validate, tflint and
Trivy, no backend and no secrets.

## 1. Apply once (admin)

Apply it with an **admin/root identity** for `270587882865`:

```bash
cd infra/email-ses/bootstrap
cp backend.hcl.example backend.hcl
tofu init -backend-config=backend.hcl
tofu plan -out=tfplan      # read it before applying
tofu apply tfplan
tofu output -raw deployer_role_arn
```

To run the public main stack as that role, add your admin ARN to `admin_principal_arns` and assume
it, or use admin credentials directly. The public repo's CI no longer assumes the role, so the
hosted `alethia-ses-deployer` is retired in [`RETIRE.md`](../RETIRE.md) step 3.

## 2. SMTP credentials for Gmail "Send mail as" (reply *as* the addresses)

> Superseded on 2026-11-22 (alethialabs-io/alethialabs#7261): company mail is Google Workspace
> (`infra/cp-hetzner/mail.tf` in the public repo), and Gmail sends as these addresses natively with
> Google DKIM. The steps below describe the retired Cloudflare-forwarding setup.

Inbound to `support@`/`sales@`/… was handled by Cloudflare Email Routing. To *reply as* them, add them in Gmail as
"Send mail as" aliases that relay through **SES SMTP** — automated by
[`scripts/gmail-inbox/`](../../../scripts/gmail-inbox/README.md). SMTP needs a username +
password minted from the least-priv `alethia-ses-smtp-gmail` IAM user (created by
this stack, scoped to `ses:SendRawEmail` on the apex identity):

```bash
# SMTP username = the access key id; keep the secret to derive the password.
aws iam create-access-key --user-name alethia-ses-smtp-gmail

# SES SMTP password = HMAC of the secret key (region-specific). Node one-liner:
SECRET='<SecretAccessKey>' node -e '
  const {createHmac}=require("crypto");
  const sign=(k,m)=>createHmac("sha256",k).update(m,"utf8").digest();
  let s=sign("AWS4"+process.env.SECRET,"11111111");
  for (const p of ["eu-central-1","ses","aws4_request","SendRawEmail"]) s=sign(s,p);
  console.log(Buffer.concat([Buffer.from([0x04]),s]).toString("base64"));'
```

Then set `SES_SMTP_USER` (the `AccessKeyId`) + `SES_SMTP_PASSWORD` (the printed value) for
the Gmail script. Host/port are `email-smtp.eu-central-1.amazonaws.com:587` (STARTTLS).
Requires SES production access (the public stack's README §4) to email arbitrary recipients. (Console shortcut: SES →
*SMTP settings* → *Create SMTP credentials* also works, but mints its own broadly-scoped
IAM user rather than reusing the least-priv one above.)
