# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

output "trail_arn" {
  description = "The organization trail."
  value       = aws_cloudtrail.org.arn
}

output "trail_bucket" {
  description = "Where the organization trail delivers (AWSLogs/<org id>/<account>/…)."
  value       = aws_s3_bucket.trail.id
}

output "budget_name" {
  description = "The organization budget, alethia-card-guard (net of credits)."
  value       = aws_budgets_budget.org.name
}

output "member_assignments" {
  description = "Member account → assignment id, empty until assign_member_accounts is true."
  value       = { for k, a in aws_ssoadmin_account_assignment.member_admin : k => a.id }
}
