// Request limits shared by every instance of the lite function (docs/DESIGN-stellar-parity.md §6.18; API-lite.md
// "Limits"). Each request is counted, per UTC minute, in Postgres (lite.rate_counts, through lite.take_rates; migration
// 20261121000017), so a limit holds however many isolates serve the API and however short-lived each is:
// - per IP: the caller's address as clientIp gives it, grouped by ipBucket (an IPv6 caller by its /64);
// - per account: the signed-in address;
// - and, for the routes that cost DyorHQ an RPC simulation, a build or an upload, one ceiling per class over every
//   caller together (LITE_RATE_*_GLOBAL), so rotating IPs or accounts can't add up to unbounded work.
// Over any of them: 429 rate_limited. Every bucket a request counts in goes to the database in one statement: one more
// short statement per request, after the session check's own read of lite.testers on a session route, on the
// isolate's pool of 3 connections (db.ts).
//
// The database never sees an IP or an address: each key is HMAC-SHA256 under LITE_JWT_SECRET, in hex ("*" for a
// class's ceiling), so rotating that secret starts every count again.
//
// In front of the database, each isolate keeps the same per-caller limits as token buckets of its own, which turn a
// flood from one caller away before it reaches Postgres.
//
// When the counter can't answer (the database is down, or the migration isn't applied), the classes marked failClosed
// (sign-in, quotes, plan builds, submits, upload tickets, metadata writes, claims: every route that spends an RPC call,
// a build, a write or DyorHQ's money) answer 429 rate_limited, and the rest (reads, renewal, sign-out) go through. A
// warning names the cause, never an IP or an address, at most once a minute per isolate.
import { sql } from "./db.ts";
import { env } from "./env.ts";
import { ApiError, ipBucket, redactUrls } from "./http.ts";

export type RateClass =
  | "public"
  | "view"
  | "session"
  | "auth"
  | "refresh"
  | "signout"
  | "quote"
  | "build"
  | "disperse"
  | "disperse_check"
  | "submit"
  | "upload"
  | "metadata"
  | "activate"
  | "faucet";

export interface RateLimits {
  /** Requests a minute per IP (ipBucket's group). */
  perIp?: number;
  /** Requests a minute per signed-in account. */
  perAddress?: number;
  /** Requests a minute over every caller together; read when the request is counted, so a changed secret applies. */
  global?: () => number;
  /** Whether the class's routes are refused when the counter can't answer. */
  failClosed: boolean;
}

/** Every class and its limits, a minute at a time. Each request counts in its base class (public, view or session:
 *  lite/index.ts guard) and in its route's own classes (lite/index.ts ROUTE_RATES). Sign-in's challenge and verify
 *  share `auth`. Activation and the faucet ask Friendbot or DyorHQ's sponsor for something: a few taps per account,
 *  more per IP for testers behind one network (the claim's lock and lite.reserve_sponsorship stay the hard limits). */
export const RATE_CLASSES: Record<RateClass, RateLimits> = {
  public: { perIp: 300, failClosed: false },
  view: { perIp: 120, failClosed: false },
  session: { perAddress: 120, failClosed: false },
  auth: { perIp: 20, global: () => env.rateAuthGlobal, failClosed: true },
  refresh: { perIp: 30, failClosed: false },
  signout: { perIp: 20, failClosed: false },
  quote: { perAddress: 60, global: () => env.rateQuoteGlobal, failClosed: true },
  build: { perAddress: 60, global: () => env.rateBuildGlobal, failClosed: true },
  disperse: { perAddress: 20, failClosed: true },
  disperse_check: { perAddress: 30, failClosed: true },
  submit: { perAddress: 20, failClosed: true },
  upload: { perAddress: 10, global: () => env.rateUploadGlobal, failClosed: true },
  metadata: { perAddress: 10, failClosed: true },
  activate: { perIp: 30, perAddress: 5, failClosed: true },
  faucet: { perIp: 30, perAddress: 3, failClosed: true },
};

/** A class's ceiling over every caller: its key in the database. */
export const GLOBAL = "*";

/** One count a request makes: in class `cls`, for `raw` (an IP group or an account, never sent as it is; GLOBAL for the
 *  class's ceiling), at most `limit` a minute. */
export interface Bucket {
  cls: RateClass;
  raw: string;
  limit: number;
}

/** The buckets a request counts in: for each class once, a per-IP bucket (ipBucket of `ip`) when the class has a
 *  per-IP limit, a per-account bucket when it has one and the account is known, and its ceiling when it has one. */
export function bucketsFor(classes: RateClass[], who: { ip: string; address?: string | null }): Bucket[] {
  const out: Bucket[] = [];
  for (const cls of new Set(classes)) {
    const l = RATE_CLASSES[cls];
    if (l.perIp !== undefined) out.push({ cls, raw: `ip:${ipBucket(who.ip)}`, limit: l.perIp });
    if (l.perAddress !== undefined && who.address) out.push({ cls, raw: `address:${who.address}`, limit: l.perAddress });
    if (l.global) out.push({ cls, raw: GLOBAL, limit: l.global() });
  }
  return out;
}

