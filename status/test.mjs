import { test } from "node:test";
import assert from "node:assert/strict";
import { appBlock, firstReportedDate, lastDays, linkSeries, mergeInstances, parseTsv, reducers, salesBlock, salesInstalls } from "./lib.mjs";

const tsv = (head, ...rows) => [head.join("\t"), ...rows.map((r) => r.join("\t"))].join("\n") + "\n";

test("parses Apple's TSV by header name, case-insensitively", () => {
  const rows = parseTsv(tsv(["Date", "App Name", "Sessions", "Unique Devices"], ["2026-10-01", "Timer", "12", "7"]));
  assert.deepEqual(rows, [{ date: "2026-10-01", "app name": "Timer", sessions: "12", "unique devices": "7" }]);
  assert.deepEqual(parseTsv(""), []);
});

test("sessions sum across dimension rows per date", () => {
  const rows = parseTsv(
    tsv(
      ["Date", "Device", "Territory", "Sessions", "Unique Devices"],
      ["2026-10-01", "iPhone", "US", "10", "5"],
      ["2026-10-01", "iPad", "US", "4", "2"],
      ["2026-10-02", "iPhone", "IN", "6", "5"]
    )
  );
  const m = reducers.sessions(rows);
  assert.deepEqual(m.get("2026-10-01"), { sessions: 14, devices: 7 });
  assert.deepEqual(m.get("2026-10-02"), { sessions: 6, devices: 5 });
});

test("sales installs: this app's first-time downloads only, not redownloads, updates, IAP or other apps", () => {
  const rows = parseTsv(
    tsv(
      ["Provider", "SKU", "Product Type Identifier", "Units", "Apple Identifier", "Parent Identifier", "Country Code"],
      ["APPLE", "timer", "1", "4", "6804558361", " ", "US"],
      ["APPLE", "timer", "1", "2", "6804558361", " ", "IN"],
      ["APPLE", "timer", "1F", "1", "6804558361", " ", "DE"],
      ["APPLE", "timer", "3", "5", "6804558361", " ", "US"],
      ["APPLE", "timer", "7", "40", "6804558361", " ", "US"],
      ["APPLE", "timer.tip", "IA1", "1", "6800000001", "timer", "US"],
      ["APPLE", "other", "1", "9", "6700000000", " ", "US"]
    )
  );
  assert.equal(salesInstalls(rows, 6804558361), 7);
  assert.equal(salesInstalls(rows.filter((r) => r["product type identifier"] === "3"), "6804558361"), 0);
});

test("sales days: a 404 before the newest posted day is 0, after it null", () => {
  const days = lastDays("2026-10-05", 5);
  const block = salesBlock(new Map([["2026-10-01", 3], ["2026-10-02", null], ["2026-10-03", 0], ["2026-10-04", null], ["2026-10-05", null]]), days);
  assert.equal(block.reportedThrough, "2026-10-03");
  assert.deepEqual(block.installs, [3, 0, 0, null, null]);
  assert.deepEqual(salesBlock(new Map(days.map((d) => [d, null])), days).installs, [null, null, null, null, null]);
});

test("App Clip counts card views only", () => {
  const rows = parseTsv(
    tsv(["Date", "App Clip Event Type", "Source Type", "Counts"], ["2026-10-01", "Views", "Messages", "11"], ["2026-10-01", "Sessions", "Messages", "8"])
  );
  assert.deepEqual(reducers.clip(rows).get("2026-10-01"), { clipViews: 11 });
});

test("a newer instance replaces a date instead of adding to it", () => {
  const merged = mergeInstances([
    { processingDate: "2026-10-03", byDate: new Map([["2026-10-01", { sessions: 20 }], ["2026-10-02", { sessions: 5 }]]) },
    { processingDate: "2026-10-02", byDate: new Map([["2026-10-01", { sessions: 15 }]]) },
  ]);
  assert.deepEqual(merged.get("2026-10-01"), { sessions: 20 });
  assert.deepEqual(merged.get("2026-10-02"), { sessions: 5 });
});

test("days Apple has no row for stay null, never 0", () => {
  const days = lastDays("2026-10-05", 5);
  assert.deepEqual(days, ["2026-10-01", "2026-10-02", "2026-10-03", "2026-10-04", "2026-10-05"]);
  const sessions = new Map([["2026-10-02", { sessions: 8, devices: 6 }]]);
  const app = appBlock({ days, sessions, clip: new Map(), latestProcessingDate: "2026-10-04" });
  assert.deepEqual(app.sessions, [null, 8, null, null, null]);
  assert.equal(app.reportedThrough, "2026-10-03");
  assert.equal(app.completeThrough, "2026-09-28");
  assert.equal(app.reportedFrom, null);
});

