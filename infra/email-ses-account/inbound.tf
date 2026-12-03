# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Inbound support mail, transport C (maintainer ruling 2026-12-03, alethialabs-io/alethialabs#7249):
#
#   support@<domain> (Google Workspace, which keeps the apex MX)
#     → Workspace routing rule "also deliver to" support@inbound.<domain>
#     → MX inbound.<domain> = inbound-smtp.<region>.amazonaws.com (declared in the public repo,
#       infra/cp-hetzner/inbound-mail.tf; the apex MX is not touched)
#     → this receipt rule: raw MIME into the S3 bucket below, then a notification on the SNS topic
#     → the console's /api/webhooks/support-inbound (MAIL-L4) fetches the object and threads it.
#
# ADDITIONS ONLY. Nothing here changes an existing SES identity, configuration set, sending setting,
# MAIL FROM, suppression or VDM setting, topic, key or policy. Everything below is new, with its own
# names and its own KMS key. The account had no receipt rule set before this file (checked
# 2026-12-03: `aws ses list-receipt-rule-sets` → []), so activating this one displaces nothing.
#
# Receiving needs a VERIFIED DOMAIN in the region. The `alethialabs.io` identity (identity.tf) is
# verified here, and SES treats a subdomain as inheriting its parent's verification, so no new
# identity (and no new DKIM record) is created for inbound.<domain>.
#
# Nothing here SENDS mail. The rule has no bounce action and no reply; mail to any other address on
# the subdomain matches no rule and SES refuses it during the SMTP session.

locals {
  inbound_domain    = "${var.support_inbound_subdomain}.${var.domain}"
  inbound_recipient = "support@${local.inbound_domain}"

  inbound_rule_set_name = "alethia-inbound"
  inbound_rule_name     = "support-to-s3"
  inbound_rule_arn      = "arn:aws:ses:${var.email_region}:${var.email_account_id}:receipt-rule-set/${local.inbound_rule_set_name}:receipt-rule/${local.inbound_rule_name}"

  # Bucket names are global; the account id makes this one ours.
  inbound_bucket_name = "alethia-support-inbound-${var.email_account_id}"
  inbound_bucket_arn  = "arn:aws:s3:::${local.inbound_bucket_name}"
  inbound_prefix      = "support/"

  # The console accepts only exact topic ARNs (ALETHIA_SUPPORT_INBOUND_TOPIC_ARNS, #7249). Built, so
  # the policy renders at plan time and a check can compare it with the real one.
  inbound_topic_name = "alethia-support-inbound"
  inbound_topic_arn  = "arn:aws:sns:${var.email_region}:${var.email_account_id}:${local.inbound_topic_name}"

  inbound_reader_user_name = "alethia-support-inbound-reader"
}

# ── Encryption: one new key for the bucket and the topic ─────────────────────────────────────────
#
# A separate key from aws_kms_key.sns, so this file changes no existing key policy. SES writes the
# object (S3 encrypts it under the bucket default, on SES's behalf) and publishes to the encrypted
# topic, so SES needs GenerateDataKey + Decrypt, scoped to this account. The console's reader may
# only Decrypt, and only through S3 (inbound-reader below).

resource "aws_kms_key" "inbound" {
  description             = "Alethia inbound support mail (S3 objects + SNS topic), alethia-email account."
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = data.aws_iam_policy_document.inbound_kms.json
}

resource "aws_kms_alias" "inbound" {
  name          = "alias/alethia-support-inbound"
  target_key_id = aws_kms_key.inbound.key_id
}

data "aws_iam_policy_document" "inbound_kms" {
  statement {
    sid       = "AccountAdmin"
    effect    = "Allow"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${var.email_account_id}:root"]
    }
  }

  # SES's documented statement for receiving with a customer-managed key, plus kms:Decrypt for the
  # SSE-KMS bucket and the encrypted topic. Scoped to this account only, as kms.tf does: the
  # SourceArn of a write S3 makes on SES's behalf is not the receipt rule, so pinning it here could
  # refuse SES's own write.
  statement {
    sid       = "AllowSESReceivingUseOfKey"
    effect    = "Allow"
    actions   = ["kms:GenerateDataKey*", "kms:Decrypt"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["ses.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.email_account_id]
    }
  }
}

