# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

variable "region" {
  description = "STS region for the providers. IAM is global."
  type        = string
  default     = "eu-central-1"
}

variable "base_profile" {
  description = <<-EOT
    The LOCAL AWS CLI profile whose credentials assume OrganizationAccountAccessRole in each member.
    Before transfer day that can only be the CURRENT organization's management account (TOVR's):
    the role trusts nothing else yet. After transfer, and after phase A, it is
    `alethia-sso`. No default and never committed: before transfer it names another company's
    local configuration. Pass it as TF_VAR_base_profile.
  EOT
  type        = string

  validation {
    condition     = length(trimspace(var.base_profile)) > 0
    error_message = "base_profile must name a local AWS CLI profile."
  }
}

variable "e2e_account_id" {
  description = "alethia-e2e."
  type        = string
}

variable "email_account_id" {
  description = "alethia-email."
  type        = string
}

variable "backup_account_id" {
  description = "alethia-backup."
  type        = string
}

variable "new_management_account_id" {
  description = "The Alethia organization's management account (alethia-prod). Always trusted."
  type        = string
}

variable "previous_management_account_id" {
  description = <<-EOT
    The organization management account that created the members and is trusted today (TOVR's).
    Required while trust_previous_management is true; unused after. Not committed, because it is
    another company's account: pass it as TF_VAR_previous_management_account_id.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.previous_management_account_id == null || can(regex("^[0-9]{12}$", var.previous_management_account_id))
    error_message = "previous_management_account_id must be a 12-digit AWS account id."
  }
}

variable "trust_previous_management" {
  description = <<-EOT
    Phase A (true): the role trusts BOTH management accounts, so neither side is locked out while
    the accounts move. Phase B (false, after transfer and after alethia-sso has assumed the role in
    all three accounts): only the Alethia management account. Phase B since 2026-12-13 (runbook T7).
  EOT
  type        = bool
  default     = false
}
