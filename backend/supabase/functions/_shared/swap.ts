// Swap aggregation (docs/DESIGN-stellar-parity.md §6.8): the Stellar DEX (Horizon path finding), Soroswap (router) and
// Aquarius (find-path API) quote in parallel (SWAP_VENUES); every venue's route that both verifiers would sign is kept
// with the quote, the one that brings the most first, and /swap/build redeems the one the phone shows: the best. The
// swap pays its user (`to` and the minimum out are bound, as the verifiers' call rules check). Where activation is
// sponsored, a swap of a registry asset into XLM by an account with no XLM to spend is the account's one starter swap,
// which DyorHQ pays for (§4.3).
import { Address, Asset, Operation, xdr } from "@stellar/stellar-sdk";
import type { QuoteRoute, StarterSwapReason, SwapQuote, SwapRoute, SwapVenue } from "./contract.ts";
import { resolveAsset, ResolvedAsset } from "./assets.ts";
import { num, sql } from "./db.ts";
import { env } from "./env.ts";
import { baseReserve, positionOf, starterSwapEligibility, starterSwapOffered } from "./fees.ts";
import { ApiError, bad, notFound } from "./http.ts";
import { priceOf } from "./launchpad.ts";
import { assetById, contractAllowlist } from "./networks.ts";
import { createPlan, registerBuilder, StepSpec } from "./plans.ts";
import { referencePrices, usdOf } from "./refprices.ts";
import { starterUsed } from "./sponsor.ts";
import { classicAsset, classicBalances, fromStroops, horizon, invoke, newTx, requireAccount, sv, view } from "./stellar.ts";
import { Intent } from "./verify.ts";

export type Venue = SwapVenue;

export interface Route {
  venue: Venue;
  amountOut: string;
  /** Hops as contract ids (SDEX: classic specs). */
  path: string[];
  /** Aquarius: the swap chain from find-path. */
  chainXdr?: string;
}

/** A route as a quote stores it: its minimum out at the quote's slippage, and its price impact where known. */
interface PricedRoute extends Route {
  minOut: string;
  priceImpactBps: number | null;
  valueInUsd?: number | null;
  valueOutUsd?: number | null;
  totalLossBps?: number | null;
  maxAmountAtImpact?: string | null;
}

/** Price impact, in basis points, above which /swap/build refuses a buy unless the user's override is on
 *  (`acceptHighImpact`); a sell is never refused. The phone holds the same number (`StellarSwapImpact`). */
export const IMPACT_BLOCK_BPS = 1_500;
/** The impact `maxAmountAtImpact` stays within: the phone's warning starts above it. */
export const IMPACT_HINT_BPS = 500;

/** Whether a swap of `sellId` buys: it spends the network's XLM or USDC. Anything else sold (a launch coin, a pasted
 *  token, Blend's test USDC) is a sell, which the impact block never refuses, so a holder can always get out. */
export function isBuy(sellId: string): boolean {
  const net = env.network;
  return [assetById(net, "XLM")?.id, assetById(net, "USDC")?.id].includes(sellId);
}

const VENUE_NAMES: Record<Venue, string> = { sdex: "SDEX", soroswap: "Soroswap", aquarius: "Aquarius" };

/** The venues a quote asks, all at once: the Stellar DEX, Soroswap and Aquarius. The best is the route that brings the
 *  most (`pickBest`), whichever venue it is. A venue that doesn't answer within `VENUE_WAIT`, answers along another
 *  path, or offers a route both verifiers would refuse, is left out of the quote. */
export const SWAP_VENUES: readonly Venue[] = ["sdex", "soroswap", "aquarius"];

/** How long a quote waits for each venue: the Stellar DEX's path search, each Soroswap simulation, Aquarius's find-path.
 *  Every call a quote makes, the amount's and the price impact's, goes out in one round, so a quote waits this long at
 *  most for its venues. Tests shorten it. */
export const VENUE_WAIT = { ms: 8_000 };

