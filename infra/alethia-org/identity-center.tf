# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# The maintainer's AdministratorAccess on every Alethia member account, through the organization's
# Identity Center (ssoins-6987761b2be4f8b3, eu-central-1). The instance, the user and the permission
# set were created by hand on 2026-12-05 and are READ here, not managed: importing them would put the
# only way into the organization under a stack whose first plan nobody has read yet.
#
# Gated by var.assign_member_accounts (default false). Identity Center refuses an assignment on an
# account outside the organization, so these are created on transfer day, right after the three
# accounts accept (TRANSFER-RUNBOOK.md step T5). The assignment on 270587882865 itself already
# exists (made by hand) and is deliberately not adopted.

data "aws_ssoadmin_instances" "this" {}

locals {
  sso_instance_arn  = one(data.aws_ssoadmin_instances.this.arns)
  identity_store_id = one(data.aws_ssoadmin_instances.this.identity_store_ids)
}

data "aws_ssoadmin_permission_set" "admin" {
  instance_arn = local.sso_instance_arn
  name         = var.admin_permission_set_name
}

data "aws_identitystore_user" "maintainer" {
  identity_store_id = local.identity_store_id

  alternate_identifier {
    unique_attribute {
      attribute_path  = "UserName"
      attribute_value = var.identity_center_user_name
    }
  }
}

resource "aws_ssoadmin_account_assignment" "member_admin" {
  for_each = var.assign_member_accounts ? var.member_accounts : {}

  instance_arn       = local.sso_instance_arn
  permission_set_arn = data.aws_ssoadmin_permission_set.admin.arn
  principal_type     = "USER"
  principal_id       = data.aws_identitystore_user.maintainer.user_id
  target_type        = "AWS_ACCOUNT"
  target_id          = each.value
}
