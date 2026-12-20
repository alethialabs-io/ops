# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# WHO may run on these runners. A self-hosted runner executes whatever a workflow tells it to, so a
# public repository (where anyone can open a PR) must never reach one. Three walls:
#   1. this group admits only the repositories listed, never "all";
#   2. it refuses public repositories outright (allows_public_repositories = false);
#   3. the plan refuses a listed repository that is not private (the precondition below).
# The runners register into THIS group by id (runner-job.tf, JIT config), so they cannot land in
# Default.

data "github_repository" "allowed" {
  for_each  = toset(var.private_repositories)
  full_name = "${var.github_org}/${each.key}"
}

resource "github_actions_runner_group" "private" {
  name                       = var.runner_group_name
  visibility                 = "selected"
  selected_repository_ids    = [for r in data.github_repository.allowed : r.repo_id]
  allows_public_repositories = false
  restricted_to_workflows    = false

  lifecycle {
    precondition {
      condition     = alltrue([for r in data.github_repository.allowed : r.visibility == "private"])
      error_message = "Every repository admitted to the self-hosted runners must be PRIVATE. Not private: ${join(", ", [for n, r in data.github_repository.allowed : n if r.visibility != "private"])}."
    }
  }
}