/** `call`'s answer, or null when it hasn't come within VENUE_WAIT.ms. The call isn't cancelled (Horizon's client and
 *  the RPC's simulation take no signal); its late answer is dropped. */
async function within<T>(call: Promise<T | null>): Promise<T | null> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<null>((resolve) => (timer = setTimeout(() => resolve(null), VENUE_WAIT.ms)));
  try {
    return await Promise.race([call.catch(() => null), late]);
  } finally {
    clearTimeout(timer);
  }
}

/** Every path Horizon finds on the Stellar DEX from `sell` to `buy` for `amountIn`, with what it brings, the best first. */
async function sdexRoutes(sell: ResolvedAsset, buy: ResolvedAsset, amountIn: bigint): Promise<Route[]> {
  if (!sell.classic || !buy.classic) return [];
  try {
    const call = horizon().strictSendPaths(classicAsset(sell.classic), fromStroops(amountIn), [classicAsset(buy.classic)]);
    const res = await call.call();
    const toSpec = (p: any) => (p.asset_type === "native" ? "native" : `${p.asset_code}:${p.asset_issuer}`);
    return res.records
      .sort((a: any, b: any) => Number(b.destination_amount) - Number(a.destination_amount))
      .map((r: any): Route => {
        const [i, f = ""] = String(r.destination_amount).split(".");
        const out = BigInt(i) * 10_000_000n + BigInt((f + "0000000").slice(0, 7));
        return { venue: "sdex", amountOut: out.toString(), path: [sell.classic!, ...r.path.map(toSpec), buy.classic!] };
      });
  } catch {
    return [];
  }
}

/** Soroswap's output for `amountIn` along `path`, or null. */
async function soroswapOut(path: string[], amountIn: bigint): Promise<bigint | null> {
  try {
    const amounts = (await view(env.network.contracts.soroswapRouter, "router_get_amounts_out", [sv.i128(amountIn), sv.vec(path.map(sv.addr))])) as bigint[];
    return BigInt(amounts[amounts.length - 1]);
  } catch {
    return null;
  }
}

/** The paths Soroswap is asked along: direct, and through XLM or USDC. */
function soroswapPaths(sell: ResolvedAsset, buy: ResolvedAsset): string[][] {
  const hubs = env.network.assets.filter((a) => a.id === "XLM" || a.id === "USDC").map((a) => a.contract);
  const paths: string[][] = [[sell.contract, buy.contract]];
  for (const h of hubs) if (h !== sell.contract && h !== buy.contract) paths.push([sell.contract, h, buy.contract]);
  return paths;
}

/** What find-path brings, as base units: a whole number, as a JSON number within the exact range or a string of digits.
 *  Anything else (missing, a fraction, a number too large to be exact) is null, and the venue is left out. */
function wholeAmount(amount: unknown): string | null {
  if (typeof amount === "number") return Number.isSafeInteger(amount) && amount >= 0 ? String(amount) : null;
  return typeof amount === "string" && /^[0-9]+$/.test(amount) ? amount : null;
}

/** The hops of an Aquarius swap chain: each hop's pool tokens and the token it brings out; null for a chain that isn't
 *  (tokens, pool, token out) hops. */
function chainHops(chainXdr: string): { tokens: string[]; out: string }[] | null {
  try {
    const hops = xdr.ScVal.fromXDR(chainXdr, "base64").vec();
    if (!hops || hops.length === 0) return null;
    return hops.map((h) => {
      const hop = h.vec();
      const pool = hop?.length === 3 ? hop[0].vec() : null;
      if (!hop || !pool) throw new Error("not a hop");
      return { tokens: pool.map((t) => Address.fromScAddress(t.address()).toString()), out: Address.fromScAddress(hop[2].address()).toString() };
    });
  } catch {
    return null;
  }
}

/** The way an Aquarius chain goes, read from the chain itself: `sell`, then each hop's token out. Null unless its first
 *  pool holds `sell`, each next pool holds what the hop before brought, each hop brings out another of its pool's
 *  tokens, and the last brings `buy`: the chain the route's amount, path and minimum are about. */
