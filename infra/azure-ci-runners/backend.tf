# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Azure-native remote state in Alethia's existing state account (rg alethia-tfstate), under its own
# key. Entra-only (the account has no shared keys), authenticated by the alethia-agent-ops service
# principal through the credential broker. The state holds no GitHub App key: that lives only in Key
# Vault and is uploaded out of band (README, "Turning it on").
#
#   cp backend.hcl.example backend.hcl
#   python3 ../../../app/scripts/creds.py azure-alethia -- ~/.alethia/bin/az-alethia \
#     tofu init -backend-config=backend.hcl
terraform {
  backend "azurerm" {}
}
