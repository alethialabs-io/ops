# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Every resource in this stack lands in the Alethia organization's MANAGEMENT account,
# alethia-prod 270587882865 (org o-6cmzyqfdo3). The credentials are the maintainer's ordinary
# `alethia-sso` session (Identity Center instance ssoins-6987761b2be4f8b3, AdministratorAccess).
#
# `allowed_account_ids` is the load-bearing line: if the session ever resolves to another account,
# the provider refuses before it reads or writes anything. That matters more than usual on this
# machine, whose default AWS context is another company's.

provider "aws" {
  region = var.region

  allowed_account_ids = [var.management_account_id]

  default_tags {
    tags = {
      project = "alethia"
      role    = "alethia-org"
      managed = "opentofu"
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_organizations_organization" "current" {}
