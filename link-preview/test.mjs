import { test } from "node:test";
import assert from "node:assert/strict";
import worker, { describe, classify, serveStatus } from "./src/index.js";

const now = 1_800_000_000;
// describe() takes the raw query string, as the Worker passes url.search.
// Objects are encoded like the app's url(): spaces %20, "+" %2B.
const p = (q) => "?id=t1&" + (typeof q === "string" ? q
  : Object.entries(q).map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join("&"));
const rule = (r = {}) => encodeURIComponent(JSON.stringify({ version: 1, recurrence: { month: 3, day: 1, hour: 9, minute: 0, second: 0, timeZoneID: "GMT", ...r } }));

test("plain timer", () => {
  assert.deepEqual(describe(p("label=Pasta&end=1&dur=480&kind=timer"), now), { title: "Pasta", description: "8 min timer" });
  assert.equal(describe(p("label=Egg&end=1&dur=20&kind=timer"), now).description, "20 sec timer");
});

test("countdown says how far away, not a date", () => {
  assert.equal(describe(p(`label=Trip&end=${now + 10 * 86400}&dur=1&kind=countdown`), now).description, "10 days to go");
  assert.equal(describe(p(`label=Trip&end=${now - 5}&dur=1&kind=countdown`), now).description, "Countdown finished");
});

test("paused and annual", () => {
  assert.equal(describe(p("label=Tea&end=1&dur=300&kind=timer&paused=120"), now).description, "5 min timer · paused");
  assert.equal(describe(p(`label=Mum&end=${now + 3 * 86400}&dur=1&kind=countdown&annual=${rule()}`), now).description, "3 days to go · every year");
});

test("a repeating countdown past its end is never finished: the page rolls it on", () => {
  const past = `label=Mum&end=${now - 5}&dur=1&kind=countdown`;
  assert.equal(describe(p(`${past}&annual=${rule()}`), now).description, "Yearly countdown");
  assert.equal(describe(p(`${past}&repeat=${rule({ frequency: "daily" })}`), now).description, "Daily countdown");
  assert.equal(describe(p(`${past}&repeat=${rule({ frequency: "weekly", weekday: 2 })}`), now).description, "Weekly countdown");
  assert.equal(describe(p(`${past}&repeat=${rule({ frequency: "monthly" })}`), now).description, "Monthly countdown");
  assert.equal(describe(p(`label=Gym&end=${now + 3 * 3600}&dur=1&kind=countdown&repeat=${rule({ frequency: "weekly", weekday: 2 })}`), now).description, "3 hours to go · every week");
  // The app rejects these, so the page shows "invalid" and nothing is rewritten.
  assert.equal(describe(p(`${past}&repeat=notjson`), now), null);
  assert.equal(describe(p(`label=Mum&end=1&dur=1&kind=timer&annual=${rule()}`), now), null);
  assert.equal(describe(p(`${past}&annual=${rule()}&repeat=${rule({ frequency: "daily" })}`), now), null);
});

test("sequence", () => {
  const seq = JSON.stringify({ version: 1, sequence: { phases: [{ label: "Focus" }, { label: "Break" }], loopCount: 4, phaseIndex: 0, loopIndex: 0 } });
  assert.equal(describe(p({ label: "Focus", end: "1", dur: "1500", kind: "timer", seq }), now).description, "2 phases · 4 loops");
  assert.equal(describe(p({ label: "Focus", end: "1", dur: "1500", kind: "timer", seq: "{" }), now), null);
  // Core F11: one phase is "1 phase".
  const one = JSON.stringify({ version: 1, sequence: { phases: [{ label: "Focus" }], loopCount: 1, phaseIndex: 0, loopIndex: 0 } });
  assert.equal(describe(p({ label: "Focus", end: "1", dur: "1500", kind: "timer", seq: one }), now).description, "1 phase · 1 loop");
});

