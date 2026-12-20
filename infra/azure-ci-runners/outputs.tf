# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

output "key_vault_name" {
  description = "Where the GitHub App private key goes (README, \"Turning it on\")."
  value       = azurerm_key_vault.this.name
}

output "app_key_secret_name" {
  description = "The Key Vault secret name the job reads."
  value       = local.app_key_secret_name
}

output "runner_group_id" {
  description = "GitHub runner group the runners register into."
  value       = github_actions_runner_group.private.id
}

output "runner_job_enabled" {
  description = "False until github_app_id and github_app_installation_id are set."
  value       = local.runner_enabled
}

output "runs_on" {
  description = "What a private workflow puts in runs-on."
  value       = "[self-hosted, ${var.runner_label}]"
}