function chainPath(chainXdr: string, sell: string, buy: string): string[] | null {
  const hops = chainHops(chainXdr);
  if (!hops) return null;
  const path = [sell];
  for (const hop of hops) {
    const from = path[path.length - 1];
    if (!hop.tokens.includes(from) || !hop.tokens.includes(hop.out) || hop.out === from) return null;
    path.push(hop.out);
  }
  return path[path.length - 1] === buy ? path : null;
}

async function quoteAquarius(sell: ResolvedAsset, buy: ResolvedAsset, amountIn: bigint): Promise<Route | null> {
  const api = env.network.apis.aquarius;
  if (!api || !env.network.contracts.aquariusRouter) return null;
  try {
    const res = await fetch(`${api}/find-path/`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ token_in_address: sell.contract, token_out_address: buy.contract, amount: amountIn.toString() }),
      signal: AbortSignal.timeout(VENUE_WAIT.ms),
    });
    if (!res.ok) return null;
    const body = await res.json();
    if (!body.success || typeof body.swap_chain_xdr !== "string") return null;
    const amountOut = wholeAmount(body.amount);
    const path = chainPath(body.swap_chain_xdr, sell.contract, buy.contract);
    if (amountOut === null || path === null) return null;
    return { venue: "aquarius", amountOut, path, chainXdr: body.swap_chain_xdr };
  } catch {
    return null;
  }
}

/** The tokens a route's contract call runs the code of, as both verifiers read them from the call (verify.ts
 *  routeListed, TxVerifier): a Soroswap path, or each hop's pool tokens and token out of an Aquarius chain; null for a
 *  chain that isn't (tokens, pool, token out) hops. None for the Stellar DEX: a path payment runs no token code. */
function routeTokens(route: Route): string[] | null {
  if (route.venue === "sdex") return [];
  if (route.venue === "soroswap") return route.path;
  return chainHops(String(route.chainXdr))?.flatMap((h) => [...h.tokens, h.out]) ?? null;
}

/** Whether both verifiers would sign `route`: every token it goes through is on the allowlist, but for the one sold and
 *  the one bought, the user's own choice. A route through any other token is never offered, since /swap/build would
 *  be refused for it (testnet's Aquarius routes XLM → USDC through AQUA and USDT). */
function signable(route: Route, sell: ResolvedAsset, buy: ResolvedAsset): boolean {
  const tokens = routeTokens(route);
  if (tokens === null) return false;
  const listed = new Set(Object.values(contractAllowlist(env.network)).flat());
  return tokens.every((t) => t === sell.contract || t === buy.contract || listed.has(t));
}

function pickBest(routes: Route[]): Route | null {
  const valid = routes.filter((r) => BigInt(r.amountOut) > 0n);
  if (valid.length === 0) return null;
  return valid.reduce((a, b) => (BigInt(b.amountOut) > BigInt(a.amountOut) ? b : a));
}

/** A venue's answer to a quote: its route for the amount, and what the very same way brings for a thousandth of it
 *  (`small`), for the price impact. Null for the small trade when the venue doesn't answer it, or answers along another
 *  path or chain: that prices other pools, so it never stands in. Both are asked at once, each within VENUE_WAIT. */
interface Answer {
  route: Route;
  smallOut: bigint | null;
}

/** The Stellar DEX: Horizon's best path for the amount, and that same path's output for the small trade when Horizon
 *  still finds it. */
async function askSdex(sell: ResolvedAsset, buy: ResolvedAsset, amountIn: bigint, small: bigint): Promise<Answer | null> {
  const [full, little] = await Promise.all([within(sdexRoutes(sell, buy, amountIn)), small > 0n ? within(sdexRoutes(sell, buy, small)) : null]);
  const route = full?.[0];
  if (!route) return null;
  const same = little?.find((r) => r.path.join() === route.path.join());
  return { route, smallOut: same ? BigInt(same.amountOut) : null };
}

