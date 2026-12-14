# Already-public values only. The provider base profile is TF_VAR_base_profile.

e2e_account_id    = "556074788436"
email_account_id  = "604925221417"
backup_account_id = "450956683176"

new_management_account_id = "270587882865"

# previous_management_account_id is NOT written here: it is another company's account. Pass it as
# TF_VAR_previous_management_account_id for phase A.

# Phase A. Set false only in phase B (TRANSFER-RUNBOOK.md step T7).
trust_previous_management = true
