// SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
// SPDX-License-Identifier: AGPL-3.0-only

import { bucketDaily, sortItems, type DailyRow } from "../aggregate";
import { normaliseDay, type ReportWindow } from "../dates";
import { isRecord, num, run, runJson } from "../exec";
import { awsLeaksFromMappings } from "../leaks";
import type { Breakdown, CloudResult, Leak, LeakResult, LineItem, ScheduledDeletion } from "../types";

/**
 * AWS spend from Cost Explorer `GetCostAndUsage`, through the `aws` CLI on the runner, for EVERY
 * account the report is given credentials to. A member account's Cost Explorer sees only that
 * account's spend, but an Organization's PAYER (management) account sees every member's. So when an
 * account is marked `payer` and reads, its figures ARE the AWS row and the members' own readings are
 * not added on top (that would count the e2e account twice); without a readable payer the readings
 * are summed (`combineAwsAccounts`).
 *
 * Calls, each billed by AWS at USD 0.01, PER ACCOUNT: one DAILY query grouped by SERVICE spanning
 * every window, one per `alethia:*` tag key over the last seven days, and — with
 * `groupByLinkedAccount`, or always for a `payer` account — one grouped by LINKED_ACCOUNT. With the
 * defaults, a payer and one member that is nine requests a week.
 */
export interface AwsConfig {
	/** Cost-allocation tag keys to break the last 7 days down by. */
	tagKeys: string[];
	/**
	 * Also group by LINKED_ACCOUNT. Meaningful only on an Organization's PAYER account, where Cost
	 * Explorer sees every member; on a standalone account it returns one group. Off by default.
	 */
	groupByLinkedAccount: boolean;
	/** Regions the e2e leak scan reads; the tagging API is regional. */
	leakRegions: string[];
}

/**
 * One AWS account the report reads, and how its credentials arrived. The platform account's come
 * from the ambient environment (aws-actions/configure-aws-credentials' exported variables); every
 * other account's from a named CLI profile, because a second exported set would overwrite the first.
 */
export interface AwsAccount {
	/** The short name the report shows: `platform`, `e2e`. */
	name: string;
	/**
	 * The named CLI profile to pass as `--profile`, or undefined for the ambient credentials. The
	 * flag, not AWS_PROFILE: the CLI ranks exported key variables ABOVE AWS_PROFILE, so the env var
	 * would silently read the platform account twice; `--profile` outranks them.
	 */
	profile?: string;
	/**
	 * This account is the Organization's payer, whose Cost Explorer already includes every member
	 * account's spend. Its reading is always also grouped by LINKED_ACCOUNT, for the split.
	 */
	payer?: boolean;
	/** Whether this account's credential step succeeded. */
	ready: boolean;
	/** Why it did not, naming the fix. */
	reason: string;
}

/** One account's reading, before it is summed into the AWS row. */
export type AwsAccountResult =
	| {
			account: string;
			status: "ok";
			/** Read from the Organization's payer account: these figures include every member's. */
			payer?: boolean;
			currency: string;
			last7: number;
			prior7: number;
			mtd: number | null;
			lineItems: LineItem[];
			breakdowns: Breakdown[];
			notes: string[];
	  }
	| { account: string; status: "unreadable"; reason: string };

/** The tag keys the infra stamps on every resource (packages/core/cloud/tags.go via classification_tags). */
export const DEFAULT_AWS_TAG_KEYS = ["alethia:project-id", "alethia:environment-id", "alethia:e2e-run"];

/** A CE group key may be a tag rendered `key$value`; this turns it into the value, or a placeholder. */
export function ceGroupLabel(key: string): string {
	const i = key.indexOf("$");
	if (i === -1) return key;
	const value = key.slice(i + 1);
	return value === "" ? "(untagged)" : value;
}

/**
 * Flattens `GetCostAndUsage` pages into daily rows. Each group's first key is the row key; a result
 * with no groups (a period with no spend) contributes nothing. The unit is checked so a mixed-currency
 * response cannot be summed as one number.
 */