test("a sequence start is checked like the app checks it", () => {
  const seq = (o = {}) => JSON.stringify({ version: 1, sequence: { phases: [{ label: "Focus" }, { label: "Break" }], loopCount: 2, phaseIndex: 0, loopIndex: 0, ...o } });
  const base = { label: "Focus", end: String(now + 60), dur: "60", kind: "timer" };
  assert.ok(describe(p({ ...base, seq: seq(), start: String(now + 3600), end: String(now + 3660) }), now));
  // Core F3: a future start needs an end after it (the app rejects an end before it).
  assert.equal(describe(p({ ...base, seq: seq(), start: String(now + 3600) }), now), null);
  assert.ok(describe(p({ ...base, seq: seq({ phaseIndex: 1 }), start: String(now - 60) }), now));
  for (const start of ["abc", "inf", "1e300", ""]) assert.equal(describe(p({ ...base, seq: seq(), start }), now), null, start);
  // A future start only for a running sequence still at phase 0, loop 0.
  assert.equal(describe(p({ ...base, seq: seq({ phaseIndex: 1 }), start: String(now + 3600) }), now), null);
  assert.equal(describe(p({ ...base, seq: seq(), start: String(now + 3600), paused: "30" }), now), null);
  // Without a sequence the app ignores `start`.
  assert.ok(describe(p({ ...base, start: "abc" }), now));
});

test("a literal + from an older link stays a +, as in the app and the page", () => {
  assert.equal(describe("?id=t1&label=C++&end=1&dur=60", now).title, "C++");
  const annual = rule({ timeZoneID: "GMT+0530" }).replace(/%2B/g, "+");
  assert.equal(describe(`?id=t1&label=Mum&end=${now + 86400 * 3}&dur=1&kind=countdown&annual=${annual}`, now).description, "3 days to go · every year");
});

test("a long label is cut between characters, never inside an emoji (core F10)", () => {
  const label = "a".repeat(79) + "🎉" + "b";
  const title = describe(p({ label, end: "1", dur: "60", kind: "timer" }), now).title;
  assert.equal(title, "a".repeat(79) + "🎉");
  assert.ok(title.isWellFormed());
});

test("no label or bad end leaves the page alone", () => {
  assert.equal(describe(p("end=1"), now), null);
  assert.equal(describe(p("label=X&end=abc"), now), null);
});

// TimerPayload.from(url:) needs an id, a label item and an end Double(_:) parses, in
// range; a parsed dur/paused must be in range too. The page shows "No timer data" or
// "invalid" for these, so they are neither rewritten nor counted.
test("links the app rejects are left alone", () => {
  for (const q of [
    "?label=x",
    "?id=t1&label=x",
    "?id=t1&label=x&dur=60",
    "?label=Pasta&end=1&dur=480",
    "?id=&label=Pasta&end=1&dur=480",
    `?id=${"a".repeat(513)}&label=Pasta&end=1&dur=480`,
    "?id=t1&end=1&dur=480",
    "?id=t1&label&end=1&dur=480",
    "?id=t1&label=x&end=",
    "?id=t1&label=x&end=%201",
    "?id=t1&label=x&end=1e300",
    "?id=t1&label=x&end=inf",
    "?id=t1&label=x&end=1&dur=0",
    "?id=t1&label=x&end=1&dur=1e13",
    "?id=t1&label=x&end=1&dur=nan",
    "?id=t1&label=x&end=1&dur=60&paused=-1",
    "?id=t1&label=x&end=1&dur=60&paused=1e13",
  ]) {
    assert.equal(describe(q, now), null, q);
  }
  // …and these it accepts: no dur, an unparseable dur or pause (ignored), "+" kept, an empty label.
  assert.equal(describe("?id=t1&label=x&end=1", now).description, "Timer");
  assert.equal(describe("?id=t1&label=x&end=1&dur=abc", now).description, "Timer");
  assert.equal(describe("?id=t1&label=x&end=1&dur=60&paused=abc", now).description, "1 min timer");
  assert.equal(describe("?id=t1&label=x&end=+1&dur=60", now).description, "1 min timer");
  assert.equal(describe("?id=t1&label=&end=1&dur=60", now).title, "Timer");
});