/** Soroswap: the path that brings the most, direct or through XLM or USDC, and its output for the small trade. */
async function askSoroswap(sell: ResolvedAsset, buy: ResolvedAsset, amountIn: bigint, small: bigint): Promise<Answer | null> {
  const answers = await Promise.all(soroswapPaths(sell, buy).map(async (p): Promise<Answer | null> => {
    const [out, smallOut] = await Promise.all([within(soroswapOut(p, amountIn)), small > 0n ? within(soroswapOut(p, small)) : null]);
    return out === null ? null : { route: { venue: "soroswap", amountOut: out.toString(), path: p }, smallOut };
  }));
  const found = answers.filter((a): a is Answer => a !== null);
  const best = pickBest(found.map((a) => a.route));
  return found.find((a) => a.route === best) ?? null;
}

/** Aquarius: find-path's chain for the amount, and its output for the small trade when find-path answers that with the
 *  same chain. */
async function askAquarius(sell: ResolvedAsset, buy: ResolvedAsset, amountIn: bigint, small: bigint): Promise<Answer | null> {
  const [route, little] = await Promise.all([within(quoteAquarius(sell, buy, amountIn)), small > 0n ? within(quoteAquarius(sell, buy, small)) : null]);
  if (!route) return null;
  return { route, smallOut: little && little.chainXdr === route.chainXdr ? BigInt(little.amountOut) : null };
}

/** A route's price impact in basis points, for every venue as Monad works it out for its pools: how much worse the rate
 *  for `amountIn` is than the same path's rate for a thousandth of it (`smallOut`). Null where the small trade rounds
 *  to nothing, or the venue didn't answer it along that path. */
function priceImpact(amountOut: string, smallOut: bigint | null, amountIn: bigint): number | null {
  const small = amountIn / 1_000n;
  if (small === 0n || !smallOut) return null;
  // rate(full) / rate(small) = (out × small) / (smallOut × amountIn)
  const ratio = (BigInt(amountOut) * small * 10_000n) / (smallOut * amountIn);
  return Math.max(0, 10_000 - Number(ratio));
}

/** What one whole unit of `asset` is worth in US dollars, as the app shows it: a registry asset through its reference
 *  price (mainnet prices, also on testnet), a DyorHQ launch coin as its price in its quote asset times that asset's
 *  price. Null when unknown. */
async function usdPerUnit(asset: ResolvedAsset, ref: Awaited<ReturnType<typeof referencePrices>>): Promise<number | null> {
  const registry = assetById(env.network, asset.id);
  if (registry) return usdOf(registry, ref);
  if (asset.kind !== "launch") return null;
  const rows = await sql()`select quote, last_price, pool_token, pool_quote, graduated, token_reserve, quote_reserve from lite.launches where token = ${asset.contract}`;
  if (rows.length === 0) return null;
  const quoteUsd = usdOf(assetById(env.network, rows[0].quote as string), ref);
  const price = Number(num(priceOf(rows[0] as any)));
  return quoteUsd === null || !Number.isFinite(price) || price <= 0 ? null : price * quoteUsd;
}

/** `units` of an asset of `decimals` at `usd` a unit; null for an unknown price. */
function usdValue(units: string | bigint, decimals: number, usd: number | null): number | null {
  if (usd === null) return null;
  return Math.round((Number(BigInt(units)) / 10 ** decimals) * usd * 100) / 100;
}

/** What `route`'s venue brings for `amount` along the very same path or chain; null when it doesn't answer, or answers
 *  along another. */
async function sameWayOut(route: Route, sell: ResolvedAsset, buy: ResolvedAsset, amount: bigint): Promise<bigint | null> {
  switch (route.venue) {
    case "soroswap":
      return await within(soroswapOut(route.path, amount));
    case "sdex": {
      const same = (await within(sdexRoutes(sell, buy, amount)))?.find((r) => r.path.join() === route.path.join());
      return same ? BigInt(same.amountOut) : null;
    }
    case "aquarius": {
      const found = await within(quoteAquarius(sell, buy, amount));
      return found && found.chainXdr === route.chainXdr ? BigInt(found.amountOut) : null;
    }
  }
}

