-- SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
-- SPDX-License-Identifier: AGPL-3.0-only
--
-- Connector trust identifiers that more than one organization has connected: an AWS or Alibaba
-- role ARN, an AWS account, an Azure tenant/client pair, a GCP WIF pool + service account, or a
-- verified account. Each row names the identifier, how many organizations hold it, and those
-- organizations as `<id>:<slug>`. Reads ops_readonly views only (alethialabs#9675).

WITH t AS (
  SELECT org_id, 'aws-role' AS kind, role_arn AS ident
    FROM ops_readonly.cloud_identity_trust
   WHERE provider = 'aws' AND role_arn IS NOT NULL
  UNION ALL
  SELECT org_id, 'aws-account', coalesce(account_id, verified_account_id)
    FROM ops_readonly.cloud_identity_trust
   WHERE provider = 'aws' AND coalesce(account_id, verified_account_id) IS NOT NULL
  UNION ALL
  SELECT org_id, 'alibaba-role', role_arn
    FROM ops_readonly.cloud_identity_trust
   WHERE provider = 'alibaba' AND role_arn IS NOT NULL
  UNION ALL
  SELECT org_id, 'azure-identity', tenant_id || '/' || client_id
    FROM ops_readonly.cloud_identity_trust
   WHERE provider = 'azure' AND tenant_id IS NOT NULL AND client_id IS NOT NULL
  UNION ALL
  SELECT org_id, 'gcp-wif', wif_audience || ' ' || coalesce(wif_service_account_url, '')
    FROM ops_readonly.cloud_identity_trust
   WHERE provider = 'gcp' AND wif_audience IS NOT NULL
  UNION ALL
  SELECT org_id, 'verified-account-' || provider::text, verified_account_id
    FROM ops_readonly.cloud_identity_trust
   WHERE verified_account_id IS NOT NULL
)
SELECT t.kind,
       t.ident,
       count(DISTINCT t.org_id) AS orgs,
       string_agg(DISTINCT t.org_id::text || ':' || coalesce(o.slug, '?'), ' ') AS org_ids
  FROM t
  LEFT JOIN ops_readonly.organizations o ON o.id = t.org_id
 GROUP BY t.kind, t.ident
HAVING count(DISTINCT t.org_id) > 1
 ORDER BY orgs DESC, t.kind, t.ident;

-- The denominator: connections per provider and status, and how many organizations hold them.
SELECT provider::text AS provider,
       status::text AS status,
       count(*) AS connections,
       count(DISTINCT org_id) AS orgs
  FROM ops_readonly.cloud_identity_trust
 GROUP BY provider, status
 ORDER BY provider, status;
