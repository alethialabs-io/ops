# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Posture test for infra/alethia-org: plan-only and credential-free, the same harness as
# infra/backup-account/checks.tftest.hcl. The provider below REPLACES the stack's (no
# allowed_account_ids, nothing calls STS) and every data source that would call AWS is overridden
# with the organization as it was on 2026-12-05 (management account alone, members still in TOVR's).
#
#   cd infra/alethia-org && tofu init -backend=false && tofu test

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

variables {
  budget_alert_emails = ["alerts@example.com"]
  # budget.tf adopts alethia-card-guard with an import, which needs a real AWS read.
  import_card_guard = false
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "270587882865"
  }
}

override_data {
  target = data.aws_organizations_organization.current
  values = {
    id                            = "o-6cmzyqfdo3"
    master_account_id             = "270587882865"
    aws_service_access_principals = ["sso.amazonaws.com", "cloudtrail.amazonaws.com"]
    accounts                      = [{ id = "270587882865", arn = "", email = "", name = "alethia-prod", status = "ACTIVE" }]
  }
}

override_data {
  target = data.aws_ssoadmin_instances.this
  values = {
    arns               = ["arn:aws:sso:::instance/ssoins-6987761b2be4f8b3"]
    identity_store_ids = ["d-9967b37ed9"]
  }
}

override_data {
  target = data.aws_ssoadmin_permission_set.admin
  values = {
    arn = "arn:aws:sso:::permissionSet/ssoins-6987761b2be4f8b3/ps-0000000000000000"
  }
}

override_data {
  target = data.aws_identitystore_user.maintainer
  values = {
    user_id = "a3f4b8f2-b011-708f-24f6-ab86062c0c1e"
  }
}

run "pre_transfer_posture" {
  command = plan

  assert {
    condition     = aws_cloudtrail.org.is_organization_trail && aws_cloudtrail.org.is_multi_region_trail && aws_cloudtrail.org.enable_log_file_validation
    error_message = "the trail must be an organization, multi-Region trail with log-file validation."
  }

  assert {
    condition     = length(aws_ssoadmin_account_assignment.member_admin) == 0
    error_message = "no member assignment may be planned before transfer day."
  }

  assert {
    condition = (
      sort([for n in aws_budgets_budget.org.notification : tostring(n.threshold) if n.threshold_type == "ABSOLUTE_VALUE" && n.notification_type == "ACTUAL"]) == sort(["1", "10", "50"])
    )
    error_message = "the budget must alert on ACTUAL spend at USD 1, 10 and 50."
  }

  assert {
    condition     = aws_budgets_budget.org.name == "alethia-card-guard" && aws_budgets_budget.org.limit_amount == "5.0"
    error_message = "the stack adopts the existing alethia-card-guard budget (USD 5), it does not create another."
  }

  assert {
    condition     = one(aws_budgets_budget.org.cost_types).include_credit
    error_message = "the budget must be net of credits, so an alert means card money."
  }

  assert {
    condition     = strcontains(aws_s3_bucket_policy.trail.policy, "AWSLogs/o-6cmzyqfdo3/") && strcontains(aws_s3_bucket_policy.trail.policy, "trail/alethia-org-trail") && strcontains(aws_s3_bucket_policy.trail.policy, "aws:SecureTransport")
    error_message = "the trail bucket policy must admit only this trail, under the organization prefix, over TLS."
  }
}

run "assignments_wait_for_membership" {
  command = plan

  variables {
    assign_member_accounts = true
  }

  expect_failures = [check.assigned_members_are_in_the_organization]
}

run "post_transfer_assignments" {
  command = plan

  variables {
    assign_member_accounts = true
  }

  override_data {
    target = data.aws_organizations_organization.current
    values = {
      id                            = "o-6cmzyqfdo3"
      master_account_id             = "270587882865"
      aws_service_access_principals = ["sso.amazonaws.com", "cloudtrail.amazonaws.com"]
      accounts = [
        { id = "270587882865", arn = "", email = "", name = "alethia-prod", status = "ACTIVE" },
        { id = "556074788436", arn = "", email = "", name = "alethia-e2e", status = "ACTIVE" },
        { id = "604925221417", arn = "", email = "", name = "alethia-email", status = "ACTIVE" },
        { id = "450956683176", arn = "", email = "", name = "alethia-backup", status = "ACTIVE" },
      ]
    }
  }

  assert {
    condition     = toset([for a in aws_ssoadmin_account_assignment.member_admin : a.target_id]) == toset(["556074788436", "604925221417", "450956683176"])
    error_message = "after transfer, exactly the three members get the assignment."
  }
}

run "wrong_organization_is_loud" {
  command = plan

  override_data {
    target = data.aws_organizations_organization.current
    values = {
      id                            = "o-aaaaaaaaaa"
      master_account_id             = "111122223333"
      aws_service_access_principals = ["sso.amazonaws.com", "cloudtrail.amazonaws.com"]
      accounts                      = []
    }
  }

  expect_failures = [check.session_is_the_alethia_management_account]
}

run "missing_trusted_access_is_loud" {
  command = plan

  override_data {
    target = data.aws_organizations_organization.current
    values = {
      id                            = "o-6cmzyqfdo3"
      master_account_id             = "270587882865"
      aws_service_access_principals = ["sso.amazonaws.com"]
      accounts                      = [{ id = "270587882865", arn = "", email = "", name = "alethia-prod", status = "ACTIVE" }]
    }
  }

  expect_failures = [check.cloudtrail_trusted_access_enabled]
}
