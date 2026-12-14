<!--
SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
SPDX-License-Identifier: AGPL-3.0-only
-->

# PROPOSAL to TOVR: a temporary LeaveOrganization exception for the three Alethia accounts

**Status: proposal only.** This file changes nothing. TOVR's service control policy
`DenyLeaveAndCloseAccount` is owned by TOVR's IaC (a different company). The change below is for TOVR
to review, apply from its own repository, and revert. Alethia's tooling must not touch TOVR's
organization policies.

## Why

AWS's direct transfer moves a member account into another organization when that account accepts an
invitation. Accepting needs `organizations:LeaveOrganization`. AWS's user guide says an SCP in the source
organization that denies `organizations:LeaveOrganization` blocks the transfer, even when IAM allows it.
`DenyLeaveAndCloseAccount` is attached at TOVR's root, so it applies to every member, including these:

| Account | Id |
|---|---|
| alethia-e2e | 556074788436 |
| alethia-email | 604925221417 |
| alethia-backup | 450956683176 |

An OU cannot exempt them, because an SCP attached at the root is inherited by every OU. The exception
therefore has to be a condition inside the statement.

## The change (TOVR applies, transfer day T1; reverts at T5)

Split the statement so that **only** `organizations:LeaveOrganization` gains an account condition, and
`account:CloseAccount` (with anything else the statement denies) stays denied for everyone:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "DenyCloseAccount",
      "Effect": "Deny",
      "Action": ["account:CloseAccount"],
      "Resource": "*"
    },
    {
      "Sid": "DenyLeaveOrganizationExceptAlethiaTransfer",
      "Effect": "Deny",
      "Action": ["organizations:LeaveOrganization"],
      "Resource": "*",
      "Condition": {
        "StringNotEquals": {
          "aws:PrincipalAccount": ["556074788436", "604925221417", "450956683176"]
        }
      }
    }
  ]
}
```

Keep every other action and condition the current policy has. This sketch shows only the two actions
its name implies. TOVR's IaC should make the edit against the live document, not paste this.

In OpenTofu terms, TOVR's `aws_organizations_policy` for `DenyLeaveAndCloseAccount` gets the split
above for one apply, and the next apply reverts it. Expected plan both times: `0 to add, 1 to change,
0 to destroy` (the policy `content`).

## Window and revert

- Apply on transfer day, just before the invitations are accepted.
- Revert as soon as the three accounts are listed in o-6cmzyqfdo3. Once they have left, the condition
  matches nothing, so leaving it in place is harmless. Reverting keeps TOVR's policy as it was.
- Risk while it is applied: any principal inside those three accounts could leave TOVR's organization.
  That is the intended effect, and it is limited to accounts that are moving anyway.
