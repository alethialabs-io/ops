# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# Proof that infra/email-ses-account plans what it claims from the committed terraform.tfvars, and
# that its refusals and checks FIRE — a guard nobody has seen fail is indistinguishable from no guard.
#
# Plan-only and credential-free, the same harness as infra/aws-e2e/checks.tftest.hcl. The provider
# block below REPLACES the stack's (dropping the assume_role and allowed_account_ids, so nothing calls
# STS), and the two data sources that would call AWS are overridden. The provider is the REAL one, not
# a mock: aws_iam_policy_document renders locally, and a mocked one returns random JSON — every
# policy assertion below would then be about noise.
#
#   cd infra/email-ses-account && tofu init -backend=false && tofu test
# Run in CI by .github/workflows/infra-email-ses-account.yml.

provider "aws" {
  region                      = "eu-central-1"
  access_key                  = "mock"
  secret_key                  = "mock"
  skip_credentials_validation = true
  skip_requesting_account_id  = true
  skip_metadata_api_check     = true
}

override_data {
  target = data.aws_caller_identity.current
  values = {
    account_id = "604925221417"
  }
}

# The live identity as `aws sesv2 get-email-identity` describes it: a verified DOMAIN identity.
override_data {
  target = data.aws_sesv2_email_identity.domain
  values = {
    arn                         = "arn:aws:ses:eu-central-1:604925221417:identity/alethialabs.io"
    identity_type               = "DOMAIN"
    verified_for_sending_status = true
  }
}

# Computed ARNs, as AWS would return them. A plan cannot know them, and `tofu test` fails a run whose
# check is unknown — so they are pinned to the values AWS builds from the names. The drift run at the
# end replaces one with a different value and expects the matching check to fire.
override_resource {
  target = aws_sns_topic.events
  values = {
    arn = "arn:aws:sns:eu-central-1:604925221417:alethia-ses-events"
  }
}

override_resource {
  target = aws_sns_topic.alarms
  values = {
    arn = "arn:aws:sns:eu-central-1:604925221417:alethia-ses-alarms"
  }
}

override_resource {
  target = aws_kms_key.sns
  values = {
    id     = "00000000-0000-0000-0000-000000000000"
    key_id = "00000000-0000-0000-0000-000000000000"
    arn    = "arn:aws:kms:eu-central-1:604925221417:key/00000000-0000-0000-0000-000000000000"
  }
}

override_resource {
  target = aws_sns_topic.inbound
  values = {
    arn = "arn:aws:sns:eu-central-1:604925221417:alethia-support-inbound"
  }
}

override_resource {
  target = aws_kms_key.inbound
  values = {
    id     = "11111111-1111-1111-1111-111111111111"
    key_id = "11111111-1111-1111-1111-111111111111"
    arn    = "arn:aws:kms:eu-central-1:604925221417:key/11111111-1111-1111-1111-111111111111"
  }
}

override_resource {
  target = aws_s3_bucket.inbound
  values = {
    id  = "alethia-support-inbound-604925221417"
    arn = "arn:aws:s3:::alethia-support-inbound-604925221417"
  }
}

variables {
  # The one input that is never committed. [] is the explicit opt-out.
  ses_alarm_emails = []
}

# ── The committed posture ────────────────────────────────────────────────────────────────────────

