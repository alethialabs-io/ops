<!--
SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
SPDX-License-Identifier: AGPL-3.0-only
-->

# Transfer runbook: alethia-e2e, alethia-email and alethia-backup into o-6cmzyqfdo3

The goal is to move the three Alethia member accounts out of TOVR's organization and into Alethia's
own (o-6cmzyqfdo3, management 270587882865). We use AWS's **direct transfer** (Organizations,
2025-11-19): the new organization invites each account and the account accepts. The account never
becomes standalone.

**Earliest day: 2026-12-12**, at or after the time of day the organization was created on 2026-12-05.
AWS refuses a transfer into an organization younger than seven days.

The order matters because of lockout. Without `member-trust` phase A, the only non-root way into the
three accounts after transfer would be gone (see [README](README.md), "Why member-trust has to run from
the TOVR side").

Who does each step: **[F]** = the founder (a root sign-in, a mailbox, or a decision as TOVR's owner).
**[O]** = an operator session (an agent or the founder). Every apply is `plan -out`, read, then
`apply` of that plan.

## Facts the steps rely on (AWS user guide, "Migrate an account to another organization")

- The invited account needs `organizations:LeaveOrganization`, because accepting moves it out of its
  current organization. **An SCP in the source organization that denies `organizations:LeaveOrganization`
  blocks the transfer**, even when IAM allows it. TOVR's `DenyLeaveAndCloseAccount`, attached at TOVR's
  root, is that SCP.
- Accepting may require a **one-time passcode sent to the invited account's primary (root) email**.
  Only the newest code works. For alethia-e2e and alethia-email that is a `borislav+…@tovr.eu`
  address today. For alethia-backup it is `borislav+aws-backup@alethialabs.io`.
- The **Seller of Record** of each account must match the destination organization's, or the move
  fails.
- A moved account lands in the new organization's root. Organization-level billing history stays with
  the old organization. Export what TOVR's books need first.
- `OrganizationAccountAccessRole` is not rewritten by a move.

## Before transfer day (by 2026-12-11)

**Status 2026-12-08:** P1–P4 and P6 DONE (P5 approved by the founder). Org o-6cmzyqfdo3 and Identity
Center ssoins-6987761b2be4f8b3 verified as recorded; the orphaned TOVR Identity Center roles were
already gone from 270587882865. CloudTrail trusted access enabled; `alethia-org-trail` logging; the
hand-made `alethia-card-guard` budget adopted (USD 1/10/50 actual, USD 5 forecast). member-trust
phase A applied (3 imported, 3 changed); `alethia-sso` assumes `OrganizationAccountAccessRole` in
all three members. The Activate credit amount and expiry are not exposed by any API: read them in
Billing → Credits. P7 DONE the same day: the three bootstrap admin roles now trust
`AWSReservedSSO_AdministratorAccess_d771aaef7c496775` (1 change each, applied with
`TF_VAR_management_profile=alethia-sso`) and are assumable from the portal session. P10 DONE
(read-only, TOVR management profile): TOVR's organization has one delegated administrator, a
TOVR account, for one service; none of 556074788436, 604925221417 or 450956683176 is a delegated
administrator, so nothing needs deregistering. Still open, all needing the founder: P8, P9, P11, P12.

| # | Who | Step |
|---|---|---|
| P1 | F | `aws sso login --profile alethia-sso`. The cached token had expired on 2026-12-08, so the read-only checks below could not run. |
| P2 | O | Read-only checks. Organization: `aws organizations describe-organization` must show o-6cmzyqfdo3, master 270587882865, FeatureSet ALL. `aws organizations list-accounts` must list only 270587882865. Identity Center: `aws sso-admin list-instances` must show ssoins-6987761b2be4f8b3 / d-9967b37ed9. Print the new admin role ARN with `aws iam list-roles --path-prefix /aws-reserved/ --query 'Roles[].Arn'`. Credits: Billing console → Credits (Cost Explorer does not show the amount or expiry). |
| P3 | F | Review and approve the `infra/alethia-org` plan (README "Apply" step 2: 11 to add). |
| P4 | O | Enable CloudTrail trusted access, then apply `infra/alethia-org` (README "Apply" steps 1 and 2). The trail and budget start covering 270587882865 at once, and the members join them on transfer. |
| P5 | F | Approve using TOVR's management profile **once**, for `member-trust` phase A. Phase A writes only to the three Alethia accounts' `OrganizationAccountAccessRole` trust. It changes nothing TOVR owns. |
| P6 | O | Apply `member-trust` phase A (README "Apply" step 3: 3 imports, 3 trust-policy changes). Then run the README's `sts assume-role` proof as `alethia-sso` for all three accounts. **Do not go further until all three print the member's ARN.** |
| P7 | O | Re-trust the bootstrap admin roles, so the ordinary apply path works again. In `infra/aws-e2e/bootstrap` (app repo), `infra/email-ses-account/bootstrap` and `infra/backup-account/bootstrap` (this repo), set `admin_principal_arns` in the local, gitignored `terraform.tfvars` to the NEW role ARN from P2. Then plan and apply each with `TF_VAR_management_profile=alethia-sso`, which works after P6. Expect 0 to add, 1 to change (the admin role's trust), 0 to destroy. |
| P8 | F | Check that the Seller of Record matches. Billing console → Account → "Seller of Record" (or the invoice entity) for 270587882865 and for one member. Both are expected to be AWS EMEA SARL. If they differ, stop: the move will fail. |
| P9 | F | Make sure you can receive mail at each member's root email (the OTP). Changing the two `@tovr.eu` roots to `@alethialabs.io` aliases **before** transfer is optional. After transfer, the new organization (all features) also allows it. |
| P10 | O | From TOVR's side, read-only: `aws organizations list-delegated-administrators`. None of the three accounts may be a delegated administrator. If one is, TOVR's IaC deregisters it first. |
| P11 | F (as TOVR) | Export TOVR's billing history and Cost Explorer reports covering the three accounts, for the intercompany line in the books (AWS usage TOVR paid for). |
| P12 | F (as TOVR) | Review [`proposals/tovr-scp-leave-exception.md`](proposals/tovr-scp-leave-exception.md) and have TOVR's IaC prepare (not yet apply) the exception. |

## Transfer day (2026-12-12 or later)

| # | Who | Step |
|---|---|---|
| T1 | F (as TOVR) | TOVR's IaC applies the SCP exception: `organizations:LeaveOrganization` is no longer denied for exactly the three Alethia accounts. `account:CloseAccount` stays denied. |
| T2 | O | Invite all three from the Alethia management account: `AWS_PROFILE=alethia-sso aws organizations invite-account-to-organization --target Id=<id>,Type=ACCOUNT --notes "Alethia org consolidation"` for 556074788436, 604925221417 and 450956683176. Record the three handshake ids. |
| T3 | F | Accept in each member account. Sign in to it (Alethia portal → `alethia-sso` → switch role to `OrganizationAccountAccessRole`, or root), open Organizations → Invitations, accept, and enter the OTP from that account's root mailbox. The CLI form is `aws organizations accept-handshake --handshake-id <h-…>` inside the member. If AWS asks for an OTP, use the console. |
| T4 | O | Verify: `AWS_PROFILE=alethia-sso aws organizations list-accounts` lists 4 ACTIVE accounts. TOVR's list no longer shows them. |
| T5 | F (as TOVR) | TOVR's IaC reverts the SCP exception. |
| T6 | O | `infra/alethia-org`: set `assign_member_accounts = true`, plan (expect **3 to add**: one `aws_ssoadmin_account_assignment` per member, and no check warning), have the founder approve it, apply. The portal then shows all four accounts. |
| T7 | O | `member-trust` phase B: set `trust_previous_management = false`, then plan and apply with `TF_VAR_base_profile=alethia-sso` (expect 0 imports, 3 to change, each trust down to 270587882865 only). TOVR's management account loses its way into Alethia's accounts. |
| T8 | O | Verify. Each member is reachable from the portal. CloudTrail objects appear under `AWSLogs/o-6cmzyqfdo3/<member id>/` within about 15 minutes. The next e2e nightly is green (it uses OIDC inside alethia-e2e and is unaffected by the move). The `alethia-email` SES sender still sends (account-level, unaffected). The next backup run writes to alethia-backup. |

### If something goes wrong

- **A transfer is refused** (SCP, Seller of Record, age): nothing moved. Fix the cause and invite again.
- **An account moved but `OrganizationAccountAccessRole` refuses `alethia-sso`**: P6 was skipped or did
  not apply. Use the account's root user (the founder), and repair the trust from the IAM console.
- **The portal does not show a member after T6**: the assignment is still provisioning (it takes up to
  a few minutes). `aws sso-admin list-account-assignments` shows its state.

## After transfer: follow-ups

1. ~~Delete the orphaned TOVR-IC roles in 270587882865~~ — already gone (checked 2026-12-08: the
   only `AWSReservedSSO_*` role there is `_d771aaef7c496775`, Alethia's).
2. **Root emails of alethia-e2e and alethia-email** → `@alethialabs.io` aliases (root sign-in, or the
   Organizations "root access management" for members once all features are on). [F]
3. **The weekly spend report would double-count AWS e2e.** After transfer the platform account is the
   payer, so its Cost Explorer sees every member. `scripts/spend-report/src/sources/aws.ts` sums it with
   the e2e reporter's own reading. Either filter the platform read to `LINKED_ACCOUNT=270587882865` or
   drop the e2e reader and turn on `groupByLinkedAccount`. Ship this in the same week as transfer.
4. **The `alethia-e2e-nightly` budget** (`infra/aws-oidc/e2e-budget.tf`) lives in 270587882865 with no
   filter. After transfer it measures the whole organization. Filter it to 556074788436, or delete it in
   favour of `alethia-org-monthly` plus the budget inside alethia-e2e.
5. **Prose that names the old layout**: `infra/aws-e2e/README.md` and `spend-reporter.tf` in the app repo
   say the e2e account shares "the same AWS Organization as" 270587882865 and that the management account
   "belongs to the organization, not to Alethia". Covered by the app PR that accompanies this one.
6. **Alethia SCPs**: deny-leave on members and a region lock on alethia-e2e (README "Not done here").
7. **Books**: the intercompany line for AWS usage TOVR paid before transfer (P11's export).
