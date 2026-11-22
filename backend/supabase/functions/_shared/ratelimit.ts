// Request limits shared by every instance of the lite function (docs/DESIGN-stellar-parity.md §6.18; API-lite.md
// "Limits"). Each request is counted, per UTC minute, in Postgres (lite.rate_counts, through lite.take_rates; migration
// 20261121000017), so a limit holds however many isolates serve the API and however short-lived each is:
// - per IP: the caller's address as clientIp gives it, grouped by ipBucket (an IPv6 caller by its /64);
// - per account: the signed-in address;
// - and, for the routes that cost DyorHQ an RPC simulation, a build or an upload, one ceiling per class over every
//   caller together (LITE_RATE_*_GLOBAL), so rotating IPs or accounts can't add up to unbounded work. A v2 launch's
//   live state (GET /v1/launches/:token/state) has two classes of its own with only that ceiling, `state` for
//   signed-in requests and `state_public` for the rest, counted by its handler and only for the requests that
//   simulate (up to 11 simulations each, each of which can reach the RPC twice when it holds past 2 s: stellar.ts
//   hedged): callers behind one shared IP keep the page, and anonymous requests can't use up signed-in users' share.
// Over any of them: 429 rate_limited. Every bucket a request counts in goes to the database in one statement: one more
// short statement per request, after the session check's own read of lite.testers on a session route, on the
// isolate's pool of 3 connections (db.ts); a launch-state request that simulates makes one more for its ceiling. A
// ceiling's setting is read as the request is counted (takeRates): checkEnv refuses a malformed one at start, and one
// that still can't be read is handled like a counter that can't answer, below, never as a 500. The state and
// state_public ceilings are also read at the start of the launch-state handler, before anything is counted
// (refuseIfClosed): there 0, or a value that can't be read, closes that side of the route, every request on it
// refused, views answered from what was kept included.
//
// The database never sees an IP or an address: each key is HMAC-SHA256 under LITE_JWT_SECRET, in hex ("*" for a
// class's ceiling), so rotating that secret starts every count again.
//
// In front of the database, each isolate keeps the same per-caller limits as token buckets of its own, which turn a
// flood from one caller away before it reaches Postgres.
//
// When the counter can't answer (the database is down, or the migration isn't applied), the classes marked failClosed
// (sign-in, quotes, plan builds, submits, upload tickets, metadata writes, claims and the launch-state requests that
// simulate: every request that spends RPC work, a build, a write or DyorHQ's money) answer 429 rate_limited, and the
// rest (other reads, a launch's state answered from what was kept, renewal, sign-out) go through. A warning names the
// cause, never an IP or an address, at most once a minute per isolate. A ceiling whose setting can't be read is
// handled the same way, except that a request with no failClosed class is still counted in its other buckets, only
// without that ceiling; and a launch's state, whose state or state_public ceiling can't be read, refuses every request
// on that side, a view answered from what was kept included (refuseIfClosed, above), where a counter that can't answer
// would let that view through.
import { sql } from "./db.ts";
import { env } from "./env.ts";
import { ApiError, errorText, ipBucket, redactUrls } from "./http.ts";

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
  | "faucet"
  | "state"
  | "state_public";

export interface RateLimits {
  /** Requests a minute per IP (ipBucket's group). */
  perIp?: number;
  /** Requests a minute per signed-in account. */
  perAddress?: number;
  /** Requests a minute over every caller together; read when the request is counted (takeRates), so a changed secret
   *  applies, and one that can't be read is handled there; the state classes' also at the start of their handler
   *  (refuseIfClosed). */
  global?: () => number;
  /** Whether the class's routes are refused when the counter, or one of the request's ceilings, can't answer. */
  failClosed: boolean;
}

/** Every class and its limits, a minute at a time. Each request counts in its base class (public, view or session:
 *  lite/index.ts guard) and in its route's own classes (lite/index.ts ROUTE_RATES). Sign-in's challenge and verify
 *  share `auth`. Activation and the faucet ask Friendbot or DyorHQ's sponsor for something: a few taps per account,
 *  more per IP for testers behind one network (the claim's lock and lite.reserve_sponsorship stay the hard limits).
 *  `state` and `state_public` (a v2 launch's live state, with a session and without one) are counted by the route's
 *  handler, not through ROUTE_RATES, and only for a request that simulates (launchpad_v2.ts launchStateV2): each has
 *  only its ceiling over every caller, since each caller is already limited by its base class (view per IP without a
 *  token, session per account with one), and a per-IP limit of its own would take the page from everyone behind one
 *  shared IP. Either one at 0 closes its side of the route, a view answered from what was kept included
 *  (refuseIfClosed). */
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
  state: { global: () => env.rateStateGlobal, failClosed: true },
  state_public: { global: () => env.rateStatePublicGlobal, failClosed: true },
};

/** A class's ceiling over every caller: its key in the database. */
export const GLOBAL = "*";

/** One count a request makes: in class `cls`, for `raw` (an IP group or an account, never sent as it is; GLOBAL for the
 *  class's ceiling), at most `limit` a minute. A ceiling's limit is its setting's reader (RateLimits.global), called
 *  only when the request is counted (takeRates). */