export function parseCeResults(pages: unknown[]): { rows: DailyRow[]; currency: string | null; estimated: boolean } {
	const rows: DailyRow[] = [];
	let currency: string | null = null;
	let estimated = false;
	for (const page of pages) {
		if (!isRecord(page) || !Array.isArray(page.ResultsByTime)) continue;
		for (const r of page.ResultsByTime) {
			if (!isRecord(r)) continue;
			if (r.Estimated === true) estimated = true;
			const start = isRecord(r.TimePeriod) && typeof r.TimePeriod.Start === "string" ? normaliseDay(r.TimePeriod.Start) : null;
			if (!start || !Array.isArray(r.Groups)) continue;
			for (const g of r.Groups) {
				if (!isRecord(g) || !Array.isArray(g.Keys) || !isRecord(g.Metrics)) continue;
				const metric = g.Metrics.UnblendedCost;
				if (!isRecord(metric)) continue;
				const amount = num(metric.Amount);
				const unit = typeof metric.Unit === "string" ? metric.Unit : null;
				if (amount === null || unit === null) continue;
				if (currency !== null && unit !== currency) {
					throw new Error(`Cost Explorer returned two currencies (${currency}, ${unit}) in one query`);
				}
				currency = unit;
				rows.push({ date: start, key: String(g.Keys[0] ?? "?"), amount });
			}
		}
	}
	return { rows, currency, estimated };
}

/** Sums daily rows per CE group label over the last seven days. */
function last7ByLabel(rows: DailyRow[], w: ReportWindow): LineItem[] {
	const m = new Map<string, number>();
	for (const r of rows) {
		if (r.date < w.last7Start || r.date >= w.today) continue;
		const label = ceGroupLabel(r.key);
		m.set(label, (m.get(label) ?? 0) + r.amount);
	}
	return sortItems([...m].map(([label, amount]) => ({ label, amount })));
}

/** Appends `--profile` for an account read through a named profile; the ambient account adds nothing. */
export function withProfile(args: string[], profile: string | undefined): string[] {
	return profile ? [...args, "--profile", profile] : args;
}

/**
 * Every Cost Explorer query leaves out Credit and Refund records. AWS runs on promotional credits
 * (founder ruling 2026-12-20), and CE posts the credit as a NEGATIVE record when the month closes:
 * with it included, a closed month nets to zero and the report would say AWS cost nothing. The
 * figure that matters for a credit-funded cloud is what it BURNS, which is usage before credits.
 */
export const CE_EXCLUDE_CREDITS = JSON.stringify({ Not: { Dimensions: { Key: "RECORD_TYPE", Values: ["Credit", "Refund"] } } });

/** Runs one paginated GetCostAndUsage. */
async function getCostAndUsage(start: string, end: string, groupBy: string, profile: string | undefined): Promise<unknown[]> {
	const pages: unknown[] = [];
	let token: string | undefined;
	for (let i = 0; i < 20; i++) {
		const args = [
			"ce",
			"get-cost-and-usage",
			"--time-period",
			`Start=${start},End=${end}`,
			"--granularity",
			"DAILY",
			"--metrics",
			"UnblendedCost",
			"--group-by",
			groupBy,
			"--filter",
			CE_EXCLUDE_CREDITS,
			"--output",
			"json",
		];
		if (token) args.push("--next-page-token", token);
		const page = await runJson("aws", withProfile(args, profile));
		pages.push(page);
		token = isRecord(page) && typeof page.NextPageToken === "string" ? page.NextPageToken : undefined;
		if (!token) break;
	}
	return pages;
}

