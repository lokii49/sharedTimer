// Pure helpers for the private /timer/insights page (status/build.mjs writes its data).
// Unlike status.json, which shows a rolling 30 days, insights.json keeps every day since
// launch: each run merges what it fetched into the stored copy, so days Apple no longer
// serves (analytics after ~35 days, daily sales after a year) are never lost.
// No network or clock reads here.

import { addDays } from "./lib.mjs";

// The first day fetched. Timer's first download was 2026-09-03.
export const INSIGHTS_FROM = "2026-09-01";

// Days re-fetched on every run even when stored, so a late or revised file replaces
// what was stored (status.json's own window already covers the last 30).
export const INSIGHTS_REFRESH_DAYS = 30;

const num = (v) => {
  const n = Number(v);
  return Number.isFinite(n) ? n : 0;
};

export const zeroDay = () => ({ firstTime: 0, redownloads: 0, watchRedownloads: 0, updates: 0, countries: {}, devices: {} });

// One Sales and Trends daily summary file (parsed with parseTsv) → this app's day.
// Product types: 1* first-time downloads (salesInstalls' definition), 3* redownloads,
// 7* updates. Most redownloads are the Watch app installing beside the iPhone app.
export function salesDay(rows, appId) {
  const day = zeroDay();
  for (const r of rows) {
    if (r["apple identifier"] !== String(appId)) continue;
    const type = r["product type identifier"] || "";
    const units = num(r["units"]);
    const device = (r["device"] || "").trim() || "Other";
    if (/^1/.test(type)) {
      day.firstTime += units;
      const country = (r["country code"] || "").trim() || "??";
      day.countries[country] = (day.countries[country] || 0) + units;
      day.devices[device] = (day.devices[device] || 0) + units;
    } else if (/^3/.test(type)) {
      day.redownloads += units;
      if (/watch/i.test(device)) day.watchRedownloads += units;
    } else if (/^7/.test(type)) {
      day.updates += units;
    }
  }
  return day;
}

export function dateRange(from, through) {
  const out = [];
  for (let d = from; d <= through; d = addDays(d, 1)) out.push(d);
  return out;
}

// Days to download: every day from INSIGHTS_FROM through `today` that isn't stored,
// plus the last `refresh` days, minus the ones already fetched this run.
export function salesDaysToFetch(storedDates, alreadyFetched, today, from = INSIGHTS_FROM, refresh = INSIGHTS_REFRESH_DAYS) {
  const stored = new Set(storedDates);
  const recent = addDays(today, -(refresh - 1));
  return dateRange(from, today).filter((d) => !alreadyFetched.has(d) && (!stored.has(d) || d >= recent));
}

// Stored days + this run's results (a day object, or null for a 404) → the sales block.
// A fetched day replaces the stored one. A 404 never replaces a stored day: before the
// newest posted day it means the vendor sold nothing (a zero day), after it the day
// isn't posted yet (left out).
export function mergeSales(storedDays, fetched, from = INSIGHTS_FROM) {
  const byDate = new Map((storedDays || []).map((d) => [d.date, d]));
  const posted = [...byDate.keys(), ...[...fetched].filter(([, v]) => v).map(([d]) => d)].sort();
  const reportedThrough = posted.length ? posted[posted.length - 1] : null;
  for (const [date, value] of fetched) {
    if (value) byDate.set(date, { date, ...value });
    else if (reportedThrough && date <= reportedThrough && !byDate.has(date)) byDate.set(date, { date, ...zeroDay() });
  }
  const days = [...byDate.values()].filter((d) => d.date >= from && (!reportedThrough || d.date <= reportedThrough)).sort((a, b) => a.date.localeCompare(b.date));
  return { from, reportedThrough, days };
}

// Stored sessions days + this run's merged analytics (Map date → { sessions, devices },
// newest instance per date already chosen by mergeInstances) → the usage block. Only
// people who share analytics; a day under Apple's five-person floor has no row at all.
export function mergeUsage(storedDays, merged, reportedThrough) {
  const byDate = new Map((storedDays || []).map((d) => [d.date, d]));
  for (const [date, v] of merged) byDate.set(date, { date, sessions: num(v.sessions), devices: num(v.devices) });
  const days = [...byDate.values()].sort((a, b) => a.date.localeCompare(b.date));
  const through = [reportedThrough, days.at(-1)?.date].filter(Boolean).sort().pop() ?? null;
  return { reportedThrough: through, days };
}