run "committed_posture_plans_the_email_account" {
  command = plan

  assert {
    condition     = toset([for cs in aws_sesv2_configuration_set.stream : cs.configuration_set_name]) == toset(["alethia-auth", "alethia-general", "alethia-releases"])
    error_message = "the configuration sets must keep infra/email-ses's names, which ALETHIA_SES_*_CONFIG_SET documents, plus alethia-releases."
  }
  assert {
    condition = alltrue([
      for k in ["auth", "general", "releases"] :
      toset(aws_sesv2_configuration_set_event_destination.sns[k].event_destination[0].matching_event_types) == toset(["BOUNCE", "COMPLAINT", "DELIVERY", "REJECT", "RENDERING_FAILURE"])
    ])
    error_message = "each set must publish the same five event types as infra/email-ses."
  }
  assert {
    condition = alltrue([
      for k in ["auth", "general", "releases"] :
      aws_sesv2_configuration_set.stream[k].delivery_options[0].tls_policy == "REQUIRE" && toset(aws_sesv2_configuration_set.stream[k].suppression_options[0].suppressed_reasons) == toset(["BOUNCE", "COMPLAINT"])
    ])
    error_message = "each set must require TLS and suppress bounces and complaints."
  }
  assert {
    condition     = aws_sns_topic.events.name == "alethia-ses-events" && aws_sns_topic.alarms.name == "alethia-ses-alarms"
    error_message = "the topics must keep infra/email-ses's names."
  }
  assert {
    condition     = length(aws_sns_topic_subscription.events_https) == 1 && aws_sns_topic_subscription.events_https[0].endpoint == "https://alethialabs.io/api/webhooks/ses" && aws_sns_topic_subscription.events_https[0].protocol == "https"
    error_message = "the committed webhook must plan one HTTPS subscription to the production console route."
  }
  assert {
    condition     = output.app_env.ALETHIA_SES_EVENTS_TOPIC_ARNS == "arn:aws:sns:eu-central-1:604925221417:alethia-ses-events"
    error_message = "the topic ARN the console must accept is the email account's alethia-ses-events in eu-central-1 (scripts/ci/deploy-console-assemble-env.sh defaults to this literal)."
  }
  assert {
    condition     = output.app_env.EMAIL_PROVIDER == "ses" && output.app_env.ALETHIA_SES_REGION == "eu-central-1" && output.app_env.ALETHIA_SES_AUTH_CONFIG_SET == "alethia-auth" && output.app_env.ALETHIA_SES_GENERAL_CONFIG_SET == "alethia-general"
    error_message = "app_env must name the provider, region and both config sets the app reads."
  }
  assert {
    condition     = aws_iam_user.sender.name == "alethia-ses-sender" && aws_iam_user.sender.path == "/alethia-email/"
    error_message = "the sender user must be alethia-ses-sender under /alethia-email/."
  }
  assert {
    condition = toset(jsondecode(aws_iam_user_policy.sender.policy).Statement[0].Resource) == toset([
      "arn:aws:ses:eu-central-1:604925221417:identity/alethialabs.io",
      "arn:aws:ses:eu-central-1:604925221417:configuration-set/alethia-auth",
      "arn:aws:ses:eu-central-1:604925221417:configuration-set/alethia-general",
      "arn:aws:ses:eu-central-1:604925221417:configuration-set/alethia-releases",
      "arn:aws:ses:eu-central-1:604925221417:contact-list/alethia",
    ])
    error_message = "the sender may send only as the alethialabs.io identity, through the three config sets, naming the one contact list."
  }
  assert {
    condition     = toset(jsondecode(aws_iam_user_policy.sender.policy).Statement[0].Action) == toset(["ses:SendEmail", "ses:SendRawEmail"]) && length(jsondecode(aws_iam_user_policy.sender.policy).Statement) == 2
    error_message = "the sender's first statement must grant exactly ses:SendEmail and ses:SendRawEmail, and the policy must have two statements."
  }
  assert {
    condition     = toset(jsondecode(aws_iam_user_policy.sender.policy).Statement[1].Action) == toset(["ses:CreateContact", "ses:GetContact", "ses:UpdateContact", "ses:DeleteContact", "ses:ListContacts"]) && jsondecode(aws_iam_user_policy.sender.policy).Statement[1].Resource == "arn:aws:ses:eu-central-1:604925221417:contact-list/alethia"
    error_message = "the sender's second statement must manage contacts in the one contact list and nothing else."
  }
  assert {
    condition     = aws_sesv2_contact_list.main.contact_list_name == "alethia" && [for t in aws_sesv2_contact_list.main.topic : "${t.topic_name}:${t.default_subscription_status}"] == ["releases:OPT_OUT"]
    error_message = "the contact list must be alethia with one topic, releases, that nobody is in until they opt in."
  }
  assert {
    condition     = output.app_env.ALETHIA_SES_RELEASES_CONFIG_SET == "alethia-releases" && output.app_env.ALETHIA_SES_CONTACT_LIST == "alethia"
    error_message = "app_env must name the release-email config set and contact list."
  }
  assert {
    condition     = aws_sns_topic.events.kms_master_key_id == "00000000-0000-0000-0000-000000000000" && aws_sns_topic.alarms.kms_master_key_id == "00000000-0000-0000-0000-000000000000"
    error_message = "both topics must be encrypted with the stack's KMS key."
  }
  assert {
    condition     = !strcontains(aws_iam_user_policy.sender.policy, "aws:SourceIp")
    error_message = "the committed sender_source_cidrs is [], so the policy must carry no IP condition."
  }
  assert {
    condition     = !strcontains(aws_iam_user_policy.sender.policy, "270587882865") && !strcontains(data.aws_iam_policy_document.events_topic.json, "270587882865")
    error_message = "nothing the email account grants may name the Alethia platform account."
  }
  assert {
    condition     = strcontains(data.aws_iam_policy_document.events_topic.json, "ses.amazonaws.com") && strcontains(data.aws_iam_policy_document.events_topic.json, "604925221417")
    error_message = "only SES, for this account, may publish to the events topic."
  }
  assert {
    condition     = aws_cloudwatch_metric_alarm.bounce_rate.threshold == 0.05 && aws_cloudwatch_metric_alarm.complaint_rate.threshold == 0.001
    error_message = "the reputation alarms must keep infra/email-ses's thresholds."
  }
  assert {
    condition = (
      aws_cloudwatch_metric_alarm.events_delivery_failed.namespace == "AWS/SNS" &&
      aws_cloudwatch_metric_alarm.events_delivery_failed.metric_name == "NumberOfNotificationsFailed" &&
      length(aws_cloudwatch_metric_alarm.events_delivery_failed.dimensions) == 1 &&
      aws_cloudwatch_metric_alarm.events_delivery_failed.dimensions["TopicName"] == "alethia-ses-events" &&
      aws_cloudwatch_metric_alarm.events_delivery_failed.statistic == "Sum" &&
      aws_cloudwatch_metric_alarm.events_delivery_failed.comparison_operator == "GreaterThanThreshold" &&
      aws_cloudwatch_metric_alarm.events_delivery_failed.threshold == 0 &&
      aws_cloudwatch_metric_alarm.events_delivery_failed.period == 3600
    )
    error_message = "any SNS delivery failure on alethia-ses-events in an hour must fire an alarm: an undelivered bounce never reaches the suppression list."
  }
  assert {
    condition = alltrue([
      for a in [aws_cloudwatch_metric_alarm.bounce_rate, aws_cloudwatch_metric_alarm.complaint_rate, aws_cloudwatch_metric_alarm.events_delivery_failed] :
      toset(a.alarm_actions) == toset(["arn:aws:sns:eu-central-1:604925221417:alethia-ses-alarms"]) && toset(a.ok_actions) == toset(["arn:aws:sns:eu-central-1:604925221417:alethia-ses-alarms"])
    ])
    error_message = "every alarm must notify the alarms topic, on both ALARM and OK."
  }
  assert {
    condition     = aws_sesv2_account_vdm_attributes.this.vdm_enabled == "ENABLED" && toset(aws_sesv2_account_suppression_attributes.this.suppressed_reasons) == toset(["BOUNCE", "COMPLAINT"])
    error_message = "VDM must be on and the account suppression list must cover bounces and complaints."
  }
  assert {
    condition     = aws_sesv2_email_identity_mail_from_attributes.domain.email_identity == "alethialabs.io" && aws_sesv2_email_identity_mail_from_attributes.domain.mail_from_domain == "bounce.alethialabs.io"
    error_message = "the custom MAIL FROM must be bounce.alethialabs.io on the alethialabs.io identity."
  }
  assert {
    condition     = aws_sesv2_email_identity_mail_from_attributes.domain.behavior_on_mx_failure == "USE_DEFAULT_VALUE"
    error_message = "a missing MAIL FROM MX record must fall back to the default MAIL FROM; REJECT_MESSAGE would refuse every send, sign-in codes included."
  }
  assert {
    condition     = output.mail_from_dns_records.mx.content == "feedback-smtp.eu-central-1.amazonses.com" && output.mail_from_dns_records.mx.priority == 10 && output.mail_from_dns_records.spf.content == "v=spf1 include:amazonses.com ~all" && output.mail_from_dns_records.mx.name == "bounce.alethialabs.io" && output.mail_from_dns_records.spf.name == "bounce.alethialabs.io"
    error_message = "the published MAIL FROM records must be SES's MX for eu-central-1 and the amazonses.com SPF include, both on bounce.alethialabs.io."
  }
}

