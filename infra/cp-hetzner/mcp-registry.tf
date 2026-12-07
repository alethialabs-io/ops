# SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
# SPDX-License-Identifier: AGPL-3.0-only
#
# MCP Registry namespace proof for io.alethialabs/* (alethialabs-io/alethialabs#6868, AGT-L13).
#
# The official MCP Registry (registry.modelcontextprotocol.io) grants a reverse-DNS namespace to whoever
# can sign a challenge with the private half of the Ed25519 key published here. `mcp-publisher login
# dns --domain alethialabs.io` reads this record; its docs require it on the APEX, not under a
# selector, SPF-style (modelcontextprotocol/registry docs/modelcontextprotocol-io/authentication.mdx,
# registry v1.8.21). The value is a PUBLIC key: it is in public DNS by design.
#
# The private half is the GitHub environment secret MCP_PRIVATE_KEY on the `mcp-registry-publish`
# environment of alethialabs-io/alethialabs, which the registry publish workflow uses. It is not in any
# vault. Losing it costs nothing but a rotation: generate a new pair, replace `p=` here, replace the
# secret. ROTATING MEANS REPLACING THIS RECORD, never adding a second one: the registry docs warn that
# a stale MCPv1 record left on the apex is tried first and makes verification fail.
#
# The apex already carries the SPF and Google site-verification TXT records (mail.tf); a name may hold
# any number of TXT records, and SPF evaluators ignore a TXT that does not start with v=spf1.
# `name` is the zone name for the importer reason stated at the top of mail.tf.
resource "cloudflare_record" "mcp_registry_dns_auth" {
  zone_id = var.cloudflare_zone_id
  name    = var.domain
  type    = "TXT"
  content = "\"v=MCPv1; k=ed25519; p=VBymssC1VES56HFJxFCFjlsPdI0maJ9mXHWY6a6Bt9M=\""
  ttl     = 3600
  comment = "MCP Registry namespace io.alethialabs (alethialabs#6868)"
}

# Microsoft Entra custom-domain verification for alethialabs.io (alethialabs-io/alethialabs#8780).
#
# Publisher verification of the Alethia Entra apps requires alethialabs.io to be a verified domain in
# the Alethia tenant; Entra checks for this apex TXT. Like the MCP record above, it sits on the apex
# beside SPF and Google site verification, and SPF evaluators ignore it. Entra re-reads it only while
# verifying, but removing it is harmless only after verification; keep it, because re-adding the
# domain to a tenant asks for the same proof. `name` is the zone name for the importer reason stated
# at the top of mail.tf.
resource "cloudflare_record" "entra_domain_verification" {
  zone_id = var.cloudflare_zone_id
  name    = var.domain
  type    = "TXT"
  content = "\"MS=ms30665110\""
  ttl     = 3600
  comment = "Entra custom-domain verification for alethialabs.io (alethialabs#8780)"
}
