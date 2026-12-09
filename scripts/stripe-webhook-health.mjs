#!/usr/bin/env node
// SPDX-FileCopyrightText: 2026 Alethia Labs <legal@alethialabs.io>
// SPDX-License-Identifier: AGPL-3.0-only
//
// Stripe webhook delivery health: the alarm for a Stripe event that production did not accept.
//
// WHY STRIPE IS ASKED, NOT THE CONSOLE. The console's webhook route (apps/console/app/api/webhooks/
// stripe/route.ts in the public repo) reports a HANDLER error to PostHog, but three failures never
// reach that code: a signature that no longer verifies (a rotated STRIPE_WEBHOOK_SECRET answers 400
// to every delivery), billing not configured on the box (503), and the box being down or unreachable.
// Each of them means a paid checkout that never flips the organisation's plan and no receipt sent.
// Only Stripe sees all of them, so this asks Stripe:
//
//   GET /v1/webhook_endpoints                         the production endpoint exists and is `enabled`
//   GET /v1/events?delivery_success=false&created[gte]=<now − 72h>
//                                                     events still pending, or that failed every
//                                                     attempt, to at least one endpoint. Stripe keeps
//                                                     retrying for 3 days, so 72 h is its whole window.
//
// An event younger than the grace period (15 min) is left out: it is most likely in flight, and its
// first retry has not happened yet. An event that later succeeds on a retry drops out of the list by
// itself, so the tracking issue closes itself on the next run.
//
// THE KEY. A RESTRICTED live key (`rk_live_…`) with read access to exactly two resources, Events and
// Webhook Endpoints, stored as the repository secret STRIPE_WEBHOOK_MONITOR_KEY. A secret key
// (`sk_…`) is refused even though it would work: it can move money, and a monitor never needs to.
// The key is sent only in the Authorization header and never printed; a Stripe error is reported by
// its HTTP status only, because an error body can quote part of the key.
//
// FOUR VERDICTS, as in backup-status-result.mjs: `pass`, `fail` (measured), `not-measured` (should
// have measured and could not: Stripe refused the key or did not answer), `not-configured` (no key
// stored yet: a green run with a warning, never a red one, so the monitor can land before the key).
//
//   node scripts/stripe-webhook-health.mjs check --out <path>   (env: STRIPE_WEBHOOK_MONITOR_KEY,
//                                                                 STRIPE_WEBHOOK_URL)
//   node scripts/stripe-webhook-health.mjs --self-test

import fs from "node:fs";
import { pathToFileURL } from "node:url";

export const DEFAULT_WEBHOOK_URL = "https://alethialabs.io/api/webhooks/stripe";
export const WINDOW_SECONDS = 72 * 3600;
export const GRACE_SECONDS = 15 * 60;
export const MAX_PAGES = 5;
export const VERDICTS = ["pass", "fail", "not-measured", "not-configured"];

/**
 * Judges what Stripe returned. `endpoints` and `events` are the `data` arrays of the two list calls;
 * `now` is a Unix time in seconds. Returns the verdict, the human reasons and the failing events
 * (id, type, created, pending_webhooks only: never a payload, which can carry customer data).
 */
export function evaluate({ endpoints, events, now, url = DEFAULT_WEBHOOK_URL, graceSeconds = GRACE_SECONDS }) {
	const reasons = [];
	const mine = endpoints.filter((e) => e.url === url);
	if (mine.length === 0) {
		reasons.push(`no webhook endpoint for ${url} in the live account`);
	}
	for (const e of mine) {
		if (e.status !== "enabled") reasons.push(`the endpoint ${e.id} for ${url} is ${e.status}`);
	}
	const failed = events
		.filter((ev) => now - ev.created >= graceSeconds)
		.map((ev) => ({ id: ev.id, type: ev.type, created: ev.created, pending_webhooks: ev.pending_webhooks }));
	if (failed.length > 0) {
		reasons.push(`${failed.length} event(s) not delivered to every endpoint (still retrying or given up)`);
	}
	return { verdict: reasons.length === 0 ? "pass" : "fail", reasons, failed };
}

