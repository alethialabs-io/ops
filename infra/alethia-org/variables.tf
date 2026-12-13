# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

variable "region" {
  description = "Home region: the CloudTrail bucket and the Identity Center instance (eu-central-1, single-Region)."
  type        = string
  default     = "eu-central-1"
}

variable "management_account_id" {
  description = "The Alethia organization's management (payer) account, alethia-prod. The provider refuses any other."
  type        = string

  validation {
    condition     = can(regex("^[0-9]{12}$", var.management_account_id))
    error_message = "management_account_id must be a 12-digit AWS account id."
  }
}

variable "organization_id" {
  description = "The Alethia organization (o-…). checks.tf asserts the session sees exactly this one, so the stack can never run against TOVR's."
  type        = string

  validation {
    condition     = can(regex("^o-[a-z0-9]{10,32}$", var.organization_id))
    error_message = "organization_id must look like o-xxxxxxxxxx."
  }
}

variable "member_accounts" {
  description = <<-EOT
    The Alethia member accounts still in TOVR's organization, by short name. They join this
    organization on transfer day (TRANSFER-RUNBOOK.md); until then nothing in this stack touches
    them, because Identity Center refuses an assignment on an account outside the organization.
  EOT
  type        = map(string)

  validation {
    condition     = alltrue([for id in values(var.member_accounts) : can(regex("^[0-9]{12}$", id))])
    error_message = "every member_accounts value must be a 12-digit AWS account id."
  }
}

variable "assign_member_accounts" {
  description = <<-EOT
    Creates the AdministratorAccess assignment for the maintainer on every member account. Leave
    false until `aws organizations list-accounts` in THIS organization lists all of them: Identity
    Center cannot assign an account that is not a member, so an early apply fails part-way.
    True since 2026-12-13: all three joined and the assignments were applied (runbook T6).
  EOT
  type        = bool
  default     = true
}

variable "identity_center_user_name" {
  description = "The Identity Center user who gets AdministratorAccess on every member account."
  type        = string
  default     = "borislav"
}

variable "admin_permission_set_name" {
  description = "The existing permission set (AWS-managed AdministratorAccess, PT8H) created 2026-12-05 by hand. Read, not managed here."
  type        = string
  default     = "AdministratorAccess"
}

variable "trail_name" {
  description = "Name of the organization trail."
  type        = string
  default     = "alethia-org-trail"
}

variable "trail_log_retention_days" {
  description = "Days a CloudTrail log object stays current before lifecycle expires it. 400 covers a full year plus a quarter of margin for an annual review."
  type        = number
  default     = 400

  validation {
    condition     = var.trail_log_retention_days >= 365
    error_message = "trail_log_retention_days must be at least 365: an audit trail shorter than a year cannot answer \"what happened last year\"."
  }
}

variable "monthly_budget_usd" {
  description = "alethia-card-guard's monthly limit, in USD, and its FORECASTED alert's absolute line. 5, as the budget was created on 2026-12-08."
  type        = number
  default     = 5
}

variable "budget_alert_thresholds_usd" {
  description = <<-EOT
    Absolute ACTUAL-spend alert thresholds, in USD, NET OF CREDITS (the budget includes credits, so
    spend the Activate credits cover does not count). Any alert therefore means money that would be
    charged to the card on file.
  EOT
  type        = list(number)
  default     = [1, 10, 50]
}

variable "budget_alert_emails" {
  description = "Who the budget emails. Personal addresses: set in the gitignored emails.auto.tfvars, never committed."
  type        = list(string)

  validation {
    condition     = length(var.budget_alert_emails) > 0
    error_message = "budget_alert_emails must name at least one address: a budget nobody hears is no budget."
  }
}

variable "import_card_guard" {
  description = "Adopt the existing alethia-card-guard budget with an import. Always true outside checks.tftest.hcl, which cannot read AWS."
  type        = bool
  default     = true
}
