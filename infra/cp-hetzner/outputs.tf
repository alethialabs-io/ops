# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only

output "server_ipv4" {
  description = "Public IPv4 of the control-plane server."
  value       = hcloud_server.cp.ipv4_address
}

output "server_ipv6" {
  description = "Public IPv6 of the control-plane server."
  value       = hcloud_server.cp.ipv6_address
}

output "server_status" {
  description = "Server status."
  value       = hcloud_server.cp.status
}

output "tunnel_id" {
  description = "Cloudflare Tunnel ID (CNAME target is <id>.cfargotunnel.com)."
  value       = cloudflare_zero_trust_tunnel_cloudflared.cp.id
}

# Stored in the alethia/prod/env vault as TUNNEL_TOKEN (README, "Applying", step 5):
#   tofu output -raw tunnel_token
output "tunnel_token" {
  description = "Connector token for cloudflared (TUNNEL_TOKEN)."
  value       = cloudflare_zero_trust_tunnel_cloudflared.cp.tunnel_token
  sensitive   = true
}

# ── Fixed egress (EDN-E8-INFRA, #8662) ─────────────────────────────────────────
# The published set GET /api/meta/egress-ips serves (EDN-E8, #6897). After the apply it is written
# to the alethia/prod/env vault as ALETHIA_EGRESS_IPS — see README "Fixed egress addresses".

output "egress_ipv4" {
  description = "Fixed egress IPv4 of the control plane (Primary IP, auto_delete off)."
  value       = hcloud_primary_ip.egress_v4.ip_address
}

output "egress_ipv6_network" {
  description = "Fixed egress IPv6 /64 of the control plane (Primary IP, auto_delete off)."
  value       = hcloud_primary_ip.egress_v6.ip_network
}

# The published set, in the exact shape stored in the vault: CIDRs, IPv4 first, comma-separated.
#   tofu output -raw egress_ips_published
output "egress_ips_published" {
  description = "Comma-separated CIDR list for ALETHIA_EGRESS_IPS (IPv4 /32 first, then the IPv6 /64)."
  value       = join(",", ["${hcloud_primary_ip.egress_v4.ip_address}/32", hcloud_primary_ip.egress_v6.ip_network])
}

# ── Deploy SSH over the tunnel (alethialabs-io/harness#14) ─────────────────────
# Merged into the alethia/prod/env vault by README "Deploy SSH over the tunnel": the hostname as
# DEPLOY_SSH_TUNNEL_HOST, the token as DEPLOY_SSH_ACCESS_CLIENT_ID / DEPLOY_SSH_ACCESS_CLIENT_SECRET.

output "deploy_ssh_hostname" {
  description = "Hostname the deploy workflows SSH to through the tunnel (DEPLOY_SSH_TUNNEL_HOST)."
  value       = local.deploy_ssh_hostname
}

output "deploy_ssh_access_client_id" {
  description = "Access service token client id for deploy SSH (DEPLOY_SSH_ACCESS_CLIENT_ID)."
  value       = cloudflare_zero_trust_access_service_token.deploy_ssh.client_id
  sensitive   = true
}

output "deploy_ssh_access_client_secret" {
  description = "Access service token client secret for deploy SSH (DEPLOY_SSH_ACCESS_CLIENT_SECRET)."
  value       = cloudflare_zero_trust_access_service_token.deploy_ssh.client_secret
  sensitive   = true
}