/** Formats one failing event as a Markdown table row, with an ISO time instead of a Unix stamp. */
export function eventRow(ev) {
	const when = new Date(ev.created * 1000).toISOString().replace(/\.\d{3}Z$/, "Z");
	return `| \`${ev.id}\` | \`${ev.type}\` | ${when} | ${ev.pending_webhooks} |`;
}

/** Renders the tracking issue's body for a verdict that is not `pass`. */
export function issueBody({ verdict, reasons, failed, runUrl, now }) {
	const lines = [`**Verdict: \`${verdict}\`**`, ""];
	if (verdict === "fail") {
		lines.push("Stripe reports that production did not accept these webhook deliveries.", "");
		for (const r of reasons) lines.push(`- ${r}`);
		if (failed.length > 0) {
			lines.push("", "| Event | Type | Created (UTC) | Endpoints still pending |", "|---|---|---|---|");
			for (const ev of failed.slice(0, 50)) lines.push(eventRow(ev));
			if (failed.length > 50) lines.push("", `…and ${failed.length - 50} more.`);
		}
		lines.push(
			"",
			"What to do: open each event in the Stripe dashboard (Developers → Events) and read the delivery attempts. A 400 on every attempt is the signing secret (`STRIPE_WEBHOOK_SECRET` in the vault against the endpoint's secret); a 5xx is the console (deploy logs, PostHog `source: stripe_webhook`); a timeout is the box. After the fix, resend the events from the dashboard: the handler is exactly-once per event id, so a resend never double-sends an e-mail.",
		);
	} else {
		lines.push(...reasons.map((r) => `- ${r}`));
	}
	lines.push(
		"",
		`Run: ${runUrl}`,
		"",
		`_Refreshed by \`.github/workflows/stripe-webhook-health.yml\` at ${new Date(now * 1000).toISOString()}. It closes itself when the check passes._`,
	);
	return `${lines.join("\n")}\n`;
}

/** GETs one Stripe list endpoint with the restricted key. Throws with the HTTP status only. */
async function stripeGet(key, path) {
	const res = await fetch(`https://api.stripe.com${path}`, {
		headers: { Authorization: `Bearer ${key}` },
	});
	if (!res.ok) throw new Error(`Stripe answered HTTP ${res.status} for ${path.split("?")[0]}`);
	return res.json();
}

/** Lists every page of a Stripe list call (up to MAX_PAGES), following `starting_after`. */
async function listAll(key, path) {
	const out = [];
	let after = "";
	for (let page = 0; page < MAX_PAGES; page++) {
		const sep = path.includes("?") ? "&" : "?";
		const body = await stripeGet(key, `${path}${sep}limit=100${after ? `&starting_after=${after}` : ""}`);
		out.push(...body.data);
		if (!body.has_more || body.data.length === 0) return out;
		after = body.data[body.data.length - 1].id;
	}
	return out;
}

/** Reads Stripe and writes the result file; returns the verdict. Never throws past a verdict. */
export async function check({ key, url, now, out }) {
	let result;
	if (!key) {
		result = { verdict: "not-configured", reasons: ["the repository secret STRIPE_WEBHOOK_MONITOR_KEY is not set"], failed: [] };
	} else if (!key.startsWith("rk_live_")) {
		result = {
			verdict: "not-measured",
			reasons: ["STRIPE_WEBHOOK_MONITOR_KEY is not a restricted live key (rk_live_…); a secret or test key is refused"],
			failed: [],
		};
	} else {
		try {
			const endpoints = await listAll(key, "/v1/webhook_endpoints");
			const events = await listAll(key, `/v1/events?delivery_success=false&created[gte]=${now - WINDOW_SECONDS}`);
			result = evaluate({ endpoints, events, now, url });
		} catch (err) {
			result = { verdict: "not-measured", reasons: [err instanceof Error ? err.message : "Stripe could not be read"], failed: [] };
		}
	}
	fs.writeFileSync(out, `${JSON.stringify({ checkedAt: now, url, ...result }, null, 2)}\n`);
	return result.verdict;
}

