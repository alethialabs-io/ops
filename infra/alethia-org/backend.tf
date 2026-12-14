# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# S3 backend in the platform account's existing state bucket, under its own key
# (`alethia-org/terraform.tfstate`), authenticated by the maintainer's `alethia-sso` session like
# every other stack here. The state holds no secret.
#
#   AWS_PROFILE=alethia-sso tofu init -backend-config=backend.hcl
terraform {
  backend "s3" {}
}