/** Reads ONE account's spend. Never throws: a failure is returned as `unreadable` with the reason. */
export async function readAwsAccount(w: ReportWindow, cfg: AwsConfig, account: AwsAccount): Promise<AwsAccountResult> {
	const { name, profile } = account;
	if (!account.ready) return { account: name, status: "unreadable", reason: account.reason };
	try {
		const svc = parseCeResults(await getCostAndUsage(w.queryStart, w.today, "Type=DIMENSION,Key=SERVICE", profile));
		const b = bucketDaily(svc.rows, w);
		const currency = svc.currency ?? "USD";
		const notes: string[] = ["Usage before credits: Cost Explorer's Credit and Refund records are left out, so this is what the account burns."];
		if (svc.estimated) notes.push("Cost Explorer marks part of this period as estimated (the most recent ~24h settle later).");

		const breakdowns: Breakdown[] = [];
		for (const key of cfg.tagKeys) {
			try {
				const t = parseCeResults(await getCostAndUsage(w.last7Start, w.today, `Type=TAG,Key=${key}`, profile));
				const items = last7ByLabel(t.rows, w);
				if (items.length === 1 && items[0]?.label === "(untagged)") {
					notes.push(`Tag ${key}: every cost is untagged — it is probably not activated as a cost-allocation tag (Billing → Cost allocation tags).`);
				}
				breakdowns.push({ title: `Last 7 days by ${key}`, items: items.slice(0, 10) });
			} catch (err) {
				notes.push(`Tag ${key} breakdown not readable — ${err instanceof Error ? err.message : String(err)}`);
			}
		}
		if (cfg.groupByLinkedAccount || account.payer) {
			try {
				const la = parseCeResults(await getCostAndUsage(w.last7Start, w.today, "Type=DIMENSION,Key=LINKED_ACCOUNT", profile));
				breakdowns.push({ title: "Last 7 days by linked account", items: last7ByLabel(la.rows, w) });
			} catch (err) {
				notes.push(`Linked-account breakdown not readable — ${err instanceof Error ? err.message : String(err)}`);
			}
		}
		return {
			account: name,
			status: "ok",
			...(account.payer ? { payer: true } : {}),
			currency,
			last7: b.last7,
			prior7: b.prior7,
			mtd: b.mtd,
			lineItems: b.byKeyLast7,
			breakdowns,
			notes,
		};
	} catch (err) {
		return { account: name, status: "unreadable", reason: err instanceof Error ? err.message : String(err) };
	}
}

/**
 * Sums the per-account readings into the ONE AWS row the report shows. Pure.
 *
 * - A readable PAYER account's reading is the whole row: its Cost Explorer already covers every
 *   member account, so the members' own readings are not added again, and a note says so by name.
 *
 * - Every readable account in the first readable account's currency is summed. MTD is unknown when
 *   any summed account's is (the 1st of the month), never a partial sum.
 * - With more than one account, each line item, breakdown and note is labelled with its account, and
 *   a "by account" breakdown shows the split.
 * - An account that could not be read — or whose currency cannot be added to the others — is left out
 *   of the figures and SAID to be, as the first note, so a partial AWS row cannot pass for a whole one.
 * - Only when NO account is readable is the AWS row itself unreadable, with every account's reason.
 */
