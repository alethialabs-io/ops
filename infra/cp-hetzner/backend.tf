# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

# AWS-native S3 state backend, authenticated by the applying identity's own AWS credentials (no
# static state keys). Applied by hand from a reviewed plan; CI only validates (README, "Applying").
# Configure with `tofu init -backend-config=backend.hcl` (see backend.hcl.example).
terraform {
  backend "s3" {}
}
