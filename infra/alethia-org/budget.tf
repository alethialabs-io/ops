# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# The organization's money alarm, on the PAYER: `alethia-card-guard`. It was created by hand on
# 2026-12-08 (USD 5 limit, alerts at USD 1 actual and USD 5 forecast) and is ADOPTED here with an
# `import` block rather than duplicated. A budget in a management account with no filter measures
# the consolidated bill, so after transfer day it covers e2e, email and backup too, with no edit here.
#
# NET OF CREDITS, deliberately. A COST budget includes credits (cost_types.include_credit), so spend
# the AWS Activate credits absorb reads as zero and fires nothing. Every alert below is therefore
# money that would reach the card on file — the one thing that must never happen silently (Alethia
# spend runs on credits only). Credit BURN is not alarmed here: read it in Billing → Credits.
#
# Email subscribers directly, no SNS topic: Budgets cannot publish to a CMK-encrypted topic (see
# infra/aws-oidc/e2e-budget.tf), and email is what is wanted.
#
# Cost: this account holds two budgets, this one and alethia-e2e-nightly (infra/aws-oidc). Adopting
# this one instead of adding a third keeps the account inside the two free budgets.

# The for_each exists only so the credit-free posture test can switch the import off (an import
# needs a real read, and tofu test cannot override one). Real plans always import.
import {
  for_each = var.import_card_guard ? toset(["alethia-card-guard"]) : toset([])
  to       = aws_budgets_budget.org
  id       = "${var.management_account_id}:${each.key}"
}

resource "aws_budgets_budget" "org" {
  name         = "alethia-card-guard"
  budget_type  = "COST"
  limit_amount = format("%.1f", var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_types {
    include_credit = true
    include_refund = true
  }

  # Absolute ACTUAL thresholds, net of credits: USD 1 (the original alert), 10 and 50.
  dynamic "notification" {
    for_each = toset([for t in var.budget_alert_thresholds_usd : tostring(t)])
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = tonumber(notification.value)
      threshold_type             = "ABSOLUTE_VALUE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = var.budget_alert_emails
    }
  }

  # The original forecast alert: the month heading past USD 5 (absolute, as it was created).
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = var.monthly_budget_usd
    threshold_type             = "ABSOLUTE_VALUE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = var.budget_alert_emails
  }

  lifecycle {
    prevent_destroy = true
    # The budget was created by hand without tags. Adoption must change only its notifications, so
    # the provider's default_tags are not pushed onto it.
    ignore_changes = [tags_all]
  }
}