export function combineAwsAccounts(results: AwsAccountResult[]): CloudResult {
	const multi = results.length > 1;
	const tag = (account: string, text: string) => (multi ? `${account}: ${text}` : text);
	const ok = results.flatMap((r) => (r.status === "ok" ? [r] : []));
	const payer = ok.find((r) => r.payer);
	if (payer) {
		const members = results.filter((r) => r !== payer).map((r) => r.account);
		const inside = members.length
			? [`${members.join(", ")} ${members.length === 1 ? "account is" : "accounts are"} inside the ${payer.account} account's consolidated (payer) figures, so ${members.length === 1 ? "it is" : "they are"} not added again.`]
			: [];
		return {
			cloud: "aws",
			status: "ok",
			currency: payer.currency,
			last7: payer.last7,
			prior7: payer.prior7,
			mtd: payer.mtd,
			estimate: false,
			lineItemBasis: "7d",
			lineItems: payer.lineItems,
			breakdowns: payer.breakdowns,
			notes: [...inside, ...payer.notes],
		};
	}
	const first = ok[0];
	if (!first) {
		const reason = results.map((r) => (r.status === "unreadable" ? tag(r.account, r.reason) : "")).filter(Boolean).join("; ");
		return { cloud: "aws", status: "unreadable", reason: reason || "no AWS account was configured" };
	}
	const currency = first.currency;
	const summed = ok.filter((r) => r.currency === currency);
	const gaps: string[] = [];
	for (const r of results) {
		if (r.status === "unreadable") gaps.push(`${r.account} account not readable — ${r.reason}. The AWS figures leave it out.`);
		else if (r.currency !== currency) gaps.push(`${r.account} account reports in ${r.currency}, not ${currency}, so it is not added to the AWS figures.`);
	}

	const sum = (f: (r: (typeof summed)[number]) => number) => summed.reduce((a, r) => a + f(r), 0);
	const mtds = summed.map((r) => r.mtd);
	const breakdowns: Breakdown[] = [];
	if (multi) {
		breakdowns.push({
			title: "Last 7 days by account",
			items: sortItems(summed.map((r) => ({ label: r.account, amount: r.last7 }))),
		});
	}
	for (const r of summed) {
		for (const b of r.breakdowns) breakdowns.push(multi ? { title: `${b.title} (${r.account})`, items: b.items } : b);
	}
	return {
		cloud: "aws",
		status: "ok",
		currency,
		last7: sum((r) => r.last7),
		prior7: sum((r) => r.prior7),
		mtd: mtds.some((m) => m === null) ? null : mtds.reduce<number>((a, m) => a + (m ?? 0), 0),
		estimate: false,
		lineItemBasis: "7d",
		lineItems: sortItems(summed.flatMap((r) => r.lineItems.map((i) => ({ label: tag(r.account, i.label), amount: i.amount })))),
		breakdowns,
		notes: [...gaps, ...summed.flatMap((r) => r.notes.map((n) => tag(r.account, n)))],
	};
}

/** Reads AWS spend across every account, summed into one row. Never throws. */
export async function readAws(w: ReportWindow, cfg: AwsConfig, accounts: AwsAccount[]): Promise<CloudResult> {
	return combineAwsAccounts(await Promise.all(accounts.map((a) => readAwsAccount(w, cfg, a))));
}

/**
 * The e2e leak scan of one account: every live resource carrying an e2e handle, in each configured
 * region. `label` names the account in the scope or the reason when the report reads more than one.
 */
export async function scanAwsAccountLeaks(cfg: AwsConfig, account: AwsAccount, label: boolean): Promise<LeakResult> {
	const prefix = label ? `${account.name} account — ` : "";
	if (!account.ready) return { cloud: "aws", status: "unreadable", reason: `${prefix}${account.reason}` };
	try {
		const mappings: unknown[] = [];
		for (const region of cfg.leakRegions) {
			for (const key of ["alethia:project-id", "alethia:e2e-run"]) {
				// The CLI paginates get-resources itself.
				const out = await runJson(
					"aws",
					withProfile(["resourcegroupstaggingapi", "get-resources", "--region", region, "--tag-filters", `Key=${key}`, "--output", "json"], account.profile),
				);
				if (isRecord(out) && Array.isArray(out.ResourceTagMappingList)) mappings.push(...out.ResourceTagMappingList);
			}
		}
		const tagged = awsLeaksFromMappings(mappings.filter(isRecord));
		const verified = await verifyAwsLeaks(tagged, account.profile);
		const unverifiedReasons = [...new Set(verified.leaks.flatMap((l) => (l.state === "unverified" && l.reason ? [l.reason] : [])))];
		const detail = [
			`${prefix}tagging API in ${cfg.leakRegions.join(", ")}, each hit checked with a describe call`,
			verified.ghosts > 0 ? `${verified.ghosts} already-deleted resource(s) the tagging API still lists left out` : "",
			unverifiedReasons.length > 0 ? `could not confirm some: ${unverifiedReasons.slice(0, 3).join("; ")}` : "",
		].filter(Boolean);
		return {
			cloud: "aws",
			status: "ok",
			leaks: verified.leaks.map((l) => ({ cloud: l.cloud, id: l.id, kind: l.kind, handle: l.handle, key: l.key, ...(l.state ? { state: l.state } : {}) })),
			scheduled: verified.scheduled,
			ghosts: verified.ghosts,
			scope: detail.join(" — "),
		};
	} catch (err) {
		return { cloud: "aws", status: "unreadable", reason: `${prefix}${err instanceof Error ? err.message : String(err)}` };
	}
}