test("reporting start: earliest row of the first instance ever, null once it's out of range", () => {
  const parsed = [
    { processingDate: "2026-10-23", byDate: new Map([["2026-10-22", {}]]) },
    { processingDate: "2026-10-22", byDate: new Map([["2026-10-20", {}], ["2026-10-18", {}]]) },
  ];
  assert.equal(firstReportedDate(parsed, "2026-10-22"), "2026-10-18");
  assert.equal(firstReportedDate(parsed, "2026-09-01"), null);
  assert.equal(firstReportedDate([{ processingDate: "2026-10-22", byDate: new Map() }], "2026-10-22"), null);
  assert.equal(firstReportedDate([], undefined), null);
});

test("link counts: zero after the counter started, null before it", () => {
  const days = lastDays("2026-10-05", 5);
  const at = (d) => String(Date.parse(d + "T00:00:00Z") / 1000);
  const links = linkSeries(
    [
      { day: at("2026-10-03"), kind: "preview", n: "4" },
      { day: at("2026-10-03"), kind: "open", n: "1" },
      { day: at("2026-10-05"), kind: "preview", n: 2 },
    ],
    days
  );
  assert.equal(links.since, "2026-10-03");
  assert.deepEqual(links.previews, [null, null, 4, 0, 2]);
  assert.deepEqual(links.opens, [null, null, 1, 0, 0]);
  assert.deepEqual(linkSeries([], days).previews, [null, null, null, null, null]);
});

test("link counts: a counter older than the window shows quiet days as 0, not null", () => {
  const days = lastDays("2026-12-05", 5);
  const at = (d) => String(Date.parse(d + "T00:00:00Z") / 1000);
  const rows = [
    { day: at("2026-12-04"), kind: "preview", n: "2" },
    { day: at("2026-12-04"), kind: "open", n: "2" },
  ];
  // The SQL window only reaches back 31 days, so its earliest row isn't the first-ever.
  const links = linkSeries(rows, days, "2026-10-22");
  assert.equal(links.since, "2026-10-22");
  assert.deepEqual(links.opens, [0, 0, 0, 2, 0]);
  assert.deepEqual(links.previews, [0, 0, 0, 2, 0]);
  assert.deepEqual(linkSeries([], days, "2026-10-22").opens, [0, 0, 0, 0, 0]);
  // Days before the known start stay null; a row earlier than it wins.
  const early = lastDays("2026-10-23", 4);
  assert.deepEqual(linkSeries([], early, "2026-10-22").opens, [null, null, 0, 0]);
  assert.equal(linkSeries([{ day: at("2026-10-20"), kind: "open", n: 1 }], early, "2026-10-22").since, "2026-10-20");
});

// ---------- insights.json (private /timer/insights) ----------
import { mergeSales, mergeUsage, salesDay, salesDaysToFetch, zeroDay } from "./insights.mjs";

const salesTsv = (...rows) => parseTsv(tsv(["Product Type Identifier", "Units", "Apple Identifier", "Country Code", "Device"], ...rows));

test("salesDay splits first-time downloads, redownloads (Watch apart) and updates; first-time matches salesInstalls", () => {
  const rows = salesTsv(
    ["1F", "3", "42", "US", "iPhone"], ["1", "1", "42", "GB", "iPad"], ["3F", "5", "42", "US", "Apple Watch"],
    ["3", "1", "42", "US", "iPhone"], ["7F", "9", "42", "US", "iPhone"], ["1F", "4", "99", "US", "iPhone"], ["IA1", "2", "42", "US", "iPhone"]
  );
  const day = salesDay(rows, 42);
  assert.deepEqual(day, { firstTime: 4, redownloads: 6, watchRedownloads: 5, updates: 9, countries: { US: 3, GB: 1 }, devices: { iPhone: 3, iPad: 1 } });
  assert.equal(day.firstTime, salesInstalls(rows, 42));
});

test("salesDaysToFetch: missing days since the start plus the recent window, never ones fetched this run", () => {
  const stored = ["2026-09-01", "2026-09-02", "2026-09-04", "2026-09-05", "2026-09-06"];
  const fetched = new Map([["2026-09-06", null]]);
  assert.deepEqual(salesDaysToFetch(stored, fetched, "2026-09-06", "2026-09-01", 2), ["2026-09-03", "2026-09-05"]);
});

test("mergeSales: fetched days replace stored ones; a 404 never erases a stored day", () => {
  const d = (date, n) => ({ date, ...zeroDay(), firstTime: n });
  const stored = [d("2026-09-01", 1), d("2026-09-02", 2)];
  const { date: _a, ...three } = d("x", 3);
  const { date: _b, ...five } = d("x", 5);
  const fetched = new Map([["2026-09-01", null], ["2026-09-02", five], ["2026-09-03", null], ["2026-09-04", three], ["2026-09-05", null]]);
  const out = mergeSales(stored, fetched, "2026-09-01");
  assert.equal(out.reportedThrough, "2026-09-04");
  assert.deepEqual(out.days.map((x) => [x.date, x.firstTime]), [["2026-09-01", 1], ["2026-09-02", 5], ["2026-09-03", 0], ["2026-09-04", 3]]);
  // Merging the same fetch again changes nothing.
  assert.deepEqual(mergeSales(out.days, fetched, "2026-09-01"), out);
});

