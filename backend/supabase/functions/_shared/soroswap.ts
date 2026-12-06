// The Soroswap aggregator API (DyorHQ on Stellar, plan step 3): a quote across Soroswap, Phoenix, Aqua and the Stellar
// DEX, and the transaction that swaps it. DyorHQ's 0.25% partner fee is set on the API key in Soroswap's console, so
// this client sends no fee of its own and never chooses where it goes.
//
// The API key is the SOROSWAP_API_KEY secret of the Supabase project that runs these functions (env.soroswapApiKey).
// It is sent only to apis.soroswap, in the Authorization header, and never logged, returned or put in an error: a
// failed call is reported by its status alone.
//
// Nothing here is trusted on its word. A quote only offers a route; the transaction /quote/build returns is judged by
// both verifiers like any other before the user signs it, and a venue whose contract the pins don't name is refused
// there (the aggregator is pinned only once its contract and call shape are confirmed with backend/scripts/
// soroswap-check.ts). When the API fails, times out or answers something unreadable, Swap falls back to its own venues
// (swap.ts: the Stellar DEX, the Soroswap router, Aquarius).
//
// Soroswap's plans limit calls a second (Free 1, Starter 10, Professional 50), so calls are paced at SOROSWAP_RPS a
// second (Pacer), beside the per-minute ceiling on quotes (ratelimit.ts `quote`): a call waits for its turn when that
// is at most PACE_WAIT_MS away, and is refused as busy, without asking the API, when it is further. The pace is kept
// per isolate: each instance of the function keeps to it on its own. Soroswap's limits are token buckets too
// (GET /rate-limits/tiers: Free burst 5, refill 1/s; Starter 20, 10/s; Professional 100, 50/s), so the Pacer's burst
// of SOROSWAP_RPS fits inside a bucket of twice that.
import { env } from "./env.ts";

/** How long a call may take before Swap goes on without it. */
export const SOROSWAP_WAIT_MS = 4_000;
/** How long a quote is reused for the same pair and amount: long enough to absorb a double tap, short enough that a
 *  price never goes stale under the user. */
const CACHE_MS = 5_000;
/** The longest a call waits for its turn under SOROSWAP_RPS before it is refused as busy. */
export const PACE_WAIT_MS = 1_000;
/** The liquidity sources a quote may route through. */
export const SOROSWAP_PROTOCOLS = ["soroswap", "phoenix", "aqua", "sdex"] as const;

export interface SoroswapQuoteInput {
  /** Token contract ids (C…), as the API names assets. */
  assetIn: string;
  assetOut: string;
  /** Base units of assetIn. */
  amount: bigint;
  slippageBps: number;
}

/** A quote as read: what Swap needs from it, and the API's own object, passed back unchanged to build it. */
export interface SoroswapQuote {
  amountIn: bigint;
  amountOut: bigint;
  /** The least the swap brings after slippage, where the API states it. */
  minOut: bigint | null;
  priceImpactBps: number | null;
  raw: Record<string, unknown>;
}

/** Why a call gave nothing usable. `status` is the HTTP status where there was one; the key never appears here. */
export class SoroswapError extends Error {
  constructor(readonly reason: "no_key" | "busy" | "http" | "timeout" | "unreadable", readonly status: number | null = null) {
    super(reason === "http" ? `Soroswap API answered ${status}` : `Soroswap API: ${reason}`);
  }
}

/** Spaces calls at `rps` a second, as a bucket that holds a second's worth (the generic cell rate algorithm): up to
 *  `rps` calls go at once, then one every 1/rps s. take() answers whether the call may go, after waiting its turn when
 *  that is at most `maxWaitMs` away; a call further away is refused and takes no turn. At 0 a second nothing goes. */
export class Pacer {
  /** When the next call is due at the steady rate, in ms. */
  private due = 0;
  constructor(private readonly clock: { now(): number; sleep(ms: number): Promise<void> } = {
    now: () => Date.now(),
    sleep: (ms) => new Promise((r) => setTimeout(r, ms)),
  }) {}
  async take(rps: number, maxWaitMs: number): Promise<boolean> {
    if (rps <= 0) return false;
    const interval = 1_000 / rps;
    const now = this.clock.now();
    const due = Math.max(this.due, now);
    const wait = Math.max(0, due - (1_000 - interval) - now);
    if (wait > maxWaitMs) return false;
    this.due = due + interval;
    if (wait > 0) await this.clock.sleep(wait);
    return true;
  }
}