run "webhook_null_plans_no_https_subscription" {
  command = plan
  variables {
    events_webhook_url = null
  }

  assert {
    condition     = length(aws_sns_topic_subscription.events_https) == 0
    error_message = "with the webhook unset, no HTTPS subscription may be planned."
  }
}

run "source_cidrs_add_an_ip_condition" {
  command = plan
  variables {
    sender_source_cidrs = ["203.0.113.10/32"]
  }

  assert {
    condition     = strcontains(aws_iam_user_policy.sender.policy, "aws:SourceIp") && strcontains(aws_iam_user_policy.sender.policy, "203.0.113.10/32")
    error_message = "a non-empty sender_source_cidrs must lock the send permission to those addresses."
  }
}

run "alarm_emails_each_get_a_subscription" {
  command = plan
  variables {
    ses_alarm_emails = ["ops@example.com", "oncall@example.com"]
  }

  assert {
    condition     = length(aws_sns_topic_subscription.alarms_email) == 2
    error_message = "every alarm address must get its own email subscription."
  }
}

run "inbound_support_mail_plans_additions_only" {
  command = plan

  assert {
    condition     = aws_ses_receipt_rule.support.recipients == toset(["support@inbound.alethialabs.io"]) && aws_ses_receipt_rule.support.enabled && aws_ses_receipt_rule.support.scan_enabled && aws_ses_receipt_rule.support.tls_policy == "Require"
    error_message = "the receipt rule must accept exactly support@inbound.alethialabs.io, enabled, scanned, TLS required."
  }
  assert {
    condition     = length(aws_ses_receipt_rule.support.bounce_action) == 0 && length(aws_ses_receipt_rule.support.sns_action) == 0 && length(aws_ses_receipt_rule.support.lambda_action) == 0 && length(aws_ses_receipt_rule.support.s3_action) == 1
    error_message = "the rule must store to S3 (with its topic) and do nothing else: no bounce, which would SEND mail."
  }
  assert {
    condition     = one(aws_ses_receipt_rule.support.s3_action).bucket_name == "alethia-support-inbound-604925221417" && one(aws_ses_receipt_rule.support.s3_action).object_key_prefix == "support/" && one(aws_ses_receipt_rule.support.s3_action).topic_arn == "arn:aws:sns:eu-central-1:604925221417:alethia-support-inbound" && coalesce(one(aws_ses_receipt_rule.support.s3_action).kms_key_arn, "none") == "none"
    error_message = "the S3 action must write under support/ in the inbound bucket, notify the inbound topic, and not use SES client-side encryption."
  }
  assert {
    condition     = aws_sns_topic.inbound.kms_master_key_id == "11111111-1111-1111-1111-111111111111" && aws_sns_topic.inbound.signature_version == 2
    error_message = "the inbound topic must use its own key and SHA256 signatures."
  }
  assert {
    condition     = length(aws_sns_topic_subscription.inbound_https) == 1 && aws_sns_topic_subscription.inbound_https[0].endpoint == "https://alethialabs.io/api/webhooks/support-inbound" && aws_sns_topic_subscription.inbound_https[0].protocol == "https"
    error_message = "the committed posture subscribes the console's support-inbound route (MAIL-L4 is live, alethialabs#7250) over https."
  }
  assert {
    condition     = strcontains(data.aws_iam_policy_document.inbound_bucket.json, "receipt-rule-set/alethia-inbound:receipt-rule/support-to-s3") && strcontains(data.aws_iam_policy_document.inbound_topic.json, "receipt-rule-set/alethia-inbound:receipt-rule/support-to-s3")
    error_message = "the bucket and topic grants must be pinned to the one receipt rule."
  }
  assert {
    condition     = !strcontains(data.aws_iam_policy_document.inbound_reader.json, "270587882865") && !strcontains(data.aws_iam_policy_document.inbound_bucket.json, "270587882865")
    error_message = "nothing the inbound path grants may name the Alethia platform account."
  }
  assert {
    condition     = output.support_inbound.mx.name == "inbound.alethialabs.io" && output.support_inbound.mx.content == "inbound-smtp.eu-central-1.amazonaws.com" && output.support_inbound.mx.priority == 10
    error_message = "the record to publish is MX inbound.alethialabs.io → inbound-smtp.eu-central-1.amazonaws.com, never the apex."
  }
  assert {
    condition     = one(one(aws_s3_bucket_lifecycle_configuration.inbound.rule).expiration).days == 30
    error_message = "the raw MIME must expire after the committed retention."
  }
}

