# Already-public values only. Personal addresses go in the gitignored emails.auto.tfvars:
#   budget_alert_emails = ["..."]

management_account_id = "270587882865"
organization_id       = "o-6cmzyqfdo3"

member_accounts = {
  e2e    = "556074788436"
  email  = "604925221417"
  backup = "450956683176"
}

# Flip to true on transfer day, AFTER all three accounts are listed in o-6cmzyqfdo3.
assign_member_accounts = false
