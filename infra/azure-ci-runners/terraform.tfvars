# Public values only. budget_alert_emails is in the gitignored emails.auto.tfvars.

# Every PRIVATE repo in the org that has workflows. The plan refuses one that is not private.
# (alethia-e2e-* are private too but have no workflows; add one here when it gains CI.)
private_repositories = ["books", "hosted", "management"]

# ghcr.io/actions/actions-runner:2.339.1 (Ubuntu 24.04), resolved 2026-12-20.
runner_image = "ghcr.io/actions/actions-runner@sha256:c42d2486c3e48af611257202bf1616cceaa916d5b56d5a1c84a5a138d206e84f"

# https://github.com/cli/cli/releases/tag/v2.108.0, gh_2.108.0_checksums.txt
gh_cli_version = "2.108.0"
gh_cli_sha256  = "09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e"

# Set both once the GitHub App exists and is installed (README, "Turning it on"), then re-plan:
github_app_id              = "6313198"
github_app_installation_id = "195268750"
