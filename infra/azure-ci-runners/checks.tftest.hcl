# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# The posture test for infra/azure-ci-runners: the walls that keep public repositories off the
# self-hosted runners, and the runner job's shape. Plan-only and credential-free: both providers are
# mocked and the repository lookups are overridden, so nothing calls Azure or GitHub.
#
#   cd infra/azure-ci-runners && tofu init -backend=false && tofu test
# Run in CI by .github/workflows/infra-azure-ci-runners.yml.

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      tenant_id       = "00000000-0000-0000-0000-000000000001"
      object_id       = "00000000-0000-0000-0000-000000000002"
      subscription_id = "00000000-0000-0000-0000-000000000003"
      client_id       = "00000000-0000-0000-0000-000000000004"
    }
  }
  mock_resource "azurerm_key_vault" {
    defaults = {
      id        = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/alethia-ci-runners/providers/Microsoft.KeyVault/vaults/kv-alethia-ci-runners"
      vault_uri = "https://kv-alethia-ci-runners.vault.azure.net/"
    }
  }
  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/alethia-ci-runners/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-alethia-ci-runner"
      principal_id = "00000000-0000-0000-0000-000000000005"
    }
  }
  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/alethia-ci-runners/providers/Microsoft.OperationalInsights/workspaces/log-alethia-ci-runners"
    }
  }
  mock_resource "azurerm_container_app_environment" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/alethia-ci-runners/providers/Microsoft.App/managedEnvironments/cae-alethia-ci-runners"
    }
  }
  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000003/resourceGroups/alethia-ci-runners"
    }
  }
}

mock_provider "github" {
  mock_data "github_repository" {
    defaults = {
      visibility = "private"
      repo_id    = 1
    }
  }
  mock_resource "github_actions_runner_group" {
    defaults = {
      id = "42"
    }
  }
}

variables {
  budget_alert_emails = ["ops@example.invalid"]
}

run "runner_group_admits_only_the_listed_private_repos" {
  command = plan

  assert {
    condition     = github_actions_runner_group.private.visibility == "selected"
    error_message = "The runner group must admit selected repositories only, never all."
  }
  assert {
    condition     = github_actions_runner_group.private.allows_public_repositories == false
    error_message = "The runner group must refuse public repositories."
  }
  assert {
    condition     = toset(keys(data.github_repository.allowed)) == toset(["books", "hosted", "management"])
    error_message = "The admitted repositories are exactly books, hosted and management."
  }
}

run "a_public_repository_is_refused" {
  command = plan

  override_data {
    target = data.github_repository.allowed
    values = {
      visibility = "public"
      repo_id    = 2
    }
  }

  expect_failures = [github_actions_runner_group.private]
}

run "no_runner_job_until_the_app_exists" {
  command = plan

  # terraform.tfvars now carries the real App ids; this run pins the before-the-App state.
  variables {
    github_app_id              = ""
    github_app_installation_id = ""
  }

  assert {
    condition     = length(azurerm_container_app_job.runner) == 0
    error_message = "The job must not be created before the GitHub App and its key exist."
  }
}

run "runner_job_shape" {
  command = plan

  variables {
    github_app_id              = "123456"
    github_app_installation_id = "7890123"
  }

  assert {
    condition     = length(azurerm_container_app_job.runner) == 1
    error_message = "With the App set, the job exists."
  }
  assert {
    condition     = azurerm_container_app_job.runner[0].event_trigger_config[0].scale[0].min_executions == 0
    error_message = "Scale to zero: nothing may run while the queue is empty."
  }
  assert {
    condition     = azurerm_container_app_job.runner[0].event_trigger_config[0].scale[0].rules[0].metadata.runnerScope == "org" && azurerm_container_app_job.runner[0].event_trigger_config[0].scale[0].rules[0].metadata.repos == "books,hosted,management"
    error_message = "The scaler watches the listed private repositories only."
  }
  assert {
    condition     = azurerm_container_app_job.runner[0].event_trigger_config[0].scale[0].rules[0].authentication[0].trigger_parameter == "appKey"
    error_message = "The scaler authenticates as the GitHub App, not with a personal token."
  }
  assert {
    condition     = can(regex("@sha256:[0-9a-f]{64}$", azurerm_container_app_job.runner[0].template[0].container[0].image))
    error_message = "The runner image is pinned by digest."
  }
  assert {
    condition     = one([for s in azurerm_container_app_job.runner[0].secret : s.key_vault_secret_id]) == "https://kv-alethia-ci-runners.vault.azure.net/secrets/github-app-private-key"
    error_message = "The App key comes from Key Vault (versionless), never from a literal."
  }
  assert {
    condition     = azurerm_container_app_job.runner[0].replica_retry_limit == 0
    error_message = "A runner is one job: no retries of a spent JIT runner."
  }
}

run "resource_group_must_be_alethia_prefixed" {
  command = plan

  variables {
    resource_group_name = "tovr-ci"
  }

  expect_failures = [var.resource_group_name]
}
