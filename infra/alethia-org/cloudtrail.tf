# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# The Alethia ORGANIZATION trail. When alethia-prod left TOVR's organization on 2026-12-05, TOVR's
# org trail stopped covering it, so since then nothing records management events here. An
# organization trail created in the management account records every member account
# automatically, including those that join later. On transfer day e2e/email/backup stop being in
# TOVR's trail and start being in this one, with no edit here.
#
# Management events only, multi-Region, with log-file validation. The first copy of management
# events is free (CloudTrail pricing), so the cost is the S3 storage of small gzip objects.
#
# PREREQUISITE (README "Apply"): CloudTrail's trusted access in Organizations must be enabled. The
# console does it for you; the API does not, and CreateTrail with IsOrganizationTrail then fails.
# checks.tf `cloudtrail_trusted_access_enabled` warns on the plan when it is missing. It is NOT
# managed here on purpose: aws_organizations_organization would own the WHOLE list of service
# principals, and a plan that drops sso.amazonaws.com from it would cut Identity Center off.
#
# The log FILES are encrypted with a customer key (kms.tf), not just SSE-S3: reading the trail then
# needs kms:Decrypt on top of s3:GetObject, so an S3 read grant alone (a mis-scoped role, a future
# bucket policy edit) cannot read it. About USD 1/month plus request charges, on credits. The bucket's
# default encryption stays SSE-S3 for anything else written there. Object Lock is not enabled: it can
# only be set at bucket creation, and moving the archive into a dedicated log-archive account later
# is the better control (README "Not done here").

locals {
  trail_bucket_name = "alethia-org-cloudtrail-${var.management_account_id}"
  # The trail's ARN, built from its name, so the bucket policy can name it before it exists.
  trail_arn = "arn:aws:cloudtrail:${var.region}:${var.management_account_id}:trail/${var.trail_name}"
  # The bucket's ARN from its name, for the same reason: the first plan, the one that most needs
  # reading, then renders the whole policy instead of "(known after apply)".
  trail_bucket_arn = "arn:aws:s3:::${local.trail_bucket_name}"
}

resource "aws_s3_bucket" "trail" {
  bucket = local.trail_bucket_name

  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_ownership_controls" "trail" {
  bucket = aws_s3_bucket.trail.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "trail" {
  bucket                  = aws_s3_bucket.trail.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "trail" {
  bucket = aws_s3_bucket.trail.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "trail" {
  bucket = aws_s3_bucket.trail.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "trail" {
  bucket = aws_s3_bucket.trail.id

  rule {
    id     = "expire-trail-logs"
    status = "Enabled"
    filter {}

    expiration {
      days = var.trail_log_retention_days
    }

    # A version stops being current only when lifecycle expires it (CloudTrail never overwrites an
    # object), so this is the tail of the retention, not a second policy.
    noncurrent_version_expiration {
      noncurrent_days = 30
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

# The policy AWS documents for an organization trail (CloudTrail user guide, "Amazon S3 bucket
# policy for CloudTrail", organization trail): the ACL check, writes under AWSLogs/<management>/ and
# AWSLogs/<org id>/, each pinned to THIS trail by aws:SourceArn, and a deny of plain HTTP.
data "aws_iam_policy_document" "trail_bucket" {
  statement {
    sid     = "AWSCloudTrailAclCheck"
    effect  = "Allow"
    actions = ["s3:GetBucketAcl"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    resources = [local.trail_bucket_arn]
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }

  statement {
    sid     = "AWSCloudTrailWrite"
    effect  = "Allow"
    actions = ["s3:PutObject"]
    principals {
      type        = "Service"
      identifiers = ["cloudtrail.amazonaws.com"]
    }
    resources = [
      "${local.trail_bucket_arn}/AWSLogs/${var.management_account_id}/*",
      "${local.trail_bucket_arn}/AWSLogs/${var.organization_id}/*",
    ]
    condition {
      test     = "StringEquals"
      variable = "s3:x-amz-acl"
      values   = ["bucket-owner-full-control"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.trail_arn]
    }
  }

  statement {
    sid     = "DenyInsecureTransport"
    effect  = "Deny"
    actions = ["s3:*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    resources = [local.trail_bucket_arn, "${local.trail_bucket_arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "trail" {
  bucket = aws_s3_bucket.trail.id
  policy = data.aws_iam_policy_document.trail_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.trail]
}

resource "aws_cloudtrail" "org" {
  name                          = var.trail_name
  s3_bucket_name                = aws_s3_bucket.trail.id
  is_organization_trail         = true
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true
  kms_key_id                    = aws_kms_key.trail.arn

  # The trail cannot deliver before the bucket and the key admit it.
  depends_on = [aws_s3_bucket_policy.trail]
}