test("mergeUsage keeps days Apple no longer serves and takes the newest numbers for the rest", () => {
  const stored = [{ date: "2026-10-01", sessions: 9, devices: 5 }, { date: "2026-11-01", sessions: 7, devices: 5 }];
  const merged = new Map([["2026-11-01", { sessions: 8, devices: 6 }], ["2026-11-02", { sessions: 10, devices: 5 }]]);
  const out = mergeUsage(stored, merged, "2026-11-03");
  assert.equal(out.reportedThrough, "2026-11-03");
  assert.deepEqual(out.days.map((x) => [x.date, x.sessions]), [["2026-10-01", 9], ["2026-11-01", 8], ["2026-11-02", 10]]);
  assert.equal(mergeUsage(stored, new Map(), null).reportedThrough, "2026-11-01");
});

// ---------- insights.json: where downloads come from ----------
import { mergeSources, sourceKey, sourceReducers } from "./insights.mjs";

test("source reducers count first-time downloads by source and named referrer, page views by referrer", () => {
  const dl = parseTsv(tsv(["Date", "Download Type", "Source Type", "Source Info", "Counts"],
    ["2026-11-10", "First-time download", "App Store search", "", "3"], ["2026-11-10", "First-time download", "App referrer", "net.appraven.app", "6"],
    ["2026-11-10", "Auto-update", "App Store search", "", "50"], ["2026-11-10", "Redownload", "App referrer", "net.appraven.app", "9"],
    ["2026-11-11", "First-time download", "Institutional purchase", "", "1"], ["bad", "First-time download", "App Store browse", "", "7"]));
  assert.deepEqual([...sourceReducers.downloads(dl)], [["2026-11-10", { search: 3, appReferrer: 6 }], ["2026-11-11", { other: 1 }]]);
  assert.deepEqual([...sourceReducers.referrers(dl)], [["2026-11-10", { "net.appraven.app": 6 }]]);
  const tagged = parseTsv(tsv(["Date", "Download Type", "Source Type", "Campaign", "Counts"],
    ["2026-12-31", "First-time download", "Web referrer", "shared-timer-page", "5"], ["2026-12-31", "First-time download", "App Store search", "", "9"],
    ["2026-12-31", "Redownload", "Web referrer", "shared-timer-page", "7"], ["2026-12-31", "First-time download", "App Clip", "shared-timer-banner", "6"]));
  assert.deepEqual([...sourceReducers.campaigns(tagged)], [["2026-12-31", { "shared-timer-page": 5, "shared-timer-banner": 6 }]]);
  const views = parseTsv(tsv(["Date", "Event", "Source Type", "Source Info", "Counts"],
    ["2026-11-10", "Page view", "Web referrer", "google.com", "5"], ["2026-11-10", "Impression", "App Store search", "", "900"], ["2026-11-10", "Tap", "App referrer", "x.y", "8"]));
  assert.deepEqual([...sourceReducers.pageViews(views)], [["2026-11-10", { "google.com": 5 }]]);
  assert.deepEqual(["App Store Search", "App Store browse", "App referrer", "Web referrer", "App Clip", ""].map(sourceKey), ["search", "browse", "appReferrer", "webReferrer", "appClip", "other"]);
});

test("mergeSources keeps days and months Apple no longer serves; a fetched field replaces only itself", () => {
  const stored = { reportedThrough: "2026-11-11", days: [{ date: "2026-11-10", downloads: { search: 1 }, pageViews: { "a.b": 5 } }], months: [{ month: "2026-10", referrers: { "a.b": 6 } }] };
  const fetched = {
    daily: { downloads: new Map([["2026-11-10", { search: 2 }], ["2026-11-12", { browse: 1 }]]) },
    weekly: { pageViews: new Map([["2026-11-09", { "com.openai.chat": 6 }]]) },
    monthly: { referrers: new Map([["2026-11-01", { "net.appraven.app": 28 }]]) },
    reportedThrough: "2026-11-12",
  };
  const out = mergeSources(stored, fetched);
  assert.deepEqual(out, {
    reportedThrough: "2026-11-12",
    days: [{ date: "2026-11-10", downloads: { search: 2 }, pageViews: { "a.b": 5 } }, { date: "2026-11-12", downloads: { browse: 1 } }],
    weeks: [{ week: "2026-11-09", pageViews: { "com.openai.chat": 6 } }],
    months: [{ month: "2026-10", referrers: { "a.b": 6 } }, { month: "2026-11", referrers: { "net.appraven.app": 28 } }],
  });
  assert.deepEqual(mergeSources(out, fetched), out);
  assert.deepEqual(mergeSources(out, {}), out);
  assert.deepEqual(mergeSources(null, {}), { reportedThrough: null, days: [], weeks: [], months: [] });
});
