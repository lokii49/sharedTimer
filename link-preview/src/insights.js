// The private /timer/insights page and its data at /timer/insights/data.json (KV key
// insights.json, written by status/build.mjs). One Access path covers both.
//
// Cloudflare Access guards /timer/insights* and signs every request it lets through
// (Cf-Access-Jwt-Assertion). This Worker checks that token itself too and fails closed:
// with no Access configuration (secrets ACCESS_TEAM_DOMAIN, ACCESS_AUD), no token, or a
// token that doesn't verify, it answers 404 as if the page didn't exist. So deploying the
// Worker before Access is set up, or a path spelling Access doesn't cover, never shows
// anything. Optional secret INSIGHTS_EMAIL also pins the signed-in email.

import PAGE from "./insights-page.js";

export const INSIGHTS_PREFIX = "/timer/insights";

const PRIVATE_HEADERS = {
  "cache-control": "private, no-store",
  "x-robots-tag": "noindex, nofollow",
  "referrer-policy": "no-referrer",
  "x-frame-options": "DENY",
};

const notFound = () => new Response("Not found", { status: 404, headers: { "content-type": "text/plain; charset=utf-8", ...PRIVATE_HEADERS } });

export function isInsightsPath(pathname) {
  return pathname.toLowerCase().startsWith(INSIGHTS_PREFIX);
}

export async function handleInsights(request, env, { certs = accessCerts, now = Date.now() } = {}) {
  const ok = await verifyAccess(request, env, { certs, now });
  if (!ok) return notFound();
  const path = new URL(request.url).pathname.toLowerCase().replace(/\/+$/, "");
  if (path === "/timer/insights" || path === "/timer/insights.html") {
    return new Response(PAGE, {
      headers: {
        "content-type": "text/html; charset=utf-8",
        "content-security-policy": "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        ...PRIVATE_HEADERS,
      },
    });
  }
  if (path === "/timer/insights/data.json") {
    const body = await env.STATUS?.get("insights.json");
    if (!body) return new Response(JSON.stringify({ error: "not yet published" }), { status: 503, headers: { "content-type": "application/json; charset=utf-8", ...PRIVATE_HEADERS } });
    return new Response(body, { headers: { "content-type": "application/json; charset=utf-8", ...PRIVATE_HEADERS } });
  }
  return notFound();
}

// ---------- Access token ----------

const b64urlBytes = (s) => {
  const b = atob(s.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((s.length + 3) % 4));
  return Uint8Array.from(b, (c) => c.charCodeAt(0));
};
const b64urlJson = (s) => JSON.parse(new TextDecoder().decode(b64urlBytes(s)));

let certCache = { team: null, at: 0, keys: [] };

// The team's signing keys (rotated by Cloudflare), cached for an hour; `fresh` skips the
// cache, for a token signed with a key the cache doesn't know yet.
async function accessCerts(team, fresh = false) {
  if (!fresh && certCache.team === team && Date.now() - certCache.at < 3600e3) return certCache.keys;
  const res = await fetch(`https://${team}/cdn-cgi/access/certs`);
  if (!res.ok) return [];
  const keys = (await res.json()).keys || [];
  certCache = { team, at: Date.now(), keys };
  return keys;
}

export async function verifyAccess(request, env, { certs = accessCerts, now = Date.now() } = {}) {
  try {
    const team = (env.ACCESS_TEAM_DOMAIN || "").trim().replace(/^https?:\/\//, "").replace(/\/+$/, "");
    const aud = (env.ACCESS_AUD || "").trim();
    if (!team || !aud) return false;
    const token = request.headers.get("cf-access-jwt-assertion");
    if (!token) return false;
    const [h, p, s] = token.split(".");
    if (!h || !p || !s) return false;
    const header = b64urlJson(h);
    const claims = b64urlJson(p);
    if (header.alg !== "RS256") return false;
    if (!(Array.isArray(claims.aud) ? claims.aud : [claims.aud]).includes(aud)) return false;
    if (claims.iss !== `https://${team}`) return false;
    if (typeof claims.exp !== "number" || claims.exp * 1000 <= now) return false;
    if (typeof claims.nbf === "number" && claims.nbf * 1000 > now + 60e3) return false;
    const pinned = (env.INSIGHTS_EMAIL || "").trim().toLowerCase();
    if (pinned && String(claims.email || "").toLowerCase() !== pinned) return false;
    const jwk = (await certs(team)).find((k) => k.kid === header.kid) || (await certs(team, true)).find((k) => k.kid === header.kid);
    if (!jwk) return false;
    const key = await crypto.subtle.importKey("jwk", jwk, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
    return await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, b64urlBytes(s), new TextEncoder().encode(`${h}.${p}`));
  } catch {
    return false;
  }
}
