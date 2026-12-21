// SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
// SPDX-License-Identifier: AGPL-3.0-only

// The 2026-12-21 email's two false alarms, pinned. (1) Azure was red-flagged at EUR 37.84 against a
// EUR 15 weekly threshold while running on sponsorship credits with no weekly cap. (2) 84 resources
// "still carried an e2e handle", 80 of them KMS keys in their deletion window or a terminated
// instance, a deleted ENI and a deleted VPC endpoint the tagging API had not yet forgotten.

import { describe, expect, it } from "vitest";
import { buildReport, CREDIT_RUNWAY_FLAG_WEEKS, DEFAULT_CREDITS, DEFAULT_THRESHOLDS, parseCredits } from "../src/aggregate";
import { reportWindow } from "../src/dates";
import { cloudLine, renderText, subjectLine } from "../src/render-text";
import { readAlibaba } from "../src/sources/alibaba";
import { describeProbe, isoDay, verifyAwsLeaks, verifyAwsResource } from "../src/sources/aws";
import type { CloudReading, Leak } from "../src/types";

const w = reportWindow(new Date("2026-12-21T07:00:00Z"));
const fx = { date: "2026-12-21", rates: { EUR: 1, USD: 1.25 } };

/** A readable cloud with sensible defaults. */
function reading(over: Partial<CloudReading> & Pick<CloudReading, "cloud">): CloudReading {
	return { status: "ok", currency: "EUR", last7: null, prior7: null, mtd: null, estimate: false, lineItemBasis: "7d", lineItems: [], breakdowns: [], notes: [], ...over };
}

describe("parseCredits", () => {
	it("defaults to the founder's 2026-12-20 ruling: AWS and Azure on credits", () => {
		expect(parseCredits(undefined)).toEqual({ credits: DEFAULT_CREDITS, warnings: [] });
		expect(Object.keys(DEFAULT_CREDITS).sort()).toEqual(["aws", "azure"]);
	});
	it("overrides one cloud, adds another, and takes one off credits with null", () => {
		const { credits, warnings } = parseCredits('{"azure": {"balance": 4200, "currency": "USD", "asOf": "2027-01-05"}, "gcp": {"balance": 300, "currency": "USD", "asOf": "2027-01-05"}, "aws": null}');
		expect(warnings).toEqual([]);
		expect(credits.azure).toEqual({ balance: 4200, currency: "USD", asOf: "2027-01-05" });
		expect(credits.gcp?.balance).toBe(300);
		expect(credits.aws).toBeUndefined();
	});
	it("refuses a malformed entry and keeps the default, saying so", () => {
		const { credits, warnings } = parseCredits('{"azure": {"balance": "lots"}, "vercel": {}}');
		expect(credits.azure).toEqual(DEFAULT_CREDITS.azure);
		expect(warnings).toHaveLength(2);
		expect(parseCredits("{nope").warnings[0]).toMatch(/not valid JSON/);
	});
});

describe("a credit-funded cloud", () => {
	const results = [
		reading({ cloud: "azure", last7: 37.84, prior7: 5.94 }),
		reading({ cloud: "hetzner", last7: 20, estimate: true, lineItemBasis: "est-7d" }),
	];

	it("is not flagged against its weekly EUR threshold — the 2026-12-21 Azure false alarm", () => {
		const rep = buildReport({ window: w, fx, thresholds: DEFAULT_THRESHOLDS, credits: DEFAULT_CREDITS, warnings: [], results, leakResults: [] });
		const az = rep.rows.find((r) => r.cloud === "azure");
		expect(az?.flagged).toBe(false);
		expect(az?.credit?.runwayWeeks).toBeCloseTo(4000 / 37.84); // USD 5000 / 1.25
		expect(az?.notes[0]).toMatch(/^Runs on credits, no weekly cap: EUR 37\.84 burned in 7 days against USD 5000 of credit left \(configured, as of 2026-12-20\)/);
		expect(rep.flags.some((f) => f.startsWith("Azure"))).toBe(false);
		if (!az) throw new Error("no Azure row");
		expect(cloudLine(az)).toContain("Azure (on credits)");
	});

	it("keeps Hetzner on its cash cap (EUR 18, under USD 20 a week)", () => {
		expect(DEFAULT_THRESHOLDS.hetzner).toBe(18);
		const rep = buildReport({ window: w, fx, thresholds: DEFAULT_THRESHOLDS, credits: DEFAULT_CREDITS, warnings: [], results, leakResults: [] });
		expect(rep.flags).toEqual(["Hetzner spent EUR 20.00 (estimated 7 days), over its EUR 18.00 threshold."]);
	});

	it("IS flagged when the balance would last under the runway floor", () => {
		const rep = buildReport({
			window: w,
			fx,
			thresholds: DEFAULT_THRESHOLDS,
			credits: { azure: { balance: 100, currency: "USD", asOf: "2027-02-01" } },
			warnings: [],
			results,
			leakResults: [],
		});
		const az = rep.rows.find((r) => r.cloud === "azure");
		expect(az?.credit?.runwayWeeks).toBeLessThan(CREDIT_RUNWAY_FLAG_WEEKS);
		expect(az?.flagged).toBe(true);
		expect(rep.flags[0]).toMatch(/^Azure credits run low: EUR 37\.84 burned in 7 days, so the USD 100 left \(as of 2027-02-01\) lasts about 2\.1 weeks\.$/);
	});

	it("splits the subject's total into cash and credits", () => {
		const rep = buildReport({ window: w, fx, thresholds: DEFAULT_THRESHOLDS, credits: DEFAULT_CREDITS, warnings: [], results, leakResults: [] });
		expect(rep.totals.creditLast7Eur).toBeCloseTo(37.84);
		expect(subjectLine(rep)).toMatch(/^Cloud spend, week to 2026-12-20: EUR 57\.84 \[EUR 20\.00 cash, EUR 37\.84 on credits\]/);
	});

	it("without a credits map, every cloud is held to its threshold as before", () => {
		const rep = buildReport({ window: w, fx, thresholds: DEFAULT_THRESHOLDS, warnings: [], results, leakResults: [] });
		expect(rep.rows.find((r) => r.cloud === "azure")?.flagged).toBe(true);
		expect(rep.totals.creditLast7Eur).toBe(0);
	});
});