export interface Bucket {
  cls: RateClass;
  raw: string;
  limit: number | (() => number);
}

/** A bucket with its limit read. */
type Counted = Bucket & { limit: number };

/** The buckets a request counts in: for each class once, a per-IP bucket (ipBucket of `ip`) when the class has a
 *  per-IP limit, a per-account bucket when it has one and the account is known, and its ceiling when it has one. No
 *  setting is read here: a ceiling carries its reader, so nothing here throws on a malformed one. */
export function bucketsFor(classes: RateClass[], who: { ip: string; address?: string | null }): Bucket[] {
  const out: Bucket[] = [];
  for (const cls of new Set(classes)) {
    const l = RATE_CLASSES[cls];
    if (l.perIp !== undefined) out.push({ cls, raw: `ip:${ipBucket(who.ip)}`, limit: l.perIp });
    if (l.perAddress !== undefined && who.address) out.push({ cls, raw: `address:${who.address}`, limit: l.perAddress });
    if (l.global) out.push({ cls, raw: GLOBAL, limit: l.global });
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
function takeLocal(b: Counted): void {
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
/** When each class's unreadable ceiling was last warned about. */
const ceilingWarnedAt = new Map<RateClass, number>();

/** What a fresh isolate starts with: no local buckets and no warning given yet. Tests call it to stand for another
 *  isolate (or a later one) serving the next request. */
export function forgetLocalCounts(): void {
  local.clear();
  warnedAt = -Infinity;
  ceilingWarnedAt.clear();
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
    "sign-in, quotes, builds, submits, upload tickets, metadata writes, claims and launch-state reads that simulate answer 429 rate_limited; other reads, renewal and sign-out go through";
  if (code === "42883") {
    console.warn(`rate counter missing: lite.take_rates doesn't exist (migration 20261121000017 isn't applied); ${outcome} until it is`);
    return;
  }
  const message = redactUrls(String((err as Error)?.message ?? err)).slice(0, 200);
  console.warn(`rate counter unavailable (${typeof code === "string" ? code : "no code"}: ${message}); ${outcome}`);
}

/** Logs a ceiling whose setting can't be read, at most once a minute per isolate and class: the class and the
 *  reader's error (errorText: count() names the variable, never its value), and what its requests get. */
function warnUnreadable(cls: RateClass, err: unknown): void {
  const now = Date.now();
  if (now - (ceilingWarnedAt.get(cls) ?? -Infinity) < 60_000) return;
  ceilingWarnedAt.set(cls, now);
  console.warn(
    `rate ceiling unreadable for ${cls} (${errorText(err)}); a request with a class that is refused when the counter can't answer gets 429 rate_limited, any other is counted without this ceiling`,
  );
}

/** `buckets` with every limit read: a ceiling's setting is read here, as the request is counted. One that can't be read
 *  (a malformed LITE_RATE_*_GLOBAL; checkEnv refuses one at start, so this is one changed after) is handled like a
 *  counter that can't answer: logged (warnUnreadable), then the request is refused (429 rate_limited) when `closed` (any
 *  of its classes is failClosed), and otherwise counted without that ceiling. */
function readLimits(buckets: Bucket[], closed: boolean): Counted[] {
  const out: Counted[] = [];
  for (const b of buckets) {
    if (typeof b.limit === "number") {
      out.push({ cls: b.cls, raw: b.raw, limit: b.limit });
      continue;
    }
    let limit: number;
    try {
      limit = b.limit();
    } catch (err) {
      warnUnreadable(b.cls, err);
      if (closed) throw tooMany();
      continue;
    }
    out.push({ cls: b.cls, raw: b.raw, limit });
  }
  return out;
}

/** Refuses (429 rate_limited) when `cls`'s ceiling over every caller is set to 0, or can't be read (logged as
 *  readLimits logs it): its routes closed by the setting, before anything else is looked at. For a class whose requests
 *  are not all counted: a launch's state (lite/index.ts), where a view answered from what was kept counts nothing, so
 *  only this closes it at 0. A class without a ceiling is never refused here. */
export function refuseIfClosed(cls: RateClass): void {
  const global = RATE_CLASSES[cls].global;
  if (!global) return;
  let limit: number;
  try {
    limit = global();
  } catch (err) {
    warnUnreadable(cls, err);
    throw tooMany();
  }
  if (limit === 0) throw tooMany();
}

/** Counts a request in every one of `buckets`, or refuses it (429 rate_limited). Each ceiling's setting is read first
 *  (readLimits: one that can't be read refuses a request with any failClosed class, and is left out of any other's
 *  count). Then this isolate's own buckets; then one statement counts them all in Postgres: the per-caller buckets
 *  ordered by class and key, then the ceilings ordered by class, the same order in every isolate, so two requests never
 *  wait on each other's rows in opposite order. If that statement fails, a request with any failClosed class is
 *  refused and any other goes through. */
export async function takeRates(requested: Bucket[]): Promise<void> {
  if (requested.length === 0) return;
  const closed = requested.some((b) => RATE_CLASSES[b.cls].failClosed);
  const buckets = readLimits(requested, closed);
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
    if (closed) throw tooMany();
    return;
  }
  if (refusal !== null && refusal !== undefined) throw tooMany();
}
