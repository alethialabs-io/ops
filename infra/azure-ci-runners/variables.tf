# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

variable "location" {
  description = "Azure region. swedencentral is the only EU region the sponsored subscription can create in (westeurope refuses creates)."
  type        = string
  default     = "swedencentral"
}

variable "resource_group_name" {
  description = "The one resource group this stack owns. The subscription is shared, so it must carry Alethia's prefix."
  type        = string
  default     = "alethia-ci-runners"
  validation {
    condition     = startswith(var.resource_group_name, "alethia-")
    error_message = "The subscription is shared with another company: Alethia's resource groups are named alethia-*."
  }
}

variable "key_vault_name" {
  description = "Key Vault holding the GitHub App private key (globally unique, 3-24 chars)."
  type        = string
  default     = "kv-alethia-ci-runners"
}

variable "github_org" {
  description = "GitHub organization the runners register into."
  type        = string
  default     = "alethialabs-io"
}

variable "private_repositories" {
  description = "The ONLY repositories allowed to run on these runners. Every one must be private: the plan refuses a public one."
  type        = list(string)
}

variable "runner_group_name" {
  description = "Org runner group the runners register into."
  type        = string
  default     = "alethia-private"
}

variable "runner_label" {
  description = "The custom label workflows target: runs-on: [self-hosted, <label>]."
  type        = string
  default     = "alethia-private"
}

variable "github_app_id" {
  description = "App ID of the GitHub App 'Alethia Private Runners'. Empty until the App exists; the runner job is not created while it is empty."
  type        = string
  default     = ""
}

variable "github_app_installation_id" {
  description = "Installation ID of that App on the org. Empty until installed."
  type        = string
  default     = ""
}

variable "runner_image" {
  description = "The runner image, pinned by digest. Stock GitHub image; the entrypoint adds what the jobs need."
  type        = string
  validation {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", var.runner_image))
    error_message = "Pin the runner image by digest (…@sha256:<64 hex>), never by a moving tag."
  }
}

variable "runner_cpu" {
  description = "vCPU per runner. Over 1 vCPU gives the replica 8 GiB of ephemeral disk (4 GiB at 1 vCPU)."
  type        = number
  default     = 2
}

variable "runner_memory" {
  description = "Memory per runner; Consumption requires 2 GiB per vCPU."
  type        = string
  default     = "4Gi"
}

variable "max_concurrent_runners" {
  description = "Most runners alive at once. The cost ceiling is this times the per-runner rate."
  type        = number
  default     = 4
}

variable "replica_timeout_seconds" {
  description = "Hard stop for one runner (one job). The longest private job (books close) has a 45-minute timeout."
  type        = number
  default     = 3600
}

variable "idle_limit_seconds" {
  description = "A runner that has not been given a job within this many seconds exits, so a spare start costs minutes, not an hour."
  type        = number
  default     = 600
}

variable "gh_cli_version" {
  description = "GitHub CLI version the entrypoint installs (jobs call gh)."
  type        = string
}

variable "gh_cli_sha256" {
  description = "SHA-256 of gh_<version>_linux_amd64.tar.gz from that release's checksums file."
  type        = string
}

variable "monthly_budget_usd" {
  description = "Budget alert for this resource group, in USD (the subscription bills in USD)."
  type        = number
  default     = 25
}

variable "budget_start_date" {
  description = "First day of the budget's first month (RFC3339). Azure refuses a start before the current month."
  type        = string
  default     = "2026-12-01T00:00:00Z"
}

variable "budget_alert_emails" {
  description = "Who the budget mails. Set in the gitignored emails.auto.tfvars (this repo is public)."
  type        = list(string)
}
