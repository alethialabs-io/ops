# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

variable "hcloud_token" {
  description = "Hetzner Cloud API token."
  type        = string
  sensitive   = true
}

variable "cloudflare_api_token" {
  description = "Cloudflare API token with DNS edit on the zone."
  type        = string
  sensitive   = true
}

variable "cloudflare_zone_id" {
  description = "Cloudflare zone ID for the domain."
  type        = string
}

variable "cloudflare_account_id" {
  description = "Cloudflare account ID that owns the Zero Trust tunnel."
  type        = string
}

variable "domain" {
  description = "Apex domain served by the control plane."
  type        = string
  default     = "alethialabs.io"
}

variable "ssh_public_key" {
  description = "SSH public key authorized on the server (CI deploy key)."
  type        = string
}

variable "server_type" {
  # CX33 = Intel x86 (4 vCPU / 8 GB) — the box images build linux/amd64 to match.
  # We moved off CAX (Ampere ARM64) because Hetzner ARM capacity in fsn1 is chronically
  # out (resource_unavailable); the Intel CX line is abundant. Enough headroom to run
  # the compose bundle plus an OpenTofu job; bump to cx43 if it gets busy. (The runner
  # FLEET stays ARM/CAX — its images are still built arm64.)
  description = "Hetzner server type."
  type        = string
  default     = "cx33"
}

variable "location" {
  description = "Hetzner location (fsn1/nbg1/hel1 are EU)."
  type        = string
  default     = "fsn1"
}

variable "image" {
  description = "Base OS image."
  type        = string
  default     = "ubuntu-24.04"
}

variable "data_volume_size" {
  # Separate volume so app data (Postgres + object storage) survives a server
  # replacement on `tofu apply`.
  description = "Size (GB) of the attached data volume."
  type        = number
  default     = 25
}

variable "ssh_allowed_cidrs" {
  # EMPTY by default, and so no inbound rule at all (alethialabs-io/harness#14). Until 2026-12-06 this
  # was ["0.0.0.0/0", "::/0"], open by decision (#3292 point 2), because the deploy workflows SSHed to
  # DEPLOY_HOST from GitHub-hosted runners. They now reach sshd through the Cloudflare Tunnel
  # (deploy-ssh.tf), so nothing needs public 22.
  #
  # Non-empty only for break-glass, by a targeted plan (README.md, "Break-glass"): one or a few
  # SINGLE addresses, never a range. The validation refuses anything wider than a /32 or /128, so
  # the old world-open value cannot come back by a typo or a stale tfvars file.
  description = "Single addresses (/32 or /128) allowed to reach SSH (22) on the public interface. Empty in normal operation."
  type        = list(string)
  default     = []

  validation {
    condition = alltrue([
      for c in var.ssh_allowed_cidrs :
      can(cidrhost(c, 0)) && (strcontains(c, ".") ? endswith(c, "/32") : endswith(c, "/128"))
    ])
    error_message = "ssh_allowed_cidrs takes single addresses only: an IPv4 /32 or an IPv6 /128 (break-glass, README.md)."
  }
}

variable "repo_url" {
  description = "Git repo cloned onto the box at /opt/alethia."
  type        = string
  default     = "https://github.com/alethialabs-io/alethialabs.git"
}

variable "environment" {
  description = "Deployment environment tag (FinOps) — Dev, Stage, or Prod."
  type        = string
  default     = "Prod"
  validation {
    condition     = contains(["Dev", "Stage", "Prod"], var.environment)
    error_message = "environment must be Dev, Stage, or Prod."
  }
}

# What the tunnel forwards the SSH stream to. cloudflared is a compose service on the box, so it
# reaches the HOST through Docker's default bridge gateway: 172.17.0.1 (daemon.json sets only
# data-root, so the default bridge address is unchanged). sshd listens on every address; the
# Hetzner firewall filters only the public interface, so the closed public 22 does not touch this
# path.
variable "deploy_ssh_origin" {
  description = "Service the tunnel forwards deploy SSH to, as seen from the cloudflared container."
  type        = string
  default     = "ssh://172.17.0.1:22"
}
