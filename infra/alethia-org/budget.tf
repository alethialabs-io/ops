# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# The organization's money alarm, on the PAYER. A budget in a management account with no filter
# measures the consolidated bill, so after transfer day it covers e2e, email and backup too, with no
# edit here.
#
# NET OF CREDITS, deliberately. A COST budget includes credits by default (cost_types.include_credit),
# so spend the AWS Activate credits absorb reads as zero and fires nothing. Every alert below is
# therefore money that would reach the card on file — the one thing that must never happen silently
# (Alethia spend runs on credits only). Credit BURN is not alarmed here: read it in Billing → Credits.
#
# Email subscribers directly, no SNS topic: Budgets cannot publish to a CMK-encrypted topic (see
# infra/aws-oidc/e2e-budget.tf), and email is what is wanted.
#
# Cost: this account already holds one budget (alethia-e2e-nightly, infra/aws-oidc). The first two
# budgets per account are free, so this one is too.

resource "aws_budgets_budget" "org" {
  name         = "alethia-org-monthly"
  budget_type  = "COST"
  limit_amount = format("%d", var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_types {
    include_credit = true
    include_refund = true
  }

  # Absolute ACTUAL thresholds, net of credits: USD 1, 10, 50 by default.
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

  # And the month heading past the limit, before it gets there.
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = var.budget_alert_emails
  }
}