/** The largest of a few shares of `amountIn` (from three quarters down to 1/64) whose impact along `route` is
 *  IMPACT_HINT_BPS or less, measured against the route's rate for a thousandth of the amount (`smallOut`), as
 *  `priceImpact` measures it. All asked at once, within VENUE_WAIT. Null when the route's own impact is within it
 *  already, or nothing answered. */
async function maxAtImpact(route: Route, smallOut: bigint | null, sell: ResolvedAsset, buy: ResolvedAsset, amountIn: bigint,
  impactBps: number | null): Promise<string | null> {
  const small = amountIn / 1_000n;
  if (impactBps === null || impactBps <= IMPACT_HINT_BPS || !smallOut || small === 0n) return null;
  const shares: [bigint, bigint][] = [[3n, 4n], [1n, 2n], [3n, 8n], [1n, 4n], [3n, 16n], [1n, 8n], [1n, 16n], [1n, 32n], [1n, 64n]];
  const tries = await Promise.all(shares.map(async ([n, d]) => {
    const amount = (amountIn * n) / d;
    if (amount <= 0n) return null;
    const out = await sameWayOut(route, sell, buy, amount);
    if (out === null) return null;
    // rate(amount) / rate(small) = (out × small) / (smallOut × amount)
    const impact = Math.max(0, 10_000 - Number((out * small * 10_000n) / (smallOut * amount)));
    return impact <= IMPACT_HINT_BPS ? amount : null;
  }));
  const fits = tries.filter((t): t is bigint => t !== null);
  return fits.length === 0 ? null : fits.reduce((a, b) => (b > a ? b : a)).toString();
}

function minOut(amountOut: string, slippageBps: number): string {
  return ((BigInt(amountOut) * BigInt(10_000 - slippageBps)) / 10_000n).toString();
}

/** What a swap needs to know of the user's account: whether it can receive `buy` without a new trustline (the
 *  classic asset to enable first, or null), and the XLM it can spend. */
async function holder(user: string, buy: ResolvedAsset): Promise<{ enable: string | null; spendable: bigint }> {
  const [acct, reserve] = await Promise.all([classicBalances(user), baseReserve()]);
  const line = buy.classic && buy.classic !== "native" ? buy.classic : null;
  return {
    enable: line && !acct?.balances.some((b) => b.asset === line) ? line : null,
    spendable: BigInt(positionOf(acct, reserve)?.spendable ?? "0"),
  };
}

/** Whether this would be the account's starter swap (DESIGN-stellar-native §2.4: mainnet only), from the quote's
 *  facts. */
async function starterSwapFor(user: string, sell: ResolvedAsset, buy: ResolvedAsset, spendable: bigint, out: string): Promise<{ eligible: boolean; reason: StarterSwapReason | null }> {
  const input = {
    offered: starterSwapOffered(),
    buysXlm: buy.id === "XLM",
    sellsRegistryAsset: Boolean(assetById(env.network, sell.id)) && sell.id !== "XLM",
    spendable,
    minOut: BigInt(out),
    used: false,
  };
  const policy = env.network.feePolicy;
  const first = starterSwapEligibility(input, policy);
  if (!first.eligible) return first;
  return starterSwapEligibility({ ...input, used: await starterUsed(user) }, policy);
}