describe("Alibaba before its credits", () => {
	it("reads 'not connected yet', and is neither 'not readable' nor a gap in the total", async () => {
		const ali = await readAlibaba(w, { roleArn: "", oidcProviderArn: "", bssEndpoint: "x", oidcRequestUrl: undefined, oidcRequestToken: undefined });
		expect(ali).toEqual({ cloud: "alibaba", status: "unreadable", notConnected: true, reason: "not connected yet (waiting for credits)" });
		const rep = buildReport({ window: w, fx, thresholds: DEFAULT_THRESHOLDS, warnings: [], results: [reading({ cloud: "hetzner", last7: 1 }), ali], leakResults: [] });
		const text = renderText(rep);
		expect(text).toContain("Alibaba: not connected yet (waiting for credits)");
		expect(text).not.toContain("not readable");
		expect(subjectLine(rep)).not.toContain("not readable");
		expect(rep.totals.excludedFromLast7).toEqual([]);
	});
});

describe("describeProbe", () => {
	it("maps each tagged type the e2e stacks leave to a read-only describe", () => {
		expect(describeProbe("arn:aws:kms:us-east-1:556074788436:key/baa92ca3")?.args.slice(0, 2)).toEqual(["kms", "describe-key"]);
		expect(describeProbe("arn:aws:ec2:us-east-1:1:instance/i-0da1dd1f706b199ca")?.args).toEqual([
			"ec2", "describe-instances", "--instance-ids", "i-0da1dd1f706b199ca", "--region", "us-east-1", "--output", "json",
		]);
		expect(describeProbe("arn:aws:logs:us-east-1:1:log-group:/aws/eks/eks-ue1-x/cluster")?.args.slice(0, 4)).toEqual([
			"logs", "describe-log-groups", "--log-group-name-prefix", "/aws/eks/eks-ue1-x/cluster",
		]);
		expect(describeProbe("arn:aws:rds:us-east-1:1:subgrp:vpc-ue1-x-common")?.args.slice(0, 4)).toEqual([
			"rds", "describe-db-subnet-groups", "--db-subnet-group-name", "vpc-ue1-x-common",
		]);
		expect(describeProbe("arn:aws:events:us-east-1:1:rule/KarpenterHealthEvent-1")?.args.slice(0, 4)).toEqual(["events", "describe-rule", "--name", "KarpenterHealthEvent-1"]);
		expect(describeProbe("arn:aws:events:us-east-1:1:rule/bus-a/r1")?.args.slice(0, 6)).toEqual(["events", "describe-rule", "--name", "r1", "--event-bus-name", "bus-a"]);
		expect(describeProbe("arn:aws:iam::1:policy/eks-x")?.args.slice(0, 2)).toEqual(["iam", "get-policy"]);
		expect(describeProbe("arn:aws:quantumledger:us-east-1:1:ledger/x")).toBeNull();
	});
	it("reads a KMS deletion date in either timestamp format", () => {
		expect(isoDay("2026-12-28T10:29:00.123000+00:00")).toBe("2026-12-28");
		expect(isoDay(1798454400)).toBe("2026-12-28");
		expect(isoDay(undefined)).toBeNull();
	});
});

/** A fake `aws` that answers per (service, operation): JSON text, or a thrown CLI error. */
function fakeAws(answers: Record<string, string | Error>): (cmd: string, args: string[]) => Promise<string> {
	return (_cmd, args) => {
		const a = answers[`${args[0]} ${args[1]}`];
		if (a === undefined) return Promise.reject(new Error(`unexpected call ${args.join(" ")}`));
		return a instanceof Error ? Promise.reject(a) : Promise.resolve(a);
	};
}

