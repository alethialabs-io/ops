<!--
SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
SPDX-License-Identifier: AGPL-3.0-only
-->

# cp-hetzner

Hetzner Cloud control-plane box running the Alethia control plane. One of the per-cloud `cp-*`
siblings — see [`infra/README.md`](../README.md). (Distinct from `status/`, the separate Gatus
status-page VPS.)

- **Moved here** from the public repo (alethialabs-io/alethialabs#7971, alethialabs-io/alethialabs#8070) on 2026-12-04, with
  the **same state**: only the code moved, nothing was migrated. Copied from public `main` at
  `c48d6bd4f` (identical to public `dev` at `c1aba7528`). The first plan from this repo read *No
  changes*. **Never apply this stack from both repos**: the public workflow's apply job is removed
  by alethialabs-io/alethialabs#8070, and until that change reaches public `main` nothing may touch `infra/cp-hetzner` there.
- **Providers:** Hetzner Cloud (`hcloud`), Cloudflare. **State:** AWS S3
  `alethia-tofu-state-270587882865` · `hetzner/terraform.tfstate` (eu-central-1, bucket versioned),
  locked by S3 lockfile (`use_lockfile = true`; there is no DynamoDB table).
- **CI:** [`infra-cp-hetzner.yml`](../../.github/workflows/infra-cp-hetzner.yml) validates only: no
  backend, no secrets, no `id-token`. There is no apply job.

## Applying

By hand, from a reviewed plan, with OpenTofu **1.10.10** (the version that wrote the state; a newer
binary would rewrite the state's version on apply). Every input without a default is a key of the
vault `alethia/prod/env`: `HCLOUD_TOKEN`, `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ZONE_ID`,
`CLOUDFLARE_ACCOUNT_ID`, `DEPLOY_SSH_PUBLIC_KEY`, exported as the matching `TF_VAR_*`. Use the
credential broker so they stay in the child's environment, and never `set -x`.

1. Back up the state first: copy the current S3 object version to
   `~/.alethia/backups/tfstate/<UTC ts>/` with its `VersionId`, a `SHA256SUMS` and a `MANIFEST`.
2. `cp backend.hcl.example backend.hcl && tofu init -backend-config=backend.hcl` (AWS credentials
   for account 270587882865).
3. `tofu plan -out=tfplan`. Read it. Nothing here may show **destroy** or **replace**.
4. `tofu apply tfplan`, then `tofu plan` again: it must read *No changes*.
5. Only if `server_ipv4` or the tunnel changed: merge `DEPLOY_HOST` (`tofu output -raw server_ipv4`)
   and `TUNNEL_TOKEN` (`tofu output -raw tunnel_token`) into `alethia/prod/env`, without printing
   either. The public apply job used to do this on every apply. Neither changes unless the server or
   the tunnel is replaced, and `prevent_destroy` refuses both.

## Delete protection

The server `alethia-cp` and the data volume `alethia-data` (production Postgres and object
storage) carry two independent guards:

- `delete_protection = true` on both, and `rebuild_protection = true` on the server: Hetzner's API
  refuses a delete or rebuild, whoever asks (console, `hcloud`, tofu).
- `lifecycle { prevent_destroy = true }` on both: tofu refuses any plan that would destroy them,
  and that includes a **replacement**. A change to `user_data`, `image` or `location` (all
  force-new on the server) now fails the plan with an error, instead of planning a silent rebuild.

Removing either is a **deliberate two-step**, never one PR:

1. A reviewed PR that drops the flags (sets the protections to `false`, removes `prevent_destroy`),
   applied on its own. That apply is an in-place update and destroys nothing.
2. Only then a second change that performs the destroy or replacement, after the data on the
   volume has a verified backup somewhere off the box.

## Expected plan

Bare issue and PR numbers in this file are in the public repo, `alethialabs-io/alethialabs`.

**No changes.** Everything this stack declares is in state. The `get` record (#7151), the `admin`
record and delete protection were applied by 2026-12-02. The four Workspace records and the two
`bounce` MAIL FROM records were imported by the `main` apply of 2026-12-03 (run 47118922531: 6
imported, 6 changed in place to write back `content` and `allow_overwrite`, 0 destroyed). A
read-only plan against that state the same day read *No changes*. The import blocks that adopted
these records (`dns-imports.tf`, `mail-imports.tf`) and the `removed` blocks for the old Email
Routing objects had then done their job, and were deleted (#7151, #4374).

`inbound-mail.tf` adopted the `inbound` MX (published by hand on 2026-12-03) in the public `main`
apply of 2026-12-04 (run 47304709393: 1 imported, 1 changed, 0 destroyed), the last apply from the
public repo. The first plan from this repo, the same day, read *No changes*; the import block is
now a no-op and can be dropped.

**Until the first apply after #8662:** `egress-ip.tf` adopts the server's two Primary IPs. A
read-only plan on 2026-12-04 read **2 to import, 0 to add, 2 to change, 0 to destroy**: both
`hcloud_primary_ip` objects, changed in place (`auto_delete` true → false, `delete_protection`
false → true, `name`, `labels`). `hcloud_server.cp` reads no-op. After that apply the plan reads
*No changes* again and the two import blocks can be dropped.

The deploy SSH apply (alethialabs-io/harness#14) completed on 2026-12-05: 3 added, 1 changed, and a
follow-up plan read *No changes*.

The public-22 close (alethialabs-io/harness#14) was applied on 2026-12-06 from this branch: the
plan read **0 to add, 1 to change, 0 to destroy** (`hcloud_firewall.web`, its inbound rule removed).
Because of the provider bug described under "Break-glass", the rule was then cleared through the
API's `set_rules` action. The plan after that read *No changes*.

Nothing in this stack should show **destroy** or **replace**; if it does, stop and read why.

## Deploy SSH over the tunnel (alethialabs-io/harness#14)

The deploy workflows reach the box's sshd through the Cloudflare Tunnel, not through a public port.
`deploy-ssh.tf` declares it:

- an ingress rule on the existing tunnel: `ssh-deploy.<domain>` → `ssh://172.17.0.1:22`, the host's
  sshd as seen from the `cloudflared` container (Docker's default bridge gateway);
- a proxied CNAME `ssh-deploy` onto the tunnel;
- an Access application on that hostname whose only policy is **Service Auth** for one service
  token, `alethia-deploy-ssh`. No identity provider is offered, so a browser is refused.

A runner gets a shell only with **both** the service token (Cloudflare refuses the stream without it)
and the deploy SSH key (sshd refuses without it). The runner side is:

```sh
# cloudflared reads the token from these two variables; nothing goes on the command line.
export TUNNEL_SERVICE_TOKEN_ID=… TUNNEL_SERVICE_TOKEN_SECRET=…
ssh -i deploy_key -o ProxyCommand='cloudflared access ssh --hostname %h' root@ssh-deploy.alethialabs.io
```

### The vault keys

After the apply, three keys are merged into `alethia/prod/env` (a merge into the existing JSON,
never printed):

| Key | From |
|---|---|
| `DEPLOY_SSH_TUNNEL_HOST` | `tofu output -raw deploy_ssh_hostname` |
| `DEPLOY_SSH_ACCESS_CLIENT_ID` | `tofu output -raw deploy_ssh_access_client_id` |
| `DEPLOY_SSH_ACCESS_CLIENT_SECRET` | `tofu output -raw deploy_ssh_access_client_secret` |

The deploy workflows read them over the same OIDC vault role they already use, so no GitHub secret
is added. When `DEPLOY_SSH_TUNNEL_HOST` is present they SSH over the tunnel. `DEPLOY_HOST` (the
public address) stays in the vault, because the pinned host key is keyed on it (`HostKeyAlias`), but
it is no longer a route: public 22 is closed (below), so `DEPLOY_SSH_TRANSPORT=direct` now times out.

### Checking the path

From any machine with `cloudflared` and the token in the environment, without the SSH key:

```sh
ssh -o BatchMode=yes -o ProxyCommand='cloudflared access ssh --hostname %h' \
  -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=/dev/null root@ssh-deploy.alethialabs.io true
# expect: "Permission denied (publickey)" — sshd answered through the tunnel.
# Without the token cloudflared fails before any SSH banner: Access refused it.
```

### Rotating the token

The token does not expire (`duration = "forever"`), on purpose: an unwatched expiry would stop every
deploy once public 22 is closed. To rotate, taint and re-apply it
(`tofu apply -replace=cloudflare_zero_trust_access_service_token.deploy_ssh` from a read plan), then
merge the two new values into the vault. The policy follows the new token id in the same apply.
Deploys between the apply and the vault write fail at the first ssh and change nothing on the box.

### No public ingress (alethialabs-io/harness#14)

Since 2026-12-06 the box's Hetzner firewall (`hcloud_firewall.web`, `alethia-cp`) has **no inbound
rule**. A Hetzner firewall with no inbound rule drops every inbound packet on the public interface,
IPv4 and IPv6; with no outbound rule it leaves egress open, and it is stateful. Nothing needs an
inbound port:

| Path | How it reaches the box |
|---|---|
| Web (`alethialabs.io`, `www`, `admin`, `get`) | Cloudflare edge → the tunnel → `cloudflared` → Caddy. `cloudflared` dials **out** (7844, QUIC or HTTP/2). |
| Deploy SSH (the ops deploy, the public Deploy Console, operator workflows) | `cloudflared access ssh` + the Access service token → `ssh-deploy.<domain>` → the tunnel → `172.17.0.1:22`, the Docker bridge, which the firewall never sees. |
| Image pulls, git, apt, backups to S3 | Outbound. |

`ssh_allowed_cidrs` now defaults to `[]`, and the firewall's rule exists only while it is non-empty.
Its validation accepts single addresses only (an IPv4 `/32` or IPv6 `/128`), so the old world-open
value cannot return by accident.

Check it from any machine outside Hetzner:

```sh
nc -zv -w5 "$(tofu output -raw server_ipv4)" 22   # expect a timeout: the packet is dropped, not refused
curl -fsS -o /dev/null -w '%{http_code}\n' https://alethialabs.io/   # expect 200
```

### sshd: password and keyboard-interactive auth off

Key-only SSH used to be inherited from the image (no root password), not enforced. It is now a file:
`/etc/ssh/sshd_config.d/00-alethia-hardening.conf` with `PasswordAuthentication no` and
`KbdInteractiveAuthentication no`, read before the image's `50-cloud-init.conf` so its values win.

It is **not** in cloud-init: the server's `user_data` is force-new, and `prevent_destroy` makes that
plan fail ("Delete protection"). It is delivered to the running box by
[`deploy/prod/ssh/harden-sshd.sh`](../../deploy/prod/ssh/harden-sshd.sh), sent over the tunnel by the
dispatch-only workflow [`box-sshd-hardening.yml`](../../.github/workflows/box-sshd-hardening.yml)
(`status`, `dry-run`, `apply`). Apply validates with `sshd -t`, puts the previous state back if that
fails, reloads sshd (open sessions stay up) and ends `RESULT: PASS` only if `sshd -T` reads both
values as `no`. Re-running it changes nothing. Run it again after anything that rewrites
`/etc/ssh` (a rebuild, a restore from a Hetzner backup).

### Break-glass: reaching the box when the tunnel is down

Neither path needs SSH from the public internet to start. Each is a Hetzner API or console action.
Use them in this order.

**1. The Hetzner Cloud console (web VNC).** <https://console.hetzner.cloud/> → the project that holds
`alethia-cp` (the hcloud CLI context `alethia-console-prod`) → **Servers** → `alethia-cp` → the
**Console** button (`>_`, top right). This is the server's virtual screen, over HTTPS to Hetzner; the
firewall does not apply to it. Root has no password, so set one first: **Rescue** tab → **Reset root
password** (or `hcloud --context alethia-console-prod server reset-password alethia-cp`; it needs the
QEMU guest agent inside the server; if the reset fails, boot the **Rescue** system instead, which
reboots the box, so the site is down until it boots normally again). The password works only on this
console: sshd refuses passwords (above). When you are done, lock it again on the console: `passwd -l root`.

Typical first checks there: `docker ps` (is `cloudflared` running?), `docker logs --tail 50
alethia-cloudflared-1`, `journalctl -u docker --since -1h`.

**2. A temporary SSH rule for ONE address, by a targeted plan.** Only when the console is not
enough (for example, to copy files off with `scp`). From this directory, under the same credentials
as "Applying" (state backed up first):

```sh
MYIP="$(curl -fsS https://ipv4.icanhazip.com)"                    # your current public address
tofu plan -out=tfplan -target=hcloud_firewall.web -var "ssh_allowed_cidrs=[\"$MYIP/32\"]"
# read it: exactly 1 to change (hcloud_firewall.web: one rule added, tcp/22 from $MYIP/32); nothing else
tofu apply tfplan
ssh -i <deploy key> root@"$(tofu output -raw server_ipv4)"       # the box still accepts only the deploy key
```

Close it the same way as soon as you are done; the rule must not outlive the incident:

```sh
tofu plan -out=tfplan -target=hcloud_firewall.web                 # the default, []: 1 to change, the rule removed
tofu apply tfplan
tofu plan                                                         # then a full plan: No changes
```

**Check that the rule is really gone; tofu can say it removed it when it did not.** The hcloud
provider (1.71.0) does not send an update that takes a firewall down to **zero** rules
([terraform-provider-hcloud#1482](https://github.com/hetznercloud/terraform-provider-hcloud/issues/1482),
fix pending in #1566): the apply reports `1 changed` and writes `rule = []` to state, but the rule
stays live, and the next plan shows the same change again. That is exactly what happened on
2026-12-06. Until the provider is fixed, clear the rules with the API's `set_rules` action, under
`pnpm creds prod-env` so the token stays in the child's environment:

```sh
curl -fsS -X POST -H "Authorization: Bearer $HCLOUD_TOKEN" -H 'Content-Type: application/json' \
  -d '{"rules":[]}' https://api.hetzner.cloud/v1/firewalls/11245052/actions/set_rules
hcloud --context alethia-console-prod firewall describe alethia-cp   # expect: Rules: No rules
tofu plan                                                            # expect: No changes
```

`-target` is for exactly this: an incident-sized change to one resource. Do not use it for anything
else here, and always finish with the full plan. The deploy key is in the vault
(`DEPLOY_SSH_PRIVATE_KEY` in `alethia/prod/env`); put it in a 0600 file through
`pnpm creds prod-env`, never on the screen, and delete it after.

**What each path does not need:** the console needs a Hetzner login; the targeted plan needs the
Hetzner token and the state, both from "Applying". Neither depends on the tunnel or on Cloudflare.

## Fixed egress addresses (#8662)

Hosted audit-stream delivery (EDN-E8, #6897) leaves the box from its public addresses, and the
console publishes them at `GET /api/meta/egress-ips` so a customer can allowlist them (spec §7.1,
§9.3 decision 2). `egress-ip.tf` makes those addresses stable.

**What it does.** Hetzner already holds a server's public addresses as two Primary IPs (one IPv4,
one IPv6 /64). `alethia-cp` got its pair when it was created, with `auto_delete = true`, so the pair
would be deleted with the server and a replacement would come up on new addresses. `egress-ip.tf`
**adopts that pair** by import and sets `auto_delete = false` and `delete_protection = true`, with
`prevent_destroy` in tofu. The published set is therefore the box's **current** addresses.

**Why it adopts rather than creates.** Assigning a *new* Primary IP to an existing server needs the
server powered off, and a server holds only one Primary IP per family, so it would also change the
address the deploy path SSHes to (`DEPLOY_HOST`). Adopting the attached pair is an in-place API
update on the IP objects:

- the server is **not** stopped, rebooted or modified (its plan line is no-op);
- the addresses do **not** change, so `DEPLOY_HOST`, the firewall, Caddy, the Cloudflare Tunnel and
  every DNS record are untouched. None of them names the box's address: public traffic arrives
  through the tunnel, which cloudflared dials outward;
- expected downtime: **none**.

**How it is applied.** By hand, from a read plan ("Applying" above):

```sh
tofu init -backend-config=backend.hcl
tofu plan -out=tfplan        # expect exactly: 2 to import, 0 to add, 2 to change, 0 to destroy
tofu apply tfplan
```

If the plan shows **anything** on `hcloud_server.cp`, or any add, destroy or replace, stop: it is
not this change. If an import fails with *Cannot import non-existent remote object*, the server's
address has already changed; re-read it before publishing anything.

Health check after the apply (it should never have dipped):

```sh
curl -fsSL -o /dev/null -w '%{http_code}\n' https://alethialabs.io/   # expect 200
```

**Publishing the set** is a separate, gated step: do **not** write the value to the vault until it is
cleared (alethialabs-io/harness#14). When it is, the value is CIDRs, IPv4 first, comma-separated,
exactly what the output prints:

```sh
tofu output -raw egress_ips_published   # e.g. 203.0.113.7/32,2001:db8:1:2::/64
```

It is stored in `alethia/prod/env` as `ALETHIA_EGRESS_IPS` (a merge into the existing secret, never
printed). Reaching the console container also needs the key in `scripts/ci/assemble-env.sh`; that
line belongs to EDN-E8 (#6897), which reads it.

**What reaches the outside from which address.** Containers on the default Docker bridge are
NAT-ed to the host's IPv4, so deliveries leave from the IPv4 today. The IPv6 /64 is published too
so that enabling IPv6 in Docker later is not a change to the set.

**Changing the set** is announced to customers **30 days ahead** (spec §7.1). That covers moving
hosted delivery off this box (for example onto the hosted shadow), adding an address, and replacing
the server. A replacement is already the deliberate two-step in "Delete protection"; its second
step must also create the new server with
`public_net { ipv4 = hcloud_primary_ip.egress_v4.id, ipv6 = hcloud_primary_ip.egress_v6.id }` and
drop the `assignee_*` arguments in `egress-ip.tf` (they would otherwise form a cycle). Without
that, the new server comes up on fresh addresses and the published set is wrong.

## Company mail — Google Workspace (#7261)

Mail for the `alethialabs.io` apex is Google Workspace, since 2026-11-22. `mail.tf` declares the
four apex records Workspace needs. They were created by hand and then imported:

| Record | Value | Adopted by |
|---|---|---|
| `MX` `@` | `1 smtp.google.com` | import, literal id |
| `TXT` `@` | `v=spf1 include:_spf.google.com ~all` | import, literal id |
| `TXT` `google._domainkey` | Google DKIM, 2048-bit | import, literal id |
| `TXT` `@` | `google-site-verification=…` | import, literal id |

The apex addresses the product prints (`support@`, `sales@`, `legal@`, `privacy@`, `security@`,
`feedback@`, `dmarc@`) are aliases of one Workspace user, configured in the Workspace admin console.
Google rejects unknown local-parts. There is no catch-all. `_dmarc` is unchanged and is not declared here.

**SES does not use the apex records.** SES signs with its own Easy DKIM selectors, and reads
nothing from the apex MX or SPF. Do not add an SES or Cloudflare `include:` to the apex SPF.

### SES custom MAIL FROM — `bounce.alethialabs.io` (#7248, #8566)

SES sends with the envelope sender on `bounce.alethialabs.io`, so SPF aligns with the apex as well as
DKIM. The MAIL FROM attribute on the SES identity is in the ops repo (#7248). Its two DNS records are
here: `mail.tf` declares them. They were published by hand on 2026-11-30 and then imported.

| Record | Value | Adopted by |
|---|---|---|
| `MX` `bounce` | `10 feedback-smtp.eu-central-1.amazonses.com` | import, literal id |
| `TXT` `bounce` | `v=spf1 include:amazonses.com ~all` | import, literal id |

Both have TTL 3600, and the Cloudflare record comment they were published with is declared verbatim.
If the MX does not resolve, SES falls back to the `amazonses.com` MAIL FROM (`USE_DEFAULT_VALUE`).
Mail still goes out, but SPF stops aligning. The region in the MX host must match the identity's
sending region.

```sh
dig +short MX bounce.alethialabs.io   # expect exactly: 10 feedback-smtp.eu-central-1.amazonses.com.
```

### Cloudflare Email Routing is disabled and retired

Cloudflare Email Routing for the zone was **disabled out of band on 2026-11-22**. While it was
enabled, Cloudflare kept its own locked `route{1,2,3}.mx.cloudflare.net` records on the apex,
refused to add any other MX, and re-added its records on a re-sync after they had been removed by
hand. Disabling it removed those three MX records and its `cf2024-1._domainkey` record. The Google
MX was added after that.

`email-routing.tf` and `email-routing-imports.tf` are deleted, together with the
`manage_email_routing`, `email_forward_to`, `email_routing_address_id` and `email_routing_rule_ids`
inputs and the workflow lines that loaded them. A stale `MANAGE_EMAIL_ROUTING` key in the secret
does nothing: the workflow no longer reads it, and tofu ignores an undeclared `TF_VAR_`. Nothing in
this stack declares `cloudflare_email_routing_settings`, whose create is the call that enables
routing. No routing object was ever in this stack's state.

**Disabled is not empty.** On 2026-12-03 (#4374) the zone's routing read `enabled: false`, status
`unconfigured`, but the account still held the old routing rules (one per address), an enabled
drop catch-all and the destination addresses. They do nothing while routing is off. Re-enabling
routing for the zone, for any reason, would re-arm them, so delete them in the dashboard first.

Check that only Google is on the apex:

```sh
dig +short MX alethialabs.io     # expect exactly: 1 smtp.google.com.
```

### Looking up a record id

Use this to find the id of a live record that has to be adopted by an `import` block. The token
needs DNS read on the zone:

```sh
curl -s -H "Authorization: Bearer $CLOUDFLARE_API_TOKEN" \
  "https://api.cloudflare.com/client/v4/zones/$CLOUDFLARE_ZONE_ID/dns_records?per_page=100" \
  | jq -r '.result[] | select(.type == "MX" or .type == "TXT") | [.id, .type, .name, .content] | @tsv'
```

Here, run it as `pnpm creds prod-env -- bash -c '…'`, so the token stays in the child's
environment.

### Inbound support mail — `inbound.alethialabs.io` (#7249, #7246)

Inbound support mail to the console does not use the apex (maintainer ruling 2026-12-03, transport C).
A Google Workspace routing rule also delivers `support@` to `support@inbound.alethialabs.io`. That
subdomain's MX points at SES receiving in the `alethia-email` account, where a receipt rule stores the
raw message in S3 and notifies the console over SNS. The SES side is in the ops repo,
`infra/email-ses-account/inbound.tf`. `inbound-mail.tf` declares the one DNS record and adopts the copy
published by hand on 2026-12-03:

| Record | Value | Adopted by |
|---|---|---|
| `MX` `inbound` | `10 inbound-smtp.eu-central-1.amazonaws.com` | import, literal id |

**The Workspace half is an admin-console step, not code** (a super admin, once):

1. Google Admin console → **Apps → Google Workspace → Gmail → Routing**, at the top-level
   organizational unit.
2. **Routing → Configure** (add a setting). Description: `support@ → console (SES inbound)`.
3. **Email messages to affect:** *Inbound* and *Internal – receiving*.
4. **Envelope filter:** *Only affect specific envelope recipients* → *Single email address* →
   `support@alethialabs.io`.
5. **For the above types of messages, do the following:** *Modify message* → **Also deliver to** →
   *Add more recipients* → **Add** → *Advanced* → *Change envelope recipient* → *Replace recipient*
   → `support@inbound.alethialabs.io`.
6. In the same recipient's options, under **Spam**, tick *Do not deliver spam to this recipient*,
   so only mail Google accepted as non-spam reaches the console. Save.
7. Test: send a message to `support@alethialabs.io` from an outside mailbox. It arrives in the
   Workspace inbox as before, and an object appears under `support/` in
   `alethia-support-inbound-604925221417` within a minute.

If `support@` is an alias of a user rather than a user or group, the envelope recipient Google
matches is still `support@alethialabs.io`, so the same filter applies.

There is no SPF or DKIM record on `inbound`, because nothing sends from it. Cloudflare Email Routing
stays disabled, so the Worker design (and its open question about the apex MX) is retired.

```sh
dig +short MX inbound.alethialabs.io   # expect exactly: 10 inbound-smtp.eu-central-1.amazonaws.com.
dig +short MX alethialabs.io           # still exactly:  1 smtp.google.com.
```