const tooMany = () => new ApiError(429, "rate_limited", "Too many requests. Wait a moment and try again.");

// ------------------------------------------------------------------------------------------------ in this isolate

/** The per-caller buckets this isolate has seen, oldest use first. */
const local = new Map<string, { tokens: number; at: number }>();
const LOCAL_MAX = 10_000;

/** Takes one request from this isolate's token bucket for `b` (refilled at its limit a minute); 429 when it is empty.
 *  Past LOCAL_MAX buckets, the one used longest ago is forgotten. */
function takeLocal(b: Bucket): void {
  const key = `${b.cls}:${b.raw}`;
  const now = Date.now();
  const bucket = local.get(key) ?? { tokens: b.limit, at: now };
  bucket.tokens = Math.min(b.limit, bucket.tokens + ((now - bucket.at) / 60_000) * b.limit);
  bucket.at = now;
  local.delete(key);
  local.set(key, bucket);
  while (local.size > LOCAL_MAX) local.delete(local.keys().next().value!);
  if (bucket.tokens < 1) throw tooMany();
  bucket.tokens -= 1;
}

let warnedAt = -Infinity;

/** What a fresh isolate starts with: no local buckets and no warning given yet. Tests call it to stand for another
 *  isolate (or a later one) serving the next request. */
export function forgetLocalCounts(): void {
  local.clear();
  warnedAt = -Infinity;
}

/** How many local buckets this isolate holds (tests). */
export function localCountSize(): number {
  return local.size;
}

// ------------------------------------------------------------------------------------------------ in the database

let hmac: { secret: string; key: CryptoKey } | null = null;
const enc = new TextEncoder();

/** HMAC-SHA256(LITE_JWT_SECRET, "rate|" + raw) in hex: the key a count is kept under, without the IP or address. */
export async function rateKey(raw: string): Promise<string> {
  if (raw === GLOBAL) return GLOBAL;
  const secret = env.jwtSecret;
  if (hmac?.secret !== secret) {
    hmac = { secret, key: await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]) };
  }
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", hmac.key, enc.encode(`rate|${raw}`)));
  return Array.from(mac, (x) => x.toString(16).padStart(2, "0")).join("");
}

/** Logs why the counter couldn't answer, at most once a minute per isolate: the error's SQLSTATE and its message, URLs
 *  stripped, never a parameter (no IP, no address, no key). */
function warnUnavailable(err: unknown): void {
  const now = Date.now();
  if (now - warnedAt < 60_000) return;
  warnedAt = now;
  const code = (err as { code?: unknown })?.code;
  const outcome =
    "sign-in, quotes, builds, submits, upload tickets, metadata writes and claims answer 429 rate_limited; reads, renewal and sign-out go through";
  if (code === "42883") {
    console.warn(`rate counter missing: lite.take_rates doesn't exist (migration 20261121000017 isn't applied); ${outcome} until it is`);
    return;
  }
  const message = redactUrls(String((err as Error)?.message ?? err)).slice(0, 200);
  console.warn(`rate counter unavailable (${typeof code === "string" ? code : "no code"}: ${message}); ${outcome}`);
}

/** Counts a request in every one of `buckets`, or refuses it (429 rate_limited). This isolate's own buckets come
 *  first; then one statement counts them all in Postgres: the per-caller buckets ordered by class and key, then the
 *  ceilings ordered by class, the same order in every isolate, so two requests never wait on each other's rows in
 *  opposite order. If that statement fails, a request with any failClosed class is refused and any other goes through. */
export async function takeRates(buckets: Bucket[]): Promise<void> {
  if (buckets.length === 0) return;
  for (const b of buckets) if (b.raw !== GLOBAL) takeLocal(b);
  let refusal: unknown;
  try {
    const keyed = await Promise.all(buckets.map(async (b) => ({ cls: b.cls, key: await rateKey(b.raw), limit: b.limit })));
    const order = (x: { cls: string; key: string }, y: { cls: string; key: string }) =>
      x.cls < y.cls ? -1 : x.cls > y.cls ? 1 : x.key < y.key ? -1 : x.key > y.key ? 1 : 0;
    const ordered = [...keyed.filter((b) => b.key !== GLOBAL).sort(order), ...keyed.filter((b) => b.key === GLOBAL).sort(order)];
    const [row] = await sql()`
      select refusal, retry_after from lite.take_rates(${ordered.map((b) => b.cls)}::text[], ${ordered.map((b) => b.key)}::text[],
                                                       ${ordered.map((b) => b.limit)}::int[])`;
    refusal = row?.refusal;
  } catch (err) {
    warnUnavailable(err);
    if (buckets.some((b) => RATE_CLASSES[b.cls].failClosed)) throw tooMany();
    return;
  }
  if (refusal !== null && refusal !== undefined) throw tooMany();
}
