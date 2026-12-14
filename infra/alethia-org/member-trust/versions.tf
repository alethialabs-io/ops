# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

terraform {
  # >= 1.10 for the S3 backend's native `use_lockfile` (no DynamoDB lock table), as every stack here.
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source = "hashicorp/aws"
      # The same pin as infra/backup-account and infra/email-ses-account.
      version = "~> 5.81"
    }
  }
}