test("link previews and browser opens are told apart by user agent", () => {
  const messages = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_11_1) AppleWebKit/601.2.4 (KHTML, like Gecko) Version/9.0.1 Safari/601.2.4 facebookexternalhit/1.1 Facebot Twitterbot/1.0";
  assert.equal(classify(messages), "preview");
  assert.equal(classify("Slackbot-LinkExpanding 1.0 (+https://api.slack.com/robots)"), "preview");
  assert.equal(classify("Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"), "preview");
  assert.equal(classify("Mozilla/5.0 (iPhone; CPU iPhone OS 26_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Mobile/15E148 Safari/604.1"), "open");
  assert.equal(classify(null), "open");
});

// Runs the real fetch handler against a stubbed origin and bindings.
async function run(path, { ua = "Safari", method = "GET", status = 200, kv = {} } = {}) {
  const points = [];
  const env = {
    LINK_OPENS: { writeDataPoint: (p) => points.push(p) },
    STATUS: { get: async (k) => kv[k] ?? null },
  };
  const realFetch = globalThis.fetch;
  globalThis.HTMLRewriter ??= class { on() { return this; } transform(r) { return r; } };
  globalThis.fetch = async () => new Response("<title>Timer</title>", { status });
  try {
    const res = await worker.fetch(new Request("https://mirrornotes.org" + path, { method, headers: { "user-agent": ua } }), env);
    return { res, points };
  } finally {
    globalThis.fetch = realFetch;
  }
}

test("a timer link records exactly one point with only its category", async () => {
  const { points } = await run("/timer?id=t1&label=Pasta&end=1&dur=480&kind=timer", { ua: "facebookexternalhit/1.1 Facebot Twitterbot/1.0" });
  assert.deepEqual(points, [{ blobs: ["preview"], indexes: ["link"] }]);
  assert.equal(JSON.stringify(points).includes("Pasta"), false);
});

test("nothing is counted for other pages, bad links, errors or HEAD", async () => {
  for (const [path, opts] of [
    ["/timer/privacy", {}],
    ["/timer/status", {}],
    ["/timer?end=1", {}],
    ["/timer?label=x", {}],
    ["/timer?id=t1&label=Pasta&end=1", { status: 404 }],
    ["/timer?id=t1&label=Pasta&end=1", { method: "HEAD" }],
  ]) {
    assert.deepEqual((await run(path, opts)).points, [], path);
  }
});

test("status.json comes from KV, with a 503 until the first publish", async () => {
  const empty = await serveStatus({ STATUS: { get: async () => null } });
  assert.equal(empty.status, 503);
  const { res } = await run("/timer/status.json", { kv: { "status.json": '{"version":1}' } });
  assert.equal(res.status, 200);
  assert.equal(await res.text(), '{"version":1}');
  assert.match(res.headers.get("cache-control"), /max-age=300/);
});

test("a celebration link previews like its countdown (the Worker reads no `cel`)", () => {
  const cel = encodeURIComponent(JSON.stringify({ version: 1, celebration: { message: "Happy New Year 2027!", emoji: ["🎆"], effect: "confetti", floating: true, zone: "Europe/London" } }));
  assert.equal(describe(p(`label=New%20Year&end=${now + 3 * 86400}&dur=1&kind=countdown&cel=${cel}`), now).description, "3 days to go");
});

// ---------- private /timer/insights ----------
import { readFileSync } from "node:fs";
import { handleInsights, verifyAccess } from "./src/insights.js";
import { pageModule } from "./build-insights-page.mjs";

test("insights-page.js is generated from insights.html (run build-insights-page.mjs)", () => {
  assert.equal(readFileSync(new URL("./src/insights-page.js", import.meta.url), "utf8"),
    pageModule(readFileSync(new URL("./src/insights.html", import.meta.url), "utf8")));
});