/** Hermetic self-test of the pure parts: no network, no key. Exits non-zero on any miss. */
async function selfTest() {
	let failed = 0;
	const ok = (cond, name) => {
		console.log(`${cond ? "ok  " : "FAIL"} ${name}`);
		if (!cond) failed++;
	};
	const now = 1_800_000_000;
	const url = DEFAULT_WEBHOOK_URL;
	const ep = (status, u = url) => ({ id: "we_1", url: u, status });
	const ev = (id, ageSeconds) => ({ id, type: "invoice.paid", created: now - ageSeconds, pending_webhooks: 1 });

	let r = evaluate({ endpoints: [ep("enabled")], events: [], now });
	ok(r.verdict === "pass" && r.reasons.length === 0, "enabled endpoint and no undelivered event pass");

	r = evaluate({ endpoints: [ep("enabled")], events: [ev("evt_old", 3600)], now });
	ok(r.verdict === "fail" && r.failed.length === 1 && r.failed[0].id === "evt_old", "an undelivered event older than the grace fails");

	r = evaluate({ endpoints: [ep("enabled")], events: [ev("evt_new", 60)], now });
	ok(r.verdict === "pass", "an event inside the grace period is in flight, not a failure");

	r = evaluate({ endpoints: [ep("disabled")], events: [], now });
	ok(r.verdict === "fail" && r.reasons.some((x) => x.includes("disabled")), "a disabled endpoint fails");

	r = evaluate({ endpoints: [ep("enabled", "https://example.com/hook")], events: [], now });
	ok(r.verdict === "fail" && r.reasons.some((x) => x.includes("no webhook endpoint")), "a missing production endpoint fails");

	r = evaluate({ endpoints: [ep("enabled")], events: [{ ...ev("evt_x", 7200), data: { object: { email: "a@b.c" } } }], now });
	ok(!JSON.stringify(r).includes("a@b.c"), "the result never carries an event payload");

	const body = issueBody({ verdict: "fail", reasons: ["x"], failed: [ev("evt_1", 3600)], runUrl: "RUN", now });
	ok(body.includes("`evt_1`") && body.includes("RUN") && body.includes("exactly-once"), "the issue names the event, the run and the resend advice");

	const tmp = fs.mkdtempSync(`${process.env.RUNNER_TEMP || "/tmp"}/swh-`);
	const out = `${tmp}/r.json`;
	ok((await check({ key: "", url, now, out })) === "not-configured", "no key is not-configured");
	ok((await check({ key: "sk_live_abc", url, now, out })) === "not-measured", "a secret key is refused");
	ok(!fs.readFileSync(out, "utf8").includes("sk_live_abc"), "a refused key is not written to the result");
	ok((await check({ key: "rk_test_abc", url, now, out })) === "not-measured", "a test-mode key is refused");
	fs.rmSync(tmp, { recursive: true, force: true });

	if (failed > 0) {
		console.error(`\nself-test: ${failed} check(s) failed`);
		process.exit(1);
	}
	console.log("\nself-test: all checks passed");
}

/** CLI entry: `check --out <path>` or `--self-test`. */
async function main(argv) {
	if (argv[0] === "--self-test") return selfTest();
	if (argv[0] === "check") {
		const i = argv.indexOf("--out");
		const out = i >= 0 ? argv[i + 1] : "";
		if (!out) throw new Error("usage: stripe-webhook-health.mjs check --out <path>");
		const verdict = await check({
			key: process.env.STRIPE_WEBHOOK_MONITOR_KEY || "",
			url: process.env.STRIPE_WEBHOOK_URL || DEFAULT_WEBHOOK_URL,
			now: Math.floor(Date.now() / 1000),
			out,
		});
		console.log(verdict);
		return;
	}
	if (argv[0] === "issue-body") {
		const r = JSON.parse(fs.readFileSync(argv[1], "utf8"));
		process.stdout.write(issueBody({ ...r, runUrl: process.env.RUN_URL || "", now: r.checkedAt }));
		return;
	}
	throw new Error("usage: stripe-webhook-health.mjs check --out <path> | issue-body <result.json> | --self-test");
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
	main(process.argv.slice(2)).catch((err) => {
		console.error(err instanceof Error ? err.message : String(err));
		process.exit(2);
	});
}
