# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

terraform {
  required_version = ">= 1.10"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    # The runner group (who may use these runners) is GitHub state, so it is planned here with the
    # Azure side: one apply, one review.
    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }
  }
}