let pacer = new Pacer();

type Fetch = typeof fetch;
let fetcher: Fetch = (...a) => fetch(...a);
/** Tests only: answer the API's calls. */
export function replaceSoroswapFetch(f: Fetch | null): void {
  fetcher = f ?? ((...a) => fetch(...a));
  cache.clear();
  pacer = new Pacer();
}

const cache = new Map<string, { at: number; quote: SoroswapQuote }>();

/** Whether the aggregator can be asked at all: the key is set for these functions. */
export function soroswapConfigured(key: string | undefined = env.soroswapApiKey): boolean {
  return Boolean(key);
}

/** A whole number of base units from the API (a string or a safe integer); null for anything else. */
function wholeUnits(v: unknown): bigint | null {
  if (typeof v === "string" && /^[0-9]{1,20}$/.test(v)) return BigInt(v);
  if (typeof v === "number" && Number.isSafeInteger(v) && v >= 0) return BigInt(v);
  return null;
}

async function call(path: string, body: unknown, key: string | undefined): Promise<unknown> {
  if (!key) throw new SoroswapError("no_key");
  if (!(await pacer.take(env.soroswapRps, PACE_WAIT_MS))) throw new SoroswapError("busy");
  const url = `${env.network.apis.soroswap}${path}${path.includes("?") ? "&" : "?"}network=${env.network.name === "mainnet" ? "mainnet" : "testnet"}`;
  let res: Response;
  try {
    res = await fetcher(url, {
      method: "POST",
      headers: { "content-type": "application/json", authorization: `Bearer ${key}` },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(SOROSWAP_WAIT_MS),
    });
  } catch (e) {
    throw new SoroswapError(e instanceof DOMException && e.name === "TimeoutError" ? "timeout" : "http");
  }
  if (!res.ok) {
    await res.body?.cancel();
    throw new SoroswapError("http", res.status);
  }
  try {
    return await res.json();
  } catch {
    throw new SoroswapError("unreadable");
  }
}

/** A quote for selling `amount` of assetIn, exact in. Reused for CACHE_MS for the same pair, amount and slippage. */
export async function soroswapQuote(input: SoroswapQuoteInput, key: string | undefined = env.soroswapApiKey): Promise<SoroswapQuote> {
  const id = `${input.assetIn}|${input.assetOut}|${input.amount}|${input.slippageBps}`;
  const hit = cache.get(id);
  if (hit && Date.now() - hit.at < CACHE_MS) return hit.quote;
  const body = await call("/quote", {
    assetIn: input.assetIn,
    assetOut: input.assetOut,
    amount: input.amount.toString(),
    tradeType: "EXACT_IN",
    protocols: SOROSWAP_PROTOCOLS,
    slippageBps: input.slippageBps,
  }, key);
  if (!body || typeof body !== "object") throw new SoroswapError("unreadable");
  const raw = body as Record<string, unknown>;
  const amountIn = wholeUnits(raw.amountIn);
  const amountOut = wholeUnits(raw.amountOut);
  if (amountIn === null || amountOut === null || amountIn !== input.amount || amountOut <= 0n) throw new SoroswapError("unreadable");
  const threshold = wholeUnits(raw.otherAmountThreshold);
  const impact = typeof raw.priceImpactPct === "string" || typeof raw.priceImpactPct === "number" ? Number(raw.priceImpactPct) : NaN;
  const quote: SoroswapQuote = {
    amountIn,
    amountOut,
    minOut: threshold !== null && threshold <= amountOut ? threshold : null,
    priceImpactBps: Number.isFinite(impact) && impact >= 0 ? Math.round(impact * 100) : null,
    raw,
  };
  cache.set(id, { at: Date.now(), quote });
  if (cache.size > 500) cache.delete(cache.keys().next().value!);
  return quote;
}

/** The unsigned transaction (base64 XDR) that swaps `quote` from `from`'s account, the proceeds to `from` too. Judged
 *  by the verifiers before anyone signs it; nothing here submits it. */
export async function soroswapBuild(quote: SoroswapQuote, from: string, key: string | undefined = env.soroswapApiKey): Promise<string> {
  const body = await call("/quote/build", { quote: quote.raw, from, to: from }, key);
  const xdr = body && typeof body === "object" ? (body as Record<string, unknown>).xdr : undefined;
  if (typeof xdr !== "string" || !/^[A-Za-z0-9+/=]{20,200000}$/.test(xdr)) throw new SoroswapError("unreadable");
  return xdr;
}
