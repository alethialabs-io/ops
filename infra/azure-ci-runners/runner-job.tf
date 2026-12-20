# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# The runners: an event-driven Container Apps job scaled by KEDA's `github-runner` scaler
# (https://learn.microsoft.com/azure/container-apps/tutorial-ci-cd-runners-jobs,
#  https://keda.sh/docs/latest/scalers/github-runner/). Every 30 s the scaler asks GitHub how many
# jobs in the listed private repos are queued for the alethia-private label and starts one
# execution per queued job, up to max_concurrent_runners. Nothing runs, and nothing bills, while
# the queue is empty.
#
# Authentication is the GitHub App "Alethia Private Runners" (no personal token anywhere): its key
# is a Key Vault secret, read by the runner identity and given to the scaler (appKey) and to the
# entrypoint (APP_KEY), which uses it once and drops it (entrypoint.sh).
#
# Not created until the App exists: set github_app_id and github_app_installation_id and upload the
# key first (README, "Turning it on"). Container Apps validates the Key Vault reference on create.

locals {
  runner_enabled = var.github_app_id != "" && var.github_app_installation_id != ""
  runner_labels  = ["self-hosted", "linux", "x64", var.runner_label]
}

resource "azurerm_container_app_job" "runner" {
  count = local.runner_enabled ? 1 : 0

  name                         = "caj-alethia-private-runner"
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  container_app_environment_id = azurerm_container_app_environment.this.id
  workload_profile_name        = "Consumption"

  replica_timeout_in_seconds = var.replica_timeout_seconds
  # A failed runner is not retried: GitHub requeues nothing onto a dead JIT runner, and the scaler
  # starts a fresh one for any job still queued.
  replica_retry_limit = 0

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.runner.id]
  }

  # Versionless reference, so a rotated key is picked up without an apply.
  secret {
    name                = "github-app-key"
    key_vault_secret_id = "${azurerm_key_vault.this.vault_uri}secrets/${local.app_key_secret_name}"
    identity            = azurerm_user_assigned_identity.runner.id
  }

  event_trigger_config {
    parallelism              = 1
    replica_completion_count = 1

    scale {
      min_executions              = 0
      max_executions              = var.max_concurrent_runners
      polling_interval_in_seconds = 30

      rules {
        name             = "github-runner"
        custom_rule_type = "github-runner"
        metadata = {
          githubAPIURL              = "https://api.github.com"
          owner                     = var.github_org
          runnerScope               = "org"
          repos                     = join(",", var.private_repositories)
          labels                    = var.runner_label
          targetWorkflowQueueLength = "1"
          applicationID             = var.github_app_id
          installationID            = var.github_app_installation_id
        }
        authentication {
          secret_name       = "github-app-key"
          trigger_parameter = "appKey"
        }
      }
    }
  }

  template {
    container {
      name    = "runner"
      image   = var.runner_image
      cpu     = var.runner_cpu
      memory  = var.runner_memory
      command = ["/bin/bash", "-c"]
      args    = [file("${path.module}/entrypoint.sh")]

      env {
        name        = "APP_KEY"
        secret_name = "github-app-key"
      }
      env {
        name  = "APP_ID"
        value = var.github_app_id
      }
      env {
        name  = "INSTALLATION_ID"
        value = var.github_app_installation_id
      }
      env {
        name  = "GH_ORG"
        value = var.github_org
      }
      env {
        name  = "RUNNER_GROUP_ID"
        value = github_actions_runner_group.private.id
      }
      env {
        name  = "RUNNER_LABELS"
        value = join(",", local.runner_labels)
      }
      env {
        name  = "IDLE_LIMIT_SECONDS"
        value = tostring(var.idle_limit_seconds)
      }
      env {
        name  = "GH_CLI_VERSION"
        value = var.gh_cli_version
      }
      env {
        name  = "GH_CLI_SHA256"
        value = var.gh_cli_sha256
      }
    }
  }

  tags = local.tags

  depends_on = [azurerm_key_vault_access_policy.runner]
}