// ---------- Where downloads come from ----------
// Apple's analytics reports. App Downloads Standard tracks the sales reports closely (170
// against 177 first-time downloads over 35 days, measured 2026-12-30), so the source split
// covers nearly every download. The Detailed reports, which name the app or site, drop
// small rows (per day, version, device and country), so most names never show: a named
// count is a floor, and a missing name says nothing.

// Apple's "Source Type" → the page's five sources (fixed order; anything new is "other").
export const SOURCE_KEYS = ["search", "browse", "appReferrer", "webReferrer", "appClip"];
export function sourceKey(type) {
  const t = (type || "").toLowerCase();
  if (t.includes("search")) return "search";
  if (t.includes("browse")) return "browse";
  if (t.includes("app referrer")) return "appReferrer";
  if (t.includes("web referrer")) return "webReferrer";
  if (t.includes("app clip")) return "appClip";
  return "other";
}

const isoDay = (r) => {
  const d = (r["date"] || "").slice(0, 10);
  return /^\d{4}-\d{2}-\d{2}$/.test(d) ? d : null;
};
const firstTime = (r) => /first-time/i.test(r["download type"] || "");

function countByDate(rows, keep, keyOf) {
  const out = new Map();
  for (const r of rows) {
    const date = isoDay(r);
    if (!date || !keep(r)) continue;
    const key = keyOf(r);
    if (!key) continue;
    const acc = out.get(date) || {};
    acc[key] = (acc[key] || 0) + num(r["counts"]);
    out.set(date, acc);
  }
  return out;
}

// One report instance's rows → Map(date → { key: n }), for mergeInstances.
export const sourceReducers = {
  // App Downloads Standard: first-time downloads by source type.
  downloads: (rows) => countByDate(rows, firstTime, (r) => sourceKey(r["source type"])),
  // App Downloads Detailed: first-time downloads by the named app or site that sent them.
  referrers: (rows) => countByDate(rows, firstTime, (r) => (r["source info"] || "").trim()),
  // App Downloads Detailed: first-time downloads by campaign (the `ct` of a tagged App Store
  // link, such as the shared-timer page's button and Smart App Banner).
  campaigns: (rows) => countByDate(rows, firstTime, (r) => (r["campaign"] || "").trim()),
  // App Store Discovery and Engagement Detailed: product page views by named app or site.
  pageViews: (rows) => countByDate(rows, (r) => /page view/i.test(r["event"] || ""), (r) => (r["source info"] || "").trim()),
};

// Stored periods + this run's merged reports ({ downloads, referrers, campaigns, pageViews }: each a
// Map date → counts, or undefined when not fetched) → the periods, oldest first. A fetched
// field replaces the stored one for its date; everything Apple no longer serves is kept.
// `label` turns Apple's date into the stored key (a day, a week's first day, or "2026-11").
export function mergeSourcePeriods(stored, fetched, key = "date", label = (d) => d) {
  const by = new Map((stored || []).map((p) => [p[key], { ...p }]));
  for (const field of ["downloads", "referrers", "campaigns", "pageViews"]) {
    for (const [date, counts] of fetched[field] || []) {
      const k = label(date);
      const p = by.get(k) || { [key]: k };
      p[field] = counts;
      by.set(k, p);
    }
  }
  return [...by.values()].sort((a, b) => a[key].localeCompare(b[key]));
}

export function mergeSources(stored, { daily = {}, weekly = {}, monthly = {}, reportedThrough = null }) {
  const days = mergeSourcePeriods(stored?.days, daily);
  const weeks = mergeSourcePeriods(stored?.weeks, weekly, "week");
  const months = mergeSourcePeriods(stored?.months, monthly, "month", (d) => d.slice(0, 7));
  const through = [stored?.reportedThrough, reportedThrough, days.at(-1)?.date].filter(Boolean).sort().pop() ?? null;
  return { reportedThrough: through, days, weeks, months };
}

export function buildInsights({ now, sales, usage, sources = null }) {
  return { version: 1, computedAt: now.toISOString(), sales, usage, ...(sources ? { sources } : {}) };
}