/** POST /v1/swap/quote: every route of `venues` (Swap's, SWAP_VENUES) for `amountIn` of `sellId`, the best first. */
export async function quote(user: string, sellId: string, buyId: string, amountIn: bigint, slippageBps: number,
  venues: readonly Venue[] = SWAP_VENUES): Promise<SwapQuote> {
  const sell = await resolveAsset(sellId);
  const buy = await resolveAsset(buyId);
  if (sell.contract === buy.contract) throw bad("same_asset", "Pick two different assets.");
  if (slippageBps < 1 || slippageBps > 1_000) throw bad("bad_slippage", "Slippage must be between 0.01% and 10%.");
  // One round: every venue's route and its price impact's small trade are asked at once, each within VENUE_WAIT.
  const small = amountIn / 1_000n;
  const ask = (venue: Venue, find: () => Promise<Answer | null>) => (venues.includes(venue) ? find() : Promise.resolve(null));
  const [answers, account] = await Promise.all([
    Promise.all([
      ask("sdex", () => askSdex(sell, buy, amountIn, small)),
      ask("soroswap", () => askSoroswap(sell, buy, amountIn, small)),
      ask("aquarius", () => askAquarius(sell, buy, amountIn, small)),
    ]),
    holder(user, buy),
  ]);
  const smallOut = new Map<Route, bigint | null>();
  for (const a of answers) if (a) smallOut.set(a.route, a.smallOut);
  const routes = [...smallOut.keys()].filter((r) => BigInt(r.amountOut) > 0n && signable(r, sell, buy));
  const best = pickBest(routes);
  if (!best) throw new ApiError(404, "no_route", `No route from ${sell.code} to ${buy.code} right now.`);
  const ranked = [best, ...routes.filter((r) => r !== best).sort((a, b) => (BigInt(b.amountOut) > BigInt(a.amountOut) ? 1 : -1))];
  // Values in dollars, as the screens show them, and for the best route only, the most it sells within the hint's
  // impact: a price unknown, or a read that fails, leaves them null and never refuses the quote.
  const [usdIn, usdOut] = await referencePrices()
    .then((ref) => Promise.all([usdPerUnit(sell, ref), usdPerUnit(buy, ref)]))
    .catch(() => [null, null] as const);
  const valueIn = usdValue(amountIn, sell.decimals, usdIn);
  const priced: PricedRoute[] = ranked.map((r) => {
    const valueOut = usdValue(r.amountOut, buy.decimals, usdOut);
    return {
      ...r,
      minOut: minOut(r.amountOut, slippageBps),
      priceImpactBps: priceImpact(r.amountOut, smallOut.get(r) ?? null, amountIn),
      valueInUsd: valueIn,
      valueOutUsd: valueOut,
      totalLossBps: valueIn !== null && valueOut !== null && valueIn > 0 ? Math.round((1 - valueOut / valueIn) * 10_000) : null,
    };
  });
  priced[0].maxAmountAtImpact = await maxAtImpact(best, smallOut.get(best) ?? null, sell, buy, amountIn, priced[0].priceImpactBps)
    .catch(() => null);
  const starterSwap = await starterSwapFor(user, sell, buy, account.spendable, priced[0].minOut);
  const request = { sell: sell.id, buy: buy.id, amountIn: amountIn.toString(), slippageBps };
  const [head, ...rest] = priced;
  const rows = await sql()`
    insert into lite.swap_quotes (address, request, best, alternatives)
    values (${user}, ${sql().json(request)}, ${sql().json(head as any)}, ${sql().json(rest as any)})
    returning id, expires_at`;
  const legacy = ({ venue, amountOut, path, chainXdr }: PricedRoute): SwapRoute => ({ venue, amountOut, path, ...(chainXdr ? { chainXdr } : {}) });
  const routeView = (r: PricedRoute, i: number): QuoteRoute => ({
    venue: r.venue,
    amountOut: r.amountOut,
    minOut: r.minOut,
    priceImpactBps: r.priceImpactBps,
    path: r.path,
    best: i === 0,
    valueInUsd: r.valueInUsd ?? null,
    valueOutUsd: r.valueOutUsd ?? null,
    totalLossBps: r.totalLossBps ?? null,
    maxAmountAtImpact: r.maxAmountAtImpact ?? null,
  });
  return {
    quoteId: rows[0].id as string,
    sell: sell.id,
    buy: buy.id,
    amountIn: amountIn.toString(),
    slippageBps,
    best: { ...legacy(head), minOut: head.minOut },
    alternatives: rest.map(legacy),
    expiresAt: new Date(rows[0].expires_at as Date).toISOString(),
    routes: priced.map(routeView),
    needsEnable: account.enable ? [buy.id] : [],
    starterSwap,
  };
}

