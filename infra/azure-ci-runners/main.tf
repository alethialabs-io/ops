# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# The Azure half: one resource group, a Consumption-only Container Apps environment (no idle
# charge), a capped log workspace, the runner identity, the Key Vault that holds the GitHub App key,
# and a budget alert. The runner job itself is runner-job.tf; who may use it is github.tf.

data "azurerm_client_config" "current" {}

locals {
  tags = {
    owner   = "alethia"
    company = "alethia"
    purpose = "ci-runners"
    stack   = "ops/infra/azure-ci-runners"
  }
  # The Key Vault secret the operator uploads (README, "Turning it on"). Never in tofu state.
  app_key_secret_name = "github-app-private-key"
}

resource "azurerm_resource_group" "this" {
  name     = var.resource_group_name
  location = var.location
  tags     = local.tags
}

# Job logs, for "why did that runner not pick up?". Capped at 0.1 GB/day (~3 GB/month, inside the
# monthly free Log Analytics ingestion), kept 30 days (free retention).
resource "azurerm_log_analytics_workspace" "this" {
  name                = "log-alethia-ci-runners"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 0.1
  tags                = local.tags
}

# Workload-profiles environment with only the Consumption profile: billed per second while a job
# runs, nothing while idle. No dedicated profile, so no environment management charge.
resource "azurerm_container_app_environment" "this" {
  name                       = "cae-alethia-ci-runners"
  location                   = azurerm_resource_group.this.location
  resource_group_name        = azurerm_resource_group.this.name
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }

  tags = local.tags
}

# The runner job's identity. It is used for ONE thing: reading the App key from Key Vault so
# Container Apps can hand it to the scaler and the entrypoint. It has no Azure role anywhere.
resource "azurerm_user_assigned_identity" "runner" {
  name                = "id-alethia-ci-runner"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = local.tags
}

# Access-policy authorization, not RBAC, on purpose: the applying identity (alethia-agent-ops) is
# Contributor and cannot write role assignments, but it can write a vault's access policies. The two
# policies below are the whole grant.
resource "azurerm_key_vault" "this" {
  name                       = var.key_vault_name
  location                   = azurerm_resource_group.this.location
  resource_group_name        = azurerm_resource_group.this.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = false
  soft_delete_retention_days = 7
  purge_protection_enabled   = false
  tags                       = local.tags
}

# The runner identity may READ secrets, nothing else.
resource "azurerm_key_vault_access_policy" "runner" {
  key_vault_id       = azurerm_key_vault.this.id
  tenant_id          = data.azurerm_client_config.current.tenant_id
  object_id          = azurerm_user_assigned_identity.runner.principal_id
  secret_permissions = ["Get"]
}

# The operator may WRITE and rotate the key but not read it back.
resource "azurerm_key_vault_access_policy" "operator" {
  key_vault_id       = azurerm_key_vault.this.id
  tenant_id          = data.azurerm_client_config.current.tenant_id
  object_id          = data.azurerm_client_config.current.object_id
  secret_permissions = ["Set", "List", "Delete", "Recover"]
}

resource "azurerm_consumption_budget_resource_group" "this" {
  name              = "alethia-ci-runners-monthly"
  resource_group_id = azurerm_resource_group.this.id
  amount            = var.monthly_budget_usd
  time_grain        = "Monthly"

  time_period {
    start_date = var.budget_start_date
  }

  notification {
    enabled        = true
    threshold      = 50
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Actual"
    contact_emails = var.budget_alert_emails
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Actual"
    contact_emails = var.budget_alert_emails
  }

  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Forecasted"
    contact_emails = var.budget_alert_emails
  }
}
