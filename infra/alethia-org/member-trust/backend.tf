# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# State in the platform account's state bucket under `alethia-org/member-trust/terraform.tfstate`,
# authenticated by the default credential chain (`AWS_PROFILE=alethia-sso`) — NOT by the profile the
# providers use (var.base_profile), which before transfer day belongs to TOVR's management account.
# The same split as infra/backup-account/bootstrap.
#
#   AWS_PROFILE=alethia-sso tofu init -backend-config=backend.hcl
terraform {
  backend "s3" {}
}
