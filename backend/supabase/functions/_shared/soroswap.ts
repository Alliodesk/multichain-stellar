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
// Swap asks the API on testnet only (soroswapApiUsed), where its quotes come from Soroswap's own pools and it builds a
// call to the pinned Soroswap router (routerRouteOf, routerSwapRefusal). Mainnet keeps its own venues until the
// aggregator's contract is pinned and its call shape is verified.
import { Address, FeeBumpTransaction, scValToBigInt, StrKey, Transaction, TransactionBuilder, xdr } from "@stellar/stellar-sdk";
import { env } from "./env.ts";
import { errorText } from "./http.ts";
import type { NetworkConfig } from "./networks.ts";

/** How long a call may take before Swap goes on without it, in ms. Tests shorten it. */
export const SOROSWAP_WAIT = { ms: 4_000 };
/** How long a quote is reused for the same pair and amount: long enough to absorb a double tap, short enough that a
 *  price never goes stale under the user. */
const CACHE_MS = 5_000;
/** The liquidity sources a quote may route through. */
export const SOROSWAP_PROTOCOLS = ["soroswap", "phoenix", "aqua", "sdex"] as const;

/** The sources a quote asks on `net`: on testnet only Soroswap's pools, the only ones the API routes there. */
export function soroswapProtocols(net: Pick<NetworkConfig, "name"> = env.network): readonly string[] {
  return net.name === "mainnet" ? SOROSWAP_PROTOCOLS : ["soroswap"];
}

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
  constructor(readonly reason: "no_key" | "http" | "timeout" | "unreadable", readonly status: number | null = null) {
    super(reason === "http" ? `Soroswap API answered ${status}` : `Soroswap API: ${reason}`);
  }
}

type Fetch = typeof fetch;
let fetcher: Fetch = (...a) => fetch(...a);
/** Tests only: answer the API's calls. */
export function replaceSoroswapFetch(f: Fetch | null): void {
  fetcher = f ?? ((...a) => fetch(...a));
  cache.clear();
}

const cache = new Map<string, { at: number; quote: SoroswapQuote }>();

/** Whether the aggregator can be asked at all: the key is set for these functions. */
export function soroswapConfigured(key: string | undefined = env.soroswapApiKey): boolean {
  return Boolean(key);
}

/** Whether Swap asks the API for a quote and builds through it: on testnet, with the key set. Mainnet doesn't until
 *  the aggregator's contract is pinned and its call shape verified (soroswap-check.ts): its swaps keep the app's own
 *  venues. A key that doesn't look like one counts as none, logged by name only. */
export function soroswapApiUsed(net: Pick<NetworkConfig, "name"> = env.network, key?: string): boolean {
  if (net.name !== "testnet") return false;
  try {
    return soroswapConfigured(key ?? env.soroswapApiKey);
  } catch (e) {
    console.warn("swap: the Soroswap API isn't asked:", errorText(e, 200));
    return false;
  }
}

/** A whole number of base units from the API (a string or a safe integer); null for anything else. */
function wholeUnits(v: unknown): bigint | null {
  if (typeof v === "string" && /^[0-9]{1,20}$/.test(v)) return BigInt(v);
  if (typeof v === "number" && Number.isSafeInteger(v) && v >= 0) return BigInt(v);
  return null;
}

