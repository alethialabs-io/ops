# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# The deploy path's SSH, over the Cloudflare Tunnel (alethialabs-io/harness#14).
#
# The deploy workflows reach the box's sshd through the tunnel the box already dials outward, so
# SSH no longer needs a public inbound port. The runner runs
#
#   ssh -o ProxyCommand='cloudflared access ssh --hostname %h' root@<deploy_ssh_hostname>
#
# with TUNNEL_SERVICE_TOKEN_ID / TUNNEL_SERVICE_TOKEN_SECRET in its environment. Two independent
# keys are needed to get a shell: the Access service token below (Cloudflare refuses the WebSocket
# without it), and the deploy SSH key (sshd refuses without it).
#
# The pieces:
#   · an ingress rule on the existing tunnel (main.tf) sending this hostname to the host's sshd;
#   · a proxied CNAME onto the tunnel, so the hostname resolves to Cloudflare's edge;
#   · an Access application on the hostname whose only policy is Service Auth for one token.
#     No identity provider is offered: a browser visiting the hostname is refused.
#
# The service token's id and secret are merged into the vault alethia/prod/env as
# DEPLOY_SSH_ACCESS_CLIENT_ID and DEPLOY_SSH_ACCESS_CLIENT_SECRET, and the hostname as
# DEPLOY_SSH_TUNNEL_HOST, by the runbook in README.md ("Deploy SSH over the tunnel"). Nothing here
# writes the vault.

locals {
  deploy_ssh_hostname = "ssh-deploy.${var.domain}"
}

resource "cloudflare_zero_trust_access_service_token" "deploy_ssh" {
  account_id = var.cloudflare_account_id
  name       = "alethia-deploy-ssh"

  # Non-expiring on purpose: an expiry nobody watches would silently stop every deploy once
  # public 22 is closed. It is half of a two-key door (the SSH key is the other half); rotate it
  # with the runbook in README.md.
  duration = "forever"
}

resource "cloudflare_zero_trust_access_policy" "deploy_ssh" {
  account_id = var.cloudflare_account_id
  name       = "alethia-deploy-ssh: service token only"
  decision   = "non_identity" # Service Auth

  include {
    service_token = [cloudflare_zero_trust_access_service_token.deploy_ssh.id]
  }
}

resource "cloudflare_zero_trust_access_application" "deploy_ssh" {
  account_id = var.cloudflare_account_id
  name       = "alethia-deploy-ssh"
  domain     = local.deploy_ssh_hostname
  type       = "self_hosted"

  policies = [cloudflare_zero_trust_access_policy.deploy_ssh.id]

  session_duration          = "1h"
  app_launcher_visible      = false
  auto_redirect_to_identity = false
}

resource "cloudflare_record" "deploy_ssh" {
  zone_id = var.cloudflare_zone_id
  name    = "ssh-deploy"
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.cp.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1
}
