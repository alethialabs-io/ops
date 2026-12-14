<!--
SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
SPDX-License-Identifier: AGPL-3.0-only
-->

# alethia-org

Alethia's own AWS Organization: **o-6cmzyqfdo3**, management (payer) account **alethia-prod
270587882865**, Identity Center `ssoins-6987761b2be4f8b3` (eu-central-1, portal
`d-9967b37ed9.awsapps.com/start`). alethia-prod left TOVR's organization on 2026-12-05 and created this
one the same day. The AWS Activate credits were issued to 270587882865 on 2026-12-08.

The other three Alethia accounts are still members of TOVR's organization and move here on transfer
day, **no earlier than 2026-12-12** (AWS refuses a transfer into an organization younger than seven
days). The order and the lockout risk are in [`TRANSFER-RUNBOOK.md`](TRANSFER-RUNBOOK.md).

| Account | Id | Today |
|---|---|---|
| alethia-prod | 270587882865 | management of o-6cmzyqfdo3 |
| alethia-e2e | 556074788436 | member of TOVR's organization |
| alethia-email | 604925221417 | member of TOVR's organization |
| alethia-backup | 450956683176 | member of TOVR's organization |

CI only validates these stacks. An operator applies them.

## Two stacks

| Stack | Applied with | What |
|---|---|---|
| `.` | `AWS_PROFILE=alethia-sso` | The organization trail (`cloudtrail.tf`, `kms.tf`), the payer budget `alethia-card-guard` (`budget.tf`, adopted by import), and the maintainer's AdministratorAccess assignment on each member account (`identity-center.tf`, off until transfer day). |
| `member-trust/` | backend: `alethia-sso`; providers: `TF_VAR_base_profile` | `OrganizationAccountAccessRole` in each member, adopted with `import` and made to trust 270587882865. **Before transfer the base profile can only be TOVR's management account**, because that role trusts nothing else today. |

### Why member-trust has to run from the TOVR side

Organizations created the three members from TOVR's management account, so each
`OrganizationAccountAccessRole` trusts that account only, and a transfer does not rewrite it. The
bootstrap admin roles (`alethia-e2e-admin`, `alethia-email-admin`, `alethia-backup-admin`) trust named
Identity Center role ARNs in 270587882865, but those ARNs belong to TOVR's Identity Center
(`AWSReservedSSO_AdministratorAccess_b4a018cf04975b96`, read from the e2e bootstrap's local tfvars). That
role stopped working on 2026-12-05. So today the only non-root way into the three accounts is TOVR's
management account. Phase A of `member-trust/` uses that access once, to add 270587882865 to the
trust. Phase B, after transfer, runs as `alethia-sso` and removes TOVR's account.

Nothing here changes any TOVR-owned resource. The member accounts and their roles are Alethia's; only
the credentials used to reach them in phase A are TOVR's. TOVR's SCP is TOVR's, and the change it
needs is a proposal only: [`proposals/tovr-scp-leave-exception.md`](proposals/tovr-scp-leave-exception.md).

## Apply

**Status 2026-12-08: steps 1–3 are APPLIED** (trusted access on, trail logging, card-guard adopted,
member-trust phase A applied and proven). Pre-transfer, in this order. Each apply is `plan -out`, read, then `apply` of that plan.

```bash
cd infra/alethia-org
cp backend.hcl.example backend.hcl
# emails.auto.tfvars: budget_alert_emails = ["…"]   (gitignored)
export AWS_PROFILE=alethia-sso

# 1. CloudTrail trusted access. The API does not enable it for you; checks.tf warns while it is off.
#    Additive, one service principal. Not managed by tofu on purpose (cloudtrail.tf).
aws organizations list-aws-service-access-for-organization
aws organizations enable-aws-service-access --service-principal cloudtrail.amazonaws.com

# 2. The trail, its key and bucket, and the budget.
tofu init -backend-config=backend.hcl
tofu plan -out=tfplan
#   first apply (2026-12-08): 1 to import, 10 to add, 1 to change, 0 to destroy
#   (import of alethia-card-guard + its USD 10/50 alerts; kms key + alias, bucket + ownership +
#    public-access-block + versioning + encryption + lifecycle + policy, trail). Now: no changes.
tofu apply tfplan

# 3. member-trust phase A (TOVR management profile, once).
cd member-trust
cp backend.hcl.example backend.hcl
tofu init -backend-config=backend.hcl
TF_VAR_base_profile=<TOVR management profile> TF_VAR_previous_management_account_id=<TOVR management id> \
  tofu plan -out=tfplan
#   expect: 3 to import, 0 to add, 3 to change, 0 to destroy. Each change is ONLY
#   assume_role_policy: Principal.AWS goes from the TOVR root to [TOVR root, 270587882865 root].
#   Stop if the plan touches anything else (tags, managed_policy_arns, max_session_duration).
TF_VAR_base_profile=<TOVR management profile> TF_VAR_previous_management_account_id=<TOVR management id> \
  tofu apply tfplan
```

Then prove the new path before transfer day. Each of these must print the member's account id:

```bash
for a in 556074788436 604925221417 450956683176; do
  AWS_PROFILE=alethia-sso aws sts assume-role \
    --role-arn arn:aws:iam::$a:role/OrganizationAccountAccessRole \
    --role-session-name alethia-org-proof --query AssumedRoleUser.Arn --output text
done
```

Transfer-day and post-transfer steps (assignments, phase B) are in the runbook.

## Cost

About USD 1/month for the KMS key plus KMS and S3 request charges, all on credits. The first copy of
management events is free. The budget is adopted, not added, so the account stays at two (free)
budgets. Nothing here runs compute.

## Not done here

- **A log-archive account.** The trail bucket sits in the management account. A dedicated log-archive
  account with Object Lock is the stronger control and a later step.
- **Alethia SCPs.** For example deny `organizations:LeaveOrganization` on members, and a region lock
  on alethia-e2e (infra/aws-e2e "Not moved by this stack"). These become possible once the members are
  here. Add them after transfer, not before: a deny-leave SCP here does not block anything until then.
- **Adopting the Identity Center instance, user and permission set.** They were made by hand and
  are read here as data, so this stack's first plan cannot put the only way in at risk.
