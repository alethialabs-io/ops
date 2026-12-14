# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Loud invariants. A `check` WARNS (the plan still exits 0 with the message printed); what must be
# un-appliable is the provider's allowed_account_ids and the preconditions below.

check "session_is_the_alethia_management_account" {
  assert {
    condition = alltrue([
      data.aws_caller_identity.current.account_id == var.management_account_id,
      data.aws_organizations_organization.current.id == var.organization_id,
      data.aws_organizations_organization.current.master_account_id == var.management_account_id,
    ])
    error_message = "this session is in account ${data.aws_caller_identity.current.account_id}, organization ${data.aws_organizations_organization.current.id} (management ${data.aws_organizations_organization.current.master_account_id}); expected ${var.organization_id} managed by ${var.management_account_id}. Do not apply."
  }
}

check "cloudtrail_trusted_access_enabled" {
  assert {
    condition     = contains(data.aws_organizations_organization.current.aws_service_access_principals, "cloudtrail.amazonaws.com")
    error_message = "CloudTrail trusted access is not enabled in ${var.organization_id}; the organization trail will fail to create. Run README \"Apply\" step 1 first."
  }
}

check "identity_center_is_the_known_instance" {
  assert {
    condition     = endswith(local.sso_instance_arn, "/ssoins-6987761b2be4f8b3")
    error_message = "the Identity Center instance is ${local.sso_instance_arn}, not ssoins-6987761b2be4f8b3 (created 2026-12-05). Find out why before assigning anything."
  }
}

check "assigned_members_are_in_the_organization" {
  assert {
    condition = !var.assign_member_accounts || alltrue([
      for id in values(var.member_accounts) : contains(data.aws_organizations_organization.current.accounts[*].id, id)
    ])
    error_message = "assign_member_accounts is true but ${join(", ", [for id in values(var.member_accounts) : id if !contains(data.aws_organizations_organization.current.accounts[*].id, id)])} is not yet a member of ${var.organization_id}. Finish the transfer (TRANSFER-RUNBOOK.md) first."
  }
}