/** The leak scan of every account, one result each, so an unscanned account is named, not hidden. */
export function scanAwsLeaks(cfg: AwsConfig, accounts: AwsAccount[]): Promise<LeakResult[]> {
	return Promise.all(accounts.map((a) => scanAwsAccountLeaks(cfg, a, accounts.length > 1)));
}

/**
 * Reads the prod vault (`alethia/prod/env`) and returns the keys the email send needs (the SES
 * sender of the alethia-email account and the from-addresses). The values are returned, never
 * printed; the caller masks the credentials before anything is logged.
 */
export async function readVault(secretId: string, region: string): Promise<Record<string, string>> {
	const out = await runJson("aws", ["secretsmanager", "get-secret-value", "--secret-id", secretId, "--region", region, "--output", "json"]);
	if (!isRecord(out) || typeof out.SecretString !== "string") throw new Error(`${secretId} has no SecretString`);
	const blob: unknown = JSON.parse(out.SecretString);
	if (!isRecord(blob)) throw new Error(`${secretId} is not a JSON object`);
	const keys: Record<string, string> = {};
	for (const k of [
		"ALETHIA_SES_REGION",
		"ALETHIA_SES_ACCESS_KEY_ID",
		"ALETHIA_SES_SECRET_ACCESS_KEY",
		"ALETHIA_SES_GENERAL_CONFIG_SET",
		"EMAIL_FROM",
		"AUTH_EMAIL_FROM",
	]) {
		const v = blob[k];
		if (typeof v === "string" && v !== "") keys[k] = v;
	}
	return keys;
}

/** What one describe call says about a resource the tagging API attributed to an e2e run. */
export type LeakVerdict =
	| { state: "live" }
	| { state: "gone" }
	| { state: "scheduled"; deletionDate: string | null }
	| { state: "unverified"; reason: string };

/** How to ask AWS about one resource: the CLI call, the error that means "it does not exist", and how to read an answer. */
export interface DescribeProbe {
	args: string[];
	gone: RegExp;
	read: (out: unknown) => LeakVerdict;
}

/** Turns a provider timestamp (ISO string or epoch seconds) into `YYYY-MM-DD`. */
export function isoDay(v: unknown): string | null {
	if (typeof v === "string" && /^\d{4}-\d{2}-\d{2}/.test(v)) return v.slice(0, 10);
	if (typeof v === "number" && Number.isFinite(v)) return new Date(v * 1000).toISOString().slice(0, 10);
	return null;
}

/** Reads a nested field by path, or undefined. */
function at(v: unknown, ...path: (string | number)[]): unknown {
	let cur: unknown = v;
	for (const p of path) {
		if (typeof p === "number") {
			if (!Array.isArray(cur)) return undefined;
			cur = cur[p];
		} else {
			if (!isRecord(cur)) return undefined;
			cur = cur[p];
		}
	}
	return cur;
}

/** `live` unless the state string is one of `goneStates` / `endingStates`. */
function byState(state: unknown, goneStates: string[], endingStates: string[] = []): LeakVerdict {
	const s = typeof state === "string" ? state.toLowerCase() : "";
	if (s === "") return { state: "unverified", reason: "the describe answered without a state" };
	if (goneStates.includes(s)) return { state: "gone" };
	if (endingStates.includes(s)) return { state: "scheduled", deletionDate: null };
	return { state: "live" };
}

/** Present in the answer ⇒ live; an empty list ⇒ gone. */
function present(list: unknown): LeakVerdict {
	return Array.isArray(list) && list.length > 0 ? { state: "live" } : { state: "gone" };
}

/** The EC2 id-specific NotFound codes (InvalidInstanceID.NotFound, InvalidVpcEndpointId.NotFound, …). */
const EC2_GONE = /Invalid[A-Za-z]+\.NotFound|NatGatewayNotFound/;

