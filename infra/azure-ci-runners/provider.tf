# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# azurerm reads ARM_CLIENT_ID/SECRET/TENANT_ID/SUBSCRIPTION_ID, which ~/.alethia/bin/az-alethia
# exports from the `azure-alethia` creds profile. The subscription is SHARED with another company:
# everything here lives in var.resource_group_name (alethia-*), and nothing is registered or written
# at subscription scope (resource_provider_registrations = "none").
provider "azurerm" {
  features {
    key_vault {
      # A destroy leaves the vault soft-deleted (7 days) rather than purging it: a mistaken destroy
      # is then recoverable with `az keyvault recover`.
      purge_soft_delete_on_destroy    = false
      recover_soft_deleted_key_vaults = true
    }
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
  resource_provider_registrations = "none"
}

# GITHUB_TOKEN in the environment: an org admin token (admin:org) for the runner-group resource.
provider "github" {
  owner = var.github_org
}