const TEAM = "example.cloudflareaccess.com", AUD = "aud-tag-123";
const { publicKey, privateKey } = await crypto.subtle.generateKey(
  { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"]);
const jwk = { ...(await crypto.subtle.exportKey("jwk", publicKey)), kid: "k1", alg: "RS256", use: "sig" };
const certs = async (team) => (team === TEAM ? [jwk] : []);
const b64 = (o) => Buffer.from(typeof o === "string" ? o : JSON.stringify(o)).toString("base64url");
async function jwt(claims = {}, header = {}) {
  const now = Math.floor(Date.now() / 1000);
  const h = b64({ alg: "RS256", kid: "k1", typ: "JWT", ...header });
  const p = b64({ aud: [AUD], iss: `https://${TEAM}`, exp: now + 600, iat: now, email: "owner@example.com", ...claims });
  const sig = Buffer.from(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", privateKey, new TextEncoder().encode(`${h}.${p}`))).toString("base64url");
  return `${h}.${p}.${sig}`;
}
const env = (extra = {}) => ({ ACCESS_TEAM_DOMAIN: TEAM, ACCESS_AUD: AUD, STATUS: { get: async (k) => (k === "insights.json" ? '{"version":1}' : null) }, ...extra });
const req = (path, token) => new Request(`https://mirrornotes.org${path}`, { headers: token ? { "cf-access-jwt-assertion": token } : {} });

test("insights: a valid Access token gets the page and the data, never cached publicly", async () => {
  const token = await jwt();
  const page = await handleInsights(req("/timer/insights", token), env(), { certs });
  assert.equal(page.status, 200);
  assert.match(page.headers.get("content-type"), /text\/html/);
  assert.equal(page.headers.get("cache-control"), "private, no-store");
  assert.match(page.headers.get("x-robots-tag"), /noindex/);
  const data = await handleInsights(req("/timer/insights/data.json", token), env(), { certs });
  assert.equal(data.status, 200);
  assert.equal(await data.text(), '{"version":1}');
  assert.equal(data.headers.get("cache-control"), "private, no-store");
});

test("insights fail closed: 404 without Access set up, a token, or a token that verifies", async () => {
  const ok = await jwt();
  const cases = [
    [req("/timer/insights", ok), env({ ACCESS_AUD: "" })],
    [req("/timer/insights", ok), env({ ACCESS_TEAM_DOMAIN: undefined })],
    [req("/timer/insights/data.json"), env()],
    [req("/timer/insights/data.json", await jwt({ aud: ["other"] })), env()],
    [req("/timer/insights/data.json", await jwt({ iss: "https://evil.cloudflareaccess.com" })), env()],
    [req("/timer/insights/data.json", await jwt({ exp: Math.floor(Date.now() / 1000) - 5 })), env()],
    [req("/timer/insights/data.json", await jwt({}, { alg: "none" })), env()],
    [req("/timer/insights/data.json", await jwt({}, { kid: "unknown" })), env()],
    [req("/timer/insights/data.json", ok.slice(0, -4) + "AAAA"), env()],
    [req("/timer/insights/data.json", "garbage"), env()],
    [req("/timer/insights/data.json", ok), env({ INSIGHTS_EMAIL: "someone@else.com" })],
  ];
  for (const [r, e] of cases) {
    const res = await handleInsights(r, e, { certs });
    assert.equal(res.status, 404);
    assert.equal(res.headers.get("cache-control"), "private, no-store");
  }
  assert.equal(await verifyAccess(req("/timer/insights", ok), env({ INSIGHTS_EMAIL: "Owner@Example.com" }), { certs }), true);
});

test("insights: other spellings under the prefix are handled here, never passed through", async () => {
  const token = await jwt();
  assert.equal((await handleInsights(req("/timer/insights/", token), env(), { certs })).status, 200);
  assert.equal((await handleInsights(req("/timer/insights.json", token), env(), { certs })).status, 404);
  let passedThrough = false;
  const realFetch = globalThis.fetch;
  globalThis.fetch = async () => { passedThrough = true; return new Response("pages"); };
  try {
    const res = await worker.fetch(req("/TIMER/INSIGHTS/DATA.JSON"), env());
    assert.equal(res.status, 404);
    assert.equal(passedThrough, false);
  } finally {
    globalThis.fetch = realFetch;
  }
});

test("insights: a token signed with a key the cert cache doesn't know refetches the certs once", async () => {
  let calls = 0;
  const rotating = async (team, fresh) => { calls++; return fresh ? [jwk] : []; };
  assert.equal(await verifyAccess(req("/timer/insights", await jwt()), env(), { certs: rotating }), true);
  assert.equal(calls, 2);
});