/**
 * The describe call for a resource ARN, or null for a type this report has no describe for (it is
 * then listed as `unverified`, never dropped). Every call is read-only; the spend-reporter roles
 * hold exactly these Describe/Get actions (infra/aws-oidc/spend-reporter.tf in this repo,
 * infra/aws-e2e/spend-reporter.tf in the public one).
 */
export function describeProbe(arn: string): DescribeProbe | null {
	const parts = arn.split(":");
	const service = parts[2] ?? "";
	const region = parts[3] || "us-east-1";
	const resource = parts.slice(5).join(":");
	// The type ends at the first `/` or `:` (`instance/i-1`, `subgrp:name`, `log-group:/aws/eks/x`).
	const sep = resource.search(/[:/]/);
	const type = sep === -1 ? resource : resource.slice(0, sep);
	const id = sep === -1 ? "" : resource.slice(sep + 1);
	const r = ["--region", region, "--output", "json"];
	const ec2 = (cmd: string, idFlag: string, read: (o: unknown) => LeakVerdict): DescribeProbe => ({
		args: ["ec2", cmd, idFlag, id, ...r],
		gone: EC2_GONE,
		read,
	});
	switch (`${service}:${type}`) {
		case "kms:key":
			return {
				args: ["kms", "describe-key", "--key-id", arn, ...r],
				gone: /NotFoundException/,
				read: (o) => {
					const state = at(o, "KeyMetadata", "KeyState");
					if (state === "PendingDeletion" || state === "PendingReplicaDeletion") {
						return { state: "scheduled", deletionDate: isoDay(at(o, "KeyMetadata", "DeletionDate")) };
					}
					return typeof state === "string" ? { state: "live" } : { state: "unverified", reason: "kms describe-key answered without a KeyState" };
				},
			};
		case "ec2:instance":
			return ec2("describe-instances", "--instance-ids", (o) =>
				byState(at(o, "Reservations", 0, "Instances", 0, "State", "Name"), ["terminated"], ["shutting-down"]),
			);
		case "ec2:vpc-endpoint":
			return ec2("describe-vpc-endpoints", "--vpc-endpoint-ids", (o) => byState(at(o, "VpcEndpoints", 0, "State"), ["deleted"], ["deleting"]));
		case "ec2:network-interface":
			return ec2("describe-network-interfaces", "--network-interface-ids", (o) => present(at(o, "NetworkInterfaces")));
		case "ec2:launch-template":
			return ec2("describe-launch-templates", "--launch-template-ids", (o) => present(at(o, "LaunchTemplates")));
		case "ec2:vpc":
			return ec2("describe-vpcs", "--vpc-ids", (o) => present(at(o, "Vpcs")));
		case "ec2:subnet":
			return ec2("describe-subnets", "--subnet-ids", (o) => present(at(o, "Subnets")));
		case "ec2:security-group":
			return ec2("describe-security-groups", "--group-ids", (o) => present(at(o, "SecurityGroups")));
		case "ec2:volume":
			return ec2("describe-volumes", "--volume-ids", (o) => byState(at(o, "Volumes", 0, "State"), ["deleted"], ["deleting"]));
		case "ec2:natgateway":
			return ec2("describe-nat-gateways", "--nat-gateway-ids", (o) => byState(at(o, "NatGateways", 0, "State"), ["deleted"], ["deleting"]));
		case "logs:log-group": {
			const name = id.replace(/:\*$/, "");
			return {
				args: ["logs", "describe-log-groups", "--log-group-name-prefix", name, ...r],
				gone: /ResourceNotFoundException/,
				read: (o) => {
					const groups = at(o, "logGroups");
					return Array.isArray(groups) && groups.some((g) => isRecord(g) && g.logGroupName === name) ? { state: "live" } : { state: "gone" };
				},
			};
		}
		case "iam:policy":
			return { args: ["iam", "get-policy", "--policy-arn", arn, "--output", "json"], gone: /NoSuchEntity/, read: () => ({ state: "live" }) };
		case "iam:role":
			return {
				args: ["iam", "get-role", "--role-name", id.split("/").pop() ?? id, "--output", "json"],
				gone: /NoSuchEntity/,
				read: () => ({ state: "live" }),
			};
		case "rds:subgrp":
			return {
				args: ["rds", "describe-db-subnet-groups", "--db-subnet-group-name", id, ...r],
				gone: /DBSubnetGroupNotFoundFault/,
				read: (o) => present(at(o, "DBSubnetGroups")),
			};
		case "events:rule": {
			// rule/<name> on the default bus, rule/<bus>/<name> on any other.
			const segs = id.split("/");
			const name = segs.pop() ?? id;
			const bus = segs.length > 0 ? ["--event-bus-name", segs.join("/")] : [];
			return { args: ["events", "describe-rule", "--name", name, ...bus, ...r], gone: /ResourceNotFoundException/, read: () => ({ state: "live" }) };
		}
		case "eks:cluster":
			return {
				args: ["eks", "describe-cluster", "--name", id, ...r],
				gone: /ResourceNotFoundException/,
				read: (o) => byState(at(o, "cluster", "status"), [], ["deleting"]),
			};
		default:
			return null;
	}
}