function swapSpec(req: { sell: string; buy: string; amountIn: string }, r: PricedRoute | (Route & { minOut: string })): StepSpec {
  return { kind: `swap_${r.venue}`, sell: req.sell, buy: req.buy, amountIn: req.amountIn, minOut: r.minOut, path: r.path, chainXdr: r.chainXdr ?? null };
}

/** A swap step's label: the venue it goes through. */
function swapLabel(venue: Venue): string {
  return `Swap via ${VENUE_NAMES[venue]}`;
}

/** POST /v1/swap/build: the route of `venue` (the best when absent), after a user-paid trust step when the bought asset
 *  isn't enabled. A buy (`isBuy`) whose stored impact is above IMPACT_BLOCK_BPS is refused, 422
 *  `price_impact_too_high`, unless `acceptHighImpact` (the user's override), which the step records; a sell, or a route
 *  stored without an impact, is never refused. A starter swap is marked for DyorHQ to pay, with the quote's SDEX route to fall back on (§4.3), which
 *  the plan takes when the picked route's fee-bump doesn't fit and the SDEX route qualifies (plans.ts); the phone binds
 *  a starter to the lesser of the two minimums. `ip`: the request's, for the sponsor's limits. */
export async function buildSwap(user: string, quoteId: string, venue?: Venue, ip: string | null = null, acceptHighImpact = false) {
  if (!/^[0-9a-f-]{36}$/.test(quoteId)) throw notFound("Quote");
  const rows = await sql()`select request, best, alternatives, expires_at from lite.swap_quotes where id = ${quoteId} and address = ${user}`;
  if (rows.length === 0) throw notFound("Quote");
  if ((rows[0].expires_at as Date).getTime() < Date.now() - 60_000) throw new ApiError(410, "quote_expired", "This price is out of date. Get a new quote.");
  const req = rows[0].request as { sell: string; buy: string; amountIn: string; slippageBps?: number };
  const quoted = [rows[0].best, ...((rows[0].alternatives ?? []) as unknown[])] as (Route & { minOut?: string; priceImpactBps?: number | null })[];
  // Quotes stored before every route kept its minimum carry one only for the best.
  const routes = quoted.map((r) => ({ ...r, minOut: r.minOut ?? minOut(r.amountOut, req.slippageBps ?? 100) }));
  const route = venue ? routes.find((r) => r.venue === venue) : routes[0];
  if (!route) throw bad("bad_arg", `This quote has no ${VENUE_NAMES[venue!]} route.`);
  const impact = typeof route.priceImpactBps === "number" ? route.priceImpactBps : null;
  const overImpact = isBuy(req.sell) && impact !== null && impact > IMPACT_BLOCK_BPS;
  if (overImpact && !acceptHighImpact) {
    throw new ApiError(422, "price_impact_too_high", "This swap would move the price too much. Swap a smaller amount.", { impactBps: impact, maxBps: IMPACT_BLOCK_BPS });
  }
  // A swap always names a minimum above 0 (both verifiers refuse one of 0): an output that rounds to nothing is refused.
  if (!/^[0-9]+$/.test(String(route.minOut)) || BigInt(route.minOut) <= 0n) {
    throw bad("bad_amount", "This amount is too small to swap: the least it would bring rounds to 0.");
  }
  const sell = await resolveAsset(req.sell);
  const buy = await resolveAsset(req.buy);
  const account = await holder(user, buy);
  const steps: { label: string; spec: StepSpec }[] = [];
  if (account.enable) steps.push({ label: `Enable ${buy.code}`, spec: { kind: "trust", asset: account.enable } });
  const spec = swapSpec(req, route);
  if (overImpact) spec.acceptedImpactBps = impact;
  const starter = await starterSwapFor(user, sell, buy, account.spendable, route.minOut);
  if (starter.eligible) {
    const sdex = starterFallback(sell.contract, route, routes);
    spec.starter = true;
    spec.fallback = sdex ? { label: swapLabel("sdex"), spec: swapSpec(req, sdex) } : null;
  }
  steps.push({ label: swapLabel(route.venue), spec });
  return await createPlan(user, "swap", steps, ip);
}