async function call(path: string, body: unknown, key: string | undefined): Promise<unknown> {
  if (!key) throw new SoroswapError("no_key");
  const url = `${env.network.apis.soroswap}${path}${path.includes("?") ? "&" : "?"}network=${env.network.name === "mainnet" ? "mainnet" : "testnet"}`;
  let res: Response;
  try {
    res = await fetcher(url, {
      method: "POST",
      headers: { "content-type": "application/json", authorization: `Bearer ${key}` },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(SOROSWAP_WAIT.ms),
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
    protocols: soroswapProtocols(),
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

// ------------------------------------------------------------------------------------------------ testnet's router route

/** One way a route splits the amount, as the phone shows it (contract.ts QuoteRoute.plan). */
export interface RouteSplit {
  /** The share of the amount it takes, 0–100. */
  percent: number;
  /** The venue of each hop where known (`soroswap`, `sdex`, `aquarius`, `phoenix`), else the route's venue once. */
  venues: string[];
  /** How many pools (or order books) it goes through: its path's hops. */
  pools: number;
}

/** A quote the router can take: the one path it goes along, sell asset to buy asset, and how it splits. */
export interface SoroswapRouterRoute {
  path: string[];
  plan: RouteSplit[];
}

/** A protocol name from the API as the app's venue name (Aqua is Aquarius); null for anything that isn't a name. */
function venueName(protocol: unknown): string | null {
  if (typeof protocol !== "string" || !/^[a-z0-9_]{1,20}$/i.test(protocol)) return null;
  const name = protocol.toLowerCase();
  return name === "aqua" ? "aquarius" : name;
}

/** The venue of each hop of the `i`th split, where the quote's rawTrade names them (an aggregator trade's
 *  distribution); null where it doesn't, or names another count of hops. */
function hopVenues(raw: Record<string, unknown>, i: number, hops: number): string[] | null {
  const trade = raw.rawTrade;
  const dist = trade && typeof trade === "object" ? (trade as Record<string, unknown>).distribution : null;
  const entry = Array.isArray(dist) ? dist[i] : null;
  const list = entry && typeof entry === "object" ? (entry as Record<string, unknown>).hops : null;
  if (!Array.isArray(list) || list.length !== hops) return null;
  const names = list.map((h) => venueName(h && typeof h === "object" ? (h as Record<string, unknown>).protocol : null));
  return names.every((n): n is string => n !== null) ? names : null;
}

/** The route of a testnet quote, or why it can't be used (a short reason, never a key): the API must answer platform
 *  "router" (Soroswap's router, which takes one path) with one routePlan entry of 100%, along a path of contract ids
 *  from `sell` to `buy`. Anything else (the aggregator, the Stellar DEX, a split, another pair) is refused, and Swap
 *  keeps its own routes. */
export function routerRouteOf(raw: Record<string, unknown>, sell: string, buy: string): SoroswapRouterRoute | string {
  if (raw.platform !== "router") return `platform ${typeof raw.platform === "string" ? raw.platform.slice(0, 20) : "missing"}`;
  const plan = raw.routePlan;
  if (!Array.isArray(plan) || plan.length === 0) return "no routePlan";
  const splits: { percent: number; path: string[]; protocol: unknown }[] = [];
  for (const item of plan) {
    const info = item && typeof item === "object" ? (item as Record<string, unknown>).swapInfo : null;
    const path = info && typeof info === "object" ? (info as Record<string, unknown>).path : null;
    const percent = Number((item as Record<string, unknown>).percent);
    if (!Array.isArray(path) || path.length < 2 || !path.every((t) => typeof t === "string" && StrKey.isValidContract(t))) return "a path that isn't contract ids";
    if (!Number.isFinite(percent) || percent <= 0 || percent > 100) return "a share that isn't a percentage";
    splits.push({ percent, path: path as string[], protocol: (info as Record<string, unknown>).protocol });
  }
  if (Math.abs(splits.reduce((sum, s) => sum + s.percent, 0) - 100) > 1e-9) return "shares that don't add up to 100";
  if (splits.length !== 1) return `split across ${splits.length} paths`;
  const [only] = splits;
  if (only.path[0] !== sell || only.path[only.path.length - 1] !== buy) return "a path for another pair";
  const pools = only.path.length - 1;
  const venue = venueName(only.protocol);
  return { path: only.path, plan: [{ percent: only.percent, venues: hopVenues(raw, 0, pools) ?? (venue ? [venue] : []), pools }] };
}

/** How far out a router call's deadline, and the transaction's own expiry, may be: what the app's own router call sets
 *  (swap.ts) and how long a user's transaction is valid (stellar.ts USER_TX_TIMEOUT_S). */
export const ROUTER_DEADLINE_MAX_S = 600;

/** What a transaction the API built must be, from the quote the user saw. */
export interface RouterSwapWant {
  user: string;
  passphrase: string;
  /** The pinned Soroswap router. */
  router: string;
  amountIn: bigint;
  /** The least the quote promised after the user's slippage. */
  minOut: bigint;
  path: string[];
  /** The swap class's fee ceiling, stroops. */
  maxFee: bigint;
  /** The user's next sequence number, where known. */
  sequence?: bigint;
  /** Unix seconds. */
  now: number;
}

function addressOf(v: xdr.ScVal | undefined): string | null {
  try {
    return v && v.switch() === xdr.ScValType.scvAddress() ? Address.fromScVal(v).toString() : null;
  } catch {
    return null;
  }
}

function intOf(v: xdr.ScVal | undefined, type: xdr.ScValType): bigint | null {
  return v && v.switch() === type ? scValToBigInt(v) : null;
}

/** The transaction the API built (base64 XDR), when it is exactly the swap the quote showed: one call, from the user,
 *  of the pinned router's swap_exact_tokens_for_tokens(amount_in, amount_out_min, path, to, deadline) with amount_in
 *  the quote's, amount_out_min above 0 and at least the minimum the quote promised, its path, `to` the user, and the
 *  deadline and the transaction's expiry no more than ROUTER_DEADLINE_MAX_S out; Soroban resources declared, a fee
 *  within the swap class's ceiling and, where known, the user's next sequence number. Otherwise why not (a short
 *  reason, never a key): Swap then builds the router call itself. Both verifiers still judge what is handed out. */
export function routerSwapRefusal(envelope: string, want: RouterSwapWant): { tx: Transaction } | string {
  let tx: Transaction | FeeBumpTransaction;
  try {
    tx = TransactionBuilder.fromXDR(envelope, want.passphrase);
  } catch {
    return "unreadable transaction";
  }
  if (tx instanceof FeeBumpTransaction) return "a fee-bump";
  if (tx.source !== want.user) return "from another account";
  if (want.sequence !== undefined && BigInt(tx.sequence) !== want.sequence) return "another sequence number";
  const max = Number(tx.timeBounds?.maxTime ?? 0);
  if (!max || max <= want.now || max > want.now + ROUTER_DEADLINE_MAX_S) return "an expiry too far out, or none";
  if (tx.operations.length !== 1 || tx.operations[0].type !== "invokeHostFunction") return "not one contract call";
  const fn = (tx.operations[0] as unknown as { func: xdr.HostFunction }).func;
  if (fn.switch() !== xdr.HostFunctionType.hostFunctionTypeInvokeContract()) return "not one contract call";
  const call = fn.invokeContract();
  if (call.contractAddress().switch() !== xdr.ScAddressType.scAddressTypeContract()) return "not one contract call";
  if (Address.fromScAddress(call.contractAddress()).toString() !== want.router) return "another contract than the router";
  if (call.functionName().toString() !== "swap_exact_tokens_for_tokens") return "another function than swap_exact_tokens_for_tokens";
  const args = call.args();
  if (args.length !== 5) return "other arguments";
  const amountIn = intOf(args[0], xdr.ScValType.scvI128());
  const minOut = intOf(args[1], xdr.ScValType.scvI128());
  const deadline = intOf(args[4], xdr.ScValType.scvU64());
  const path = args[2].switch() === xdr.ScValType.scvVec() ? (args[2].vec() ?? []).map(addressOf) : null;
  if (amountIn !== want.amountIn) return "another amount in";
  if (minOut === null || minOut <= 0n || minOut < want.minOut) return "a lower minimum out";
  if (!path || path.join() !== want.path.join()) return "another path";
  if (addressOf(args[3]) !== want.user) return "proceeds to another account";
  if (deadline === null || deadline <= BigInt(want.now) || deadline > BigInt(want.now + ROUTER_DEADLINE_MAX_S)) return "a deadline too far out";
  const ext = tx.toEnvelope().v1().tx().ext();
  if (ext.switch() !== 1) return "no Soroban resources";
  if (BigInt(tx.fee) > want.maxFee) return "a fee above the swap ceiling";
  return { tx };
}