/** A leak row for an ARN. */
function leak(id: string, kind: string, handle = "e2e-50780661737-1"): Leak {
	return { cloud: "aws", id, kind, handle, key: "project-id" };
}

describe("verifyAwsLeaks — the 2026-12-21 list, replayed", () => {
	const key = leak("arn:aws:kms:us-east-1:556074788436:key/baa92ca3", "kms:key");
	const instance = leak("arn:aws:ec2:us-east-1:556074788436:instance/i-0da1dd1f706b199ca", "ec2:instance");
	const tagged = [
		key,
		instance,
		leak("arn:aws:ec2:us-east-1:556074788436:network-interface/eni-0b9c2a2b32d4360ef", "ec2:network-interface"),
		leak("arn:aws:ec2:us-east-1:556074788436:vpc-endpoint/vpce-011c0b602773045c9", "ec2:vpc-endpoint"),
		leak("arn:aws:ec2:us-east-1:270587882865:launch-template/lt-0d3b3c8c8ae86c2eb", "ec2:launch-template", "e2e-30518134684-1"),
	];
	const exec = fakeAws({
		"kms describe-key": JSON.stringify({ KeyMetadata: { KeyState: "PendingDeletion", DeletionDate: "2026-12-28T11:25:20+00:00" } }),
		"ec2 describe-instances": JSON.stringify({ Reservations: [{ Instances: [{ State: { Name: "terminated" } }] }] }),
		"ec2 describe-network-interfaces": new Error("aws ec2 describe-network-interfaces failed: An error occurred (InvalidNetworkInterfaceID.NotFound) when calling the DescribeNetworkInterfaces operation"),
		"ec2 describe-vpc-endpoints": JSON.stringify({ VpcEndpoints: [{ State: "deleted" }] }),
		"ec2 describe-launch-templates": JSON.stringify({ LaunchTemplates: [{ LaunchTemplateId: "lt-0d3b3c8c8ae86c2eb" }] }),
	});

	it("keeps only what still stands, shows the key once as scheduled, and counts the ghosts", async () => {
		const r = await verifyAwsLeaks(tagged, undefined, exec);
		expect(r.leaks.map((l) => [l.id.split("/").pop(), l.state])).toEqual([["lt-0d3b3c8c8ae86c2eb", "live"]]);
		expect(r.scheduled).toEqual([
			{ cloud: "aws", id: "arn:aws:kms:us-east-1:556074788436:key/baa92ca3", kind: "kms:key", handle: "e2e-50780661737-1", deletionDate: "2026-12-28" },
		]);
		expect(r.ghosts).toBe(3);
	});

	it("never drops what it could not check: a denied describe stays listed, marked unverified", async () => {
		const denied = fakeAws({ "ec2 describe-instances": new Error("aws ec2 describe-instances failed: An error occurred (UnauthorizedOperation) when calling the DescribeInstances operation") });
		expect(await verifyAwsResource(instance.id, undefined, denied)).toEqual({ state: "unverified", reason: "ec2 describe-instances: UnauthorizedOperation" });
		const throttled = fakeAws({ "kms describe-key": new Error("aws kms describe-key failed: An error occurred (ThrottlingException)") });
		const r = await verifyAwsLeaks([key], undefined, throttled);
		expect(r.leaks).toHaveLength(1);
		expect(r.leaks[0]?.state).toBe("unverified");
	});

	it("a running instance and an ENABLED key are real leaks", async () => {
		const live = fakeAws({
			"kms describe-key": JSON.stringify({ KeyMetadata: { KeyState: "Enabled" } }),
			"ec2 describe-instances": JSON.stringify({ Reservations: [{ Instances: [{ State: { Name: "running" } }] }] }),
		});
		const r = await verifyAwsLeaks([key, instance], undefined, live);
		expect(r.leaks.map((l) => l.state)).toEqual(["live", "live"]);
	});

	it("renders scheduled keys once, by date, under 'not leaks'", () => {
		const rep = buildReport({
			window: w,
			fx,
			thresholds: DEFAULT_THRESHOLDS,
			warnings: [],
			results: [],
			leakResults: [
				{
					cloud: "aws",
					status: "ok",
					leaks: [],
					scope: "e2e account — tagging API in us-east-1",
					scheduled: [
						{ cloud: "aws", id: "k1", kind: "kms:key", handle: "e2e-1-1", deletionDate: "2026-12-28" },
						{ cloud: "aws", id: "k2", kind: "kms:key", handle: "e2e-2-1", deletionDate: "2026-12-28" },
					],
					ghosts: 3,
				},
			],
		});
		expect(rep.flags).toEqual([]);
		const text = renderText(rep);
		expect(text).toContain("none found in the scanned scopes");
		expect(text).toContain("AWS · 2 kms:key scheduled for deletion on 2026-12-28");
	});
});
