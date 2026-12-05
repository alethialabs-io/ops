# checks.tf — post-plan invariants for the cp-hetzner control-plane stack. Assert the
# things that must hold so drift/misconfig fails loudly instead of silently serving wrong.

# get.<domain> must be a proxied CNAME pointed at THIS tunnel — otherwise the CLI
# install-script host (curl … | sh) resolves to the wrong place or bypasses the tunnel.
check "get_dns_onto_tunnel" {
  assert {
    condition = (
      cloudflare_record.get.proxied &&
      cloudflare_record.get.content == "${cloudflare_zero_trust_tunnel_cloudflared.cp.id}.cfargotunnel.com"
    )
    error_message = "get.<domain> must be a proxied CNAME onto the cp tunnel (<tunnel-id>.cfargotunnel.com)."
  }
}

# The deploy SSH hostname must be a proxied CNAME onto THIS tunnel, and its Access application must
# admit only Service Auth — otherwise the tunnel's SSH ingress is reachable without the token.
check "deploy_ssh_gated" {
  assert {
    condition = (
      cloudflare_record.deploy_ssh.proxied &&
      cloudflare_record.deploy_ssh.content == "${cloudflare_zero_trust_tunnel_cloudflared.cp.id}.cfargotunnel.com" &&
      cloudflare_zero_trust_access_application.deploy_ssh.domain == local.deploy_ssh_hostname &&
      cloudflare_zero_trust_access_policy.deploy_ssh.decision == "non_identity"
    )
    error_message = "ssh-deploy.<domain> must be a proxied CNAME onto the cp tunnel behind a Service-Auth-only Access application."
  }
}