run "inbound_webhook_set_plans_one_https_subscription" {
  command = plan
  variables {
    support_inbound_webhook_url = "https://alethialabs.io/api/webhooks/support-inbound"
  }

  assert {
    condition     = length(aws_sns_topic_subscription.inbound_https) == 1 && aws_sns_topic_subscription.inbound_https[0].protocol == "https"
    error_message = "a set inbound webhook must plan one HTTPS subscription."
  }
}

run "inbound_webhook_null_plans_no_https_subscription" {
  command = plan
  variables {
    support_inbound_webhook_url = null
  }

  assert {
    condition     = length(aws_sns_topic_subscription.inbound_https) == 0
    error_message = "a null inbound webhook (mail lands in S3 only) must plan no HTTPS subscription."
  }
}

run "an_apex_inbound_host_is_refused" {
  command = plan
  variables {
    support_inbound_subdomain = ""
  }

  expect_failures = [var.support_inbound_subdomain]
}

run "a_wrong_inbound_route_is_refused" {
  command = plan
  variables {
    support_inbound_webhook_url = "https://alethialabs.io/api/webhooks/ses"
  }

  expect_failures = [var.support_inbound_webhook_url]
}

# ── Refusals ─────────────────────────────────────────────────────────────────────────────────────

run "the_platform_account_as_the_email_account_is_refused" {
  command = plan
  variables {
    email_account_id = "270587882865"
  }

  # The preconditions are the refusal. The three checks fire as well, because the caller identity
  # (still the email account) and the built topic ARNs (now in the platform account) disagree with it.
  expect_failures = [
    aws_iam_user.sender,
    aws_iam_user.inbound_reader,
    check.email_account_is_the_dedicated_one,
    check.events_topic_is_the_one_the_console_accepts,
    check.inbound_topic_is_the_one_the_console_accepts,
  ]
}