# ── The raw MIME store ───────────────────────────────────────────────────────────────────────────

resource "aws_s3_bucket" "inbound" {
  bucket = local.inbound_bucket_name
}

resource "aws_s3_bucket_ownership_controls" "inbound" {
  bucket = aws_s3_bucket.inbound.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_public_access_block" "inbound" {
  bucket                  = aws_s3_bucket.inbound.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "inbound" {
  bucket = aws_s3_bucket.inbound.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.inbound.arn
    }
    bucket_key_enabled = true
  }
}

# The console copies what it needs (body, attachments) into its own store when it ingests a
# message, so the raw MIME is only a buffer and a replay source. Expired after
# var.support_inbound_retention_days. No versioning: a deleted or expired message must be gone.
resource "aws_s3_bucket_lifecycle_configuration" "inbound" {
  bucket = aws_s3_bucket.inbound.id

  rule {
    id     = "expire-raw-mime"
    status = "Enabled"
    filter {}
    expiration {
      days = var.support_inbound_retention_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

data "aws_iam_policy_document" "inbound_bucket" {
  # SES's documented bucket grant, pinned to this account AND this one receipt rule, and to the
  # prefix the rule writes under (SES writes its setup probe there too).
  statement {
    sid       = "AllowSESPutsFromTheSupportRule"
    effect    = "Allow"
    actions   = ["s3:PutObject"]
    resources = ["${local.inbound_bucket_arn}/${local.inbound_prefix}*"]
    principals {
      type        = "Service"
      identifiers = ["ses.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.email_account_id]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.inbound_rule_arn]
    }
  }

  statement {
    sid       = "DenyInsecureTransport"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [local.inbound_bucket_arn, "${local.inbound_bucket_arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "inbound" {
  bucket = aws_s3_bucket.inbound.id
  policy = data.aws_iam_policy_document.inbound_bucket.json

  depends_on = [aws_s3_bucket_public_access_block.inbound]
}

# ── The doorbell: SNS → console ──────────────────────────────────────────────────────────────────

resource "aws_sns_topic" "inbound" {
  name              = local.inbound_topic_name
  kms_master_key_id = aws_kms_key.inbound.id
  # SHA256 signatures. The console's verifier (lib/email/sns-signature.ts) handles 1 and 2; 2 is the
  # one to pin for a new topic.
  signature_version = 2
}

data "aws_iam_policy_document" "inbound_topic" {
  statement {
    sid       = "AllowSESPublishFromTheSupportRule"
    effect    = "Allow"
    actions   = ["sns:Publish"]
    resources = [local.inbound_topic_arn]
    principals {
      type        = "Service"
      identifiers = ["ses.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [var.email_account_id]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceArn"
      values   = [local.inbound_rule_arn]
    }
  }
}

resource "aws_sns_topic_policy" "inbound" {
  arn    = aws_sns_topic.inbound.arn
  policy = data.aws_iam_policy_document.inbound_topic.json
}

# The console route. Gated on a variable, as events_https is: SNS confirms an HTTPS subscription by
# calling the route, so it can exist only once the console serves /api/webhooks/support-inbound with
# this topic in ALETHIA_SUPPORT_INBOUND_TOPIC_ARNS (MAIL-L4). Until then mail still lands in S3 and
# nothing is lost: the console's reconcile sweep (#7249 contract) ingests objects it was never
# notified about.
resource "aws_sns_topic_subscription" "inbound_https" {
  count = var.support_inbound_webhook_url == null ? 0 : 1

  topic_arn                       = aws_sns_topic.inbound.arn
  protocol                        = "https"
  endpoint                        = var.support_inbound_webhook_url
  endpoint_auto_confirms          = true
  confirmation_timeout_in_minutes = 5
  raw_message_delivery            = false
}

# Any notification the console did not take, in an hour. Notifies the existing alarms topic (only
# referenced: CloudWatch in this account may already publish there).
resource "aws_cloudwatch_metric_alarm" "inbound_delivery_failed" {
  alarm_name          = "alethia-support-inbound-delivery-failed"
  alarm_description   = "SNS could not deliver an inbound support-mail notification to the console. The raw MIME is in S3; the console's reconcile sweep picks it up, but a persistent failure means the webhook is down."
  namespace           = "AWS/SNS"
  metric_name         = "NumberOfNotificationsFailed"
  dimensions          = { TopicName = aws_sns_topic.inbound.name }
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarms.arn]
  ok_actions          = [aws_sns_topic.alarms.arn]
}

# ── The receipt rule ─────────────────────────────────────────────────────────────────────────────

resource "aws_ses_receipt_rule_set" "inbound" {
  rule_set_name = local.inbound_rule_set_name
}

# One active rule set per account per region. There was none (see the header).
resource "aws_ses_active_receipt_rule_set" "inbound" {
  rule_set_name = aws_ses_receipt_rule_set.inbound.rule_set_name
}

resource "aws_ses_receipt_rule" "support" {
  name          = local.inbound_rule_name
  rule_set_name = aws_ses_receipt_rule_set.inbound.rule_set_name
  enabled       = true
  # Exactly the one address the Workspace rule forwards to.
  recipients = [local.inbound_recipient]
  # SES scans for spam and viruses and puts the verdicts in the notification; the console decides.
  scan_enabled = true
  # Google delivers over TLS; a plaintext delivery to this host is not ours.
  tls_policy = "Require"

  # No kms_key_arn: that would be SES CLIENT-side encryption, which the console would have to undo
  # with the encryption SDK. The bucket's SSE-KMS default encrypts the object at rest instead.
  s3_action {
    position          = 1
    bucket_name       = aws_s3_bucket.inbound.id
    object_key_prefix = local.inbound_prefix
    topic_arn         = aws_sns_topic.inbound.arn
  }

  # SES checks its write and publish permissions when the rule is created.
  depends_on = [
    aws_s3_bucket_policy.inbound,
    aws_s3_bucket_server_side_encryption_configuration.inbound,
    aws_sns_topic_policy.inbound,
  ]
}

# ── The console's reader ─────────────────────────────────────────────────────────────────────────
#
# A user of its own, not a second policy on alethia-ses-sender: the sending key keeps exactly the
# permissions it had. Read the support/ prefix, list it for the reconcile sweep, and decrypt only
# through S3. Its access key is minted outside tofu, like the sender's (README, "Inbound support
# mail"), when MAIL-L4 is ready to use it.

resource "aws_iam_user" "inbound_reader" {
  name = local.inbound_reader_user_name
  path = "/alethia-email/"

  lifecycle {
    precondition {
      condition     = var.email_account_id != var.alethia_account_id
      error_message = "email_account_id equals alethia_account_id; inbound mail belongs in the separate alethia-email account."
    }
  }
}

data "aws_iam_policy_document" "inbound_reader" {
  statement {
    sid       = "ReadInboundSupportMail"
    effect    = "Allow"
    actions   = ["s3:GetObject"]
    resources = ["${local.inbound_bucket_arn}/${local.inbound_prefix}*"]
  }

  statement {
    sid       = "ListInboundSupportMailForReconcile"
    effect    = "Allow"
    actions   = ["s3:ListBucket"]
    resources = [local.inbound_bucket_arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["${local.inbound_prefix}*"]
    }
  }

  # The key's ARN is not known until it exists, and a policy built from it would not render at plan
  # time (checks.tftest.hcl). So the grant is pinned by what S3 sends instead: a Decrypt that S3 makes
  # for THIS bucket. With a bucket key the encryption context is the bucket's ARN.
  statement {
    sid       = "DecryptThroughS3ForThisBucketOnly"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = ["arn:aws:kms:${var.email_region}:${var.email_account_id}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["s3.${var.email_region}.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "kms:EncryptionContext:aws:s3:arn"
      values   = [local.inbound_bucket_arn]
    }
  }
}

resource "aws_iam_user_policy" "inbound_reader" {
  name   = "alethia-support-inbound-read"
  user   = aws_iam_user.inbound_reader.name
  policy = data.aws_iam_policy_document.inbound_reader.json
}
