# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# member-trust: OrganizationAccountAccessRole in alethia-e2e, alethia-email and alethia-backup, made
# to trust the ALETHIA management account (270587882865) BEFORE those accounts leave TOVR's
# organization.
#
# WHY THIS IS THE LOCKOUT STEP. Organizations creates OrganizationAccountAccessRole in an account it
# creates, trusting the management account that created it. Moving the account to another
# organization does NOT rewrite that trust. The bootstrap admin roles (alethia-e2e-admin,
# alethia-email-admin, alethia-backup-admin) trust named Identity Center role ARNs in 270587882865
# that belonged to TOVR's Identity Center and are orphaned since 2026-12-05, so they admit nobody
# today. After transfer, without this stack, the only ways into the three accounts would be their
# root users.
#
# TWO PHASES (var.trust_previous_management):
#   A (true, applied BEFORE transfer, with TF_VAR_base_profile = TOVR's management profile — the
#     only principal the role admits today): trust BOTH management accounts. Nobody loses access
#     while the accounts move, whichever side completes first.
#   B (false, applied AFTER transfer with TF_VAR_base_profile = alethia-sso, which phase A made
#     possible): trust only 270587882865.
#
# The role is ADOPTED with `import` blocks; nothing is created or destroyed. Only
# assume_role_policy is set: the AdministratorAccess attachment is left exactly as Organizations
# made it (no managed_policy_arns / inline_policy arguments, so the provider does not manage them),
# and the providers carry NO default_tags, so the plan's only diff per account is the trust policy.
# prevent_destroy: removing this stack's state must never delete the account's way in.

locals {
  trusted_accounts = compact([
    var.new_management_account_id,
    var.trust_previous_management ? var.previous_management_account_id : "",
  ])
}

provider "aws" {
  alias   = "e2e"
  region  = var.region
  profile = var.base_profile
  assume_role {
    role_arn     = "arn:aws:iam::${var.e2e_account_id}:role/OrganizationAccountAccessRole"
    session_name = "alethia-org-member-trust"
  }
  allowed_account_ids = [var.e2e_account_id]
}

provider "aws" {
  alias   = "email"
  region  = var.region
  profile = var.base_profile
  assume_role {
    role_arn     = "arn:aws:iam::${var.email_account_id}:role/OrganizationAccountAccessRole"
    session_name = "alethia-org-member-trust"
  }
  allowed_account_ids = [var.email_account_id]
}

provider "aws" {
  alias   = "backup"
  region  = var.region
  profile = var.base_profile
  assume_role {
    role_arn     = "arn:aws:iam::${var.backup_account_id}:role/OrganizationAccountAccessRole"
    session_name = "alethia-org-member-trust"
  }
  allowed_account_ids = [var.backup_account_id]
}

# The same document for all three: AWS's own shape for this role (management account root, which
# delegates to that account's IAM), once per trusted management account.
data "aws_iam_policy_document" "org_access_trust" {
  statement {
    sid     = "OrganizationManagementAccounts"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]
    principals {
      type        = "AWS"
      identifiers = [for a in local.trusted_accounts : "arn:aws:iam::${a}:root"]
    }
  }
}

import {
  provider = aws.e2e
  to       = aws_iam_role.e2e
  id       = "OrganizationAccountAccessRole"
}

import {
  provider = aws.email
  to       = aws_iam_role.email
  id       = "OrganizationAccountAccessRole"
}

import {
  provider = aws.backup
  to       = aws_iam_role.backup
  id       = "OrganizationAccountAccessRole"
}

resource "aws_iam_role" "e2e" {
  provider           = aws.e2e
  name               = "OrganizationAccountAccessRole"
  assume_role_policy = data.aws_iam_policy_document.org_access_trust.json

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = contains(local.trusted_accounts, var.new_management_account_id)
      error_message = "the Alethia management account must always be trusted: dropping it is the lockout this stack exists to prevent."
    }
    precondition {
      condition     = !var.trust_previous_management || var.previous_management_account_id != null
      error_message = "phase A (trust_previous_management = true) needs TF_VAR_previous_management_account_id; without it the plan would drop the account that can reach this role today."
    }
  }
}

resource "aws_iam_role" "email" {
  provider           = aws.email
  name               = "OrganizationAccountAccessRole"
  assume_role_policy = data.aws_iam_policy_document.org_access_trust.json

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = contains(local.trusted_accounts, var.new_management_account_id)
      error_message = "the Alethia management account must always be trusted: dropping it is the lockout this stack exists to prevent."
    }
    precondition {
      condition     = !var.trust_previous_management || var.previous_management_account_id != null
      error_message = "phase A (trust_previous_management = true) needs TF_VAR_previous_management_account_id; without it the plan would drop the account that can reach this role today."
    }
  }
}

resource "aws_iam_role" "backup" {
  provider           = aws.backup
  name               = "OrganizationAccountAccessRole"
  assume_role_policy = data.aws_iam_policy_document.org_access_trust.json

  lifecycle {
    prevent_destroy = true
    precondition {
      condition     = contains(local.trusted_accounts, var.new_management_account_id)
      error_message = "the Alethia management account must always be trusted: dropping it is the lockout this stack exists to prevent."
    }
    precondition {
      condition     = !var.trust_previous_management || var.previous_management_account_id != null
      error_message = "phase A (trust_previous_management = true) needs TF_VAR_previous_management_account_id; without it the plan would drop the account that can reach this role today."
    }
  }
}

output "trusted_management_accounts" {
  description = "Which management accounts OrganizationAccountAccessRole trusts after this apply."
  value       = local.trusted_accounts
}