run "an_unverified_identity_is_refused" {
  command = plan

  override_data {
    target = data.aws_sesv2_email_identity.domain
    values = {
      arn                         = "arn:aws:ses:eu-central-1:604925221417:identity/alethialabs.io"
      identity_type               = "DOMAIN"
      verified_for_sending_status = false
    }
  }

  expect_failures = [data.aws_sesv2_email_identity.domain]
}

run "a_plain_http_webhook_is_refused" {
  command = plan
  variables {
    events_webhook_url = "http://alethialabs.io/api/webhooks/ses"
  }

  expect_failures = [var.events_webhook_url]
}

run "a_whole_internet_source_cidr_is_refused" {
  command = plan
  variables {
    sender_source_cidrs = ["0.0.0.0/0"]
  }

  expect_failures = [var.sender_source_cidrs]
}

# ── Each check can fire ──────────────────────────────────────────────────────────────────────────

run "the_wrong_account_fires_the_account_check" {
  command = plan

  override_data {
    target = data.aws_caller_identity.current
    values = {
      account_id = "111111111111"
    }
  }

  expect_failures = [check.email_account_is_the_dedicated_one]
}

run "a_topic_arn_the_console_does_not_expect_fires_the_contract_check" {
  command = plan

  override_resource {
    target = aws_sns_topic.events
    values = {
      arn = "arn:aws:sns:us-east-1:604925221417:alethia-ses-events"
    }
  }

  expect_failures = [check.events_topic_is_the_one_the_console_accepts]
}