/** A starter swap's route to fall back on, should the picked route's fee-bump not fit DyorHQ's cap: the quote's SDEX
 *  route, whose minimum the quote showed, and only for a swap of the network's USDC (`sold`, its contract) into XLM, the
 *  one the phone binds as a starter by its own facts (LiteStore.isStarterSwap). The phone holds any other swap's every
 *  step to the picked route's minimum, so it would refuse that swap's SDEX route below it. Null for none. */
export function starterFallback<R extends { venue: string }>(sold: string, picked: R, routes: R[]): R | null {
  if (picked.venue === "sdex" || sold !== assetById(env.network, "USDC")?.contract) return null;
  return routes.find((r) => r.venue === "sdex") ?? null;
}

function swapIntent(user: string, sell: ResolvedAsset, buy: ResolvedAsset, amountIn: string, out: string, venue: string): Intent {
  return {
    kind: "swap",
    summary: `Swap ${fromStroops(amountIn, sell.decimals)} ${sell.code} for at least ${fromStroops(out, buy.decimals)} ${buy.code}`,
    spend: { [sell.contract]: amountIn },
    receive: { [buy.contract]: out },
    display: { venue, sell: sell.code, buy: buy.code, amountIn, minOut: out },
    to: user,
  };
}

registerBuilder("swap_sdex", async (user, spec) => {
  const sell = await resolveAsset(String(spec.sell));
  const buy = await resolveAsset(String(spec.buy));
  const path = (spec.path as string[]).slice(1, -1).map(classicAsset) as Asset[];
  const acct = await requireAccount(user);
  const tx = newTx(acct)
    .addOperation(
      Operation.pathPaymentStrictSend({
        sendAsset: classicAsset(sell.classic!),
        sendAmount: fromStroops(String(spec.amountIn)),
        destination: user,
        destAsset: classicAsset(buy.classic!),
        destMin: fromStroops(String(spec.minOut)),
        path,
      }),
    )
    .build();
  const intent = swapIntent(user, sell, buy, String(spec.amountIn), String(spec.minOut), VENUE_NAMES.sdex);
  intent.ops = ["pathPaymentStrictSend"];
  return { tx, intent };
});

registerBuilder("swap_soroswap", async (user, spec) => {
  const sell = await resolveAsset(String(spec.sell));
  const buy = await resolveAsset(String(spec.buy));
  const router = env.network.contracts.soroswapRouter;
  const path = spec.path as string[];
  const deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
  const acct = await requireAccount(user);
  const tx = await invoke(acct, router, "swap_exact_tokens_for_tokens", [
    sv.i128(String(spec.amountIn)),
    sv.i128(String(spec.minOut)),
    sv.vec(path.map(sv.addr)),
    sv.addr(user),
    sv.u64(deadline),
  ]);
  const intent = swapIntent(user, sell, buy, String(spec.amountIn), String(spec.minOut), VENUE_NAMES.soroswap);
  intent.calls = [{ contract: router, fn: "swap_exact_tokens_for_tokens" }];
  return { tx, intent };
});

registerBuilder("swap_aquarius", async (user, spec) => {
  const sell = await resolveAsset(String(spec.sell));
  const buy = await resolveAsset(String(spec.buy));
  const router = env.network.contracts.aquariusRouter!;
  const chain = xdr.ScVal.fromXDR(String(spec.chainXdr), "base64");
  const acct = await requireAccount(user);
  const tx = await invoke(acct, router, "swap_chained", [sv.addr(user), chain, sv.addr(sell.contract), sv.u128(String(spec.amountIn)), sv.u128(String(spec.minOut))]);
  const intent = swapIntent(user, sell, buy, String(spec.amountIn), String(spec.minOut), VENUE_NAMES.aquarius);
  intent.calls = [{ contract: router, fn: "swap_chained" }];
  return { tx, intent };
});