/** Asks AWS about one resource. Never throws: a failed describe is `unverified` with the CLI's reason. */
export async function verifyAwsResource(
	arn: string,
	profile: string | undefined,
	exec: (cmd: string, args: string[]) => Promise<string> = run,
): Promise<LeakVerdict> {
	const probe = describeProbe(arn);
	if (!probe) return { state: "unverified", reason: "no describe call for this resource type here" };
	try {
		const out = await exec("aws", withProfile(probe.args, profile));
		return probe.read(out.trim() === "" ? {} : JSON.parse(out));
	} catch (err) {
		const msg = err instanceof Error ? err.message : String(err);
		if (probe.gone.test(msg)) return { state: "gone" };
		// Name the cause, not the resource: one denied action is usually the reason for every row.
		const code = /\(([A-Za-z.]+)\)/.exec(msg)?.[1] ?? "describe failed";
		return { state: "unverified", reason: `${probe.args[0]} ${probe.args[1]}: ${code}` };
	}
}

/** Runs `fn` over `items` with at most `limit` in flight, keeping order. */
async function mapLimit<T, R>(items: T[], limit: number, fn: (x: T) => Promise<R>): Promise<R[]> {
	const out: R[] = new Array<R>(items.length);
	let next = 0;
	const worker = async () => {
		while (next < items.length) {
			const i = next++;
			const item = items[i];
			if (item !== undefined) out[i] = await fn(item);
		}
	};
	await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
	return out;
}

/**
 * Checks every tagged resource with a describe call. The tagging API keeps listing a terminated
 * instance, a deleted ENI or VPC endpoint for hours, and a KMS key for its whole 7–30 day waiting
 * period — 80 of the 84 "leaks" in the 2026-12-21 email were those. Result: the leaks that are
 * still standing (or could not be checked, marked so), the ones scheduled for deletion, and how
 * many were already gone. Never throws.
 */
export async function verifyAwsLeaks(
	tagged: Leak[],
	profile: string | undefined,
	exec?: (cmd: string, args: string[]) => Promise<string>,
): Promise<{ leaks: (Leak & { reason?: string })[]; scheduled: ScheduledDeletion[]; ghosts: number }> {
	const verdicts = await mapLimit(tagged, 8, (l) => verifyAwsResource(l.id, profile, exec));
	const leaks: (Leak & { reason?: string })[] = [];
	const scheduled: ScheduledDeletion[] = [];
	let ghosts = 0;
	tagged.forEach((l, i) => {
		const v = verdicts[i];
		if (!v || v.state === "unverified") leaks.push({ ...l, state: "unverified", reason: v?.state === "unverified" ? v.reason : "not checked" });
		else if (v.state === "live") leaks.push({ ...l, state: "live" });
		else if (v.state === "scheduled") scheduled.push({ cloud: l.cloud, id: l.id, kind: l.kind, handle: l.handle, deletionDate: v.deletionDate });
		else ghosts += 1;
	});
	return { leaks, scheduled, ghosts };
}
