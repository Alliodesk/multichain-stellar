// Launch liquidity (docs/DESIGN-launch-liquidity.md §4): anyone may add to a graduated launch's Soroswap pair and take
// their own liquidity back out, through Soroswap's router. No DyorHQ contract sits in between and DyorHQ takes no share:
// the user's LP earns the pool's whole fee on its share, as the locked LP does on its own.
//
// - An add takes exactly the amounts the review shows or nothing: its desired amounts are its minimums, and the
//   transfers the user signs carry the amounts the router computes from the reserves when it runs. A pool that trades
//   before the build is refused (pool_moved): nothing is signed. One that trades after the build, while the review is
//   open or before inclusion, makes the add fail on chain: nothing is added, and only the network fee is paid.
// - A removal signs only the LP it sends, so it goes through at any price above its minimums (the swap's slippage).
// - The phone prices both from its own fresh read of the pool and sends the exact figures it will sign for: an add's
//   two amounts, a removal's LP and minimums. The server builds exactly those or says why not (pool_moved,
//   position_changed), so the plan never differs from what the phone bound because the pool traded in between.
import type { LaunchLiquidity, LiquidityPosition, LiquidityPositions, LiquidityQuote, PlanView, Usd, View } from "./contract.ts";
import { sql } from "./db.ts";
import { env } from "./env.ts";
import { ApiError, bad } from "./http.ts";
import { isqrt, launchRecordV2, launchStatusV2, lockedPositionOf } from "./launchpad_v2.ts";
import { assetById, PriceRef } from "./networks.ts";
import { createPlan, registerBuilder } from "./plans.ts";
import { referencePrices, RefPrice } from "./refprices.ts";
import { fromStroops, invoke, isContractId, requireAccount, sv, view } from "./stellar.ts";
import { Intent, soroswapPair } from "./verify.ts";

/** Soroswap's fee on every swap's input, in basis points: what the pool's LPs share. */
export const POOL_FEE_BPS = 30;
/** The LP a Soroswap pair keeps for ever at its first deposit: no one's position. */
export const MINIMUM_LIQUIDITY = 1_000n;
/** The most of a position a removal takes, in basis points. */
const ALL = 10_000n;
const DEADLINE_SECS = 600;

/** A graduated launch's pool: its launch token, the quote and their pair, with what the app names them by. */
export interface LaunchPool {
  token: string;
  quote: string;
  pair: string;
  symbol: string;
  /** The quote's registry id (XLM, USDC) and code; the contract id when the registry doesn't know it. */
  quoteId: string;
  quoteCode: string;
  quoteDecimals: number;
  holderSharing: boolean;
}

/** A pool's reserves, in its launch token and its quote, and its LP supply. */
export interface Reserves {
  token: bigint;
  quote: bigint;
  total: bigint;
}

// ------------------------------------------------------------------------------------------------ the maths

/** The quote an add of `tokenAmount` takes with it, as Soroswap's router computes it when the launch token is its
 *  token_a: floor(amount · r_quote / r_token). The router uses all of token_a and this much of token_b. */
export function quoteFor(tokenAmount: bigint, r: Reserves): bigint {
  return r.token === 0n ? 0n : (tokenAmount * r.quote) / r.token;
}

/** The exact pair of amounts an add takes for what the user typed on either side: the launch token's amount (typed, or
 *  the most the typed quote buys at the pool's ratio), and the quote the router computes for it, which is never more
 *  than typed. */
export function addAmounts(side: "token" | "quote", amount: bigint, r: Reserves): { token: bigint; quote: bigint } {
  const token = side === "token" ? amount : r.quote === 0n ? 0n : (amount * r.token) / r.quote;
  return { token, quote: quoteFor(token, r) };
}

/** The LP an add of `token` and `quote` mints: min(token · T / r_token, quote · T / r_quote), as the pair rounds it. */
export function lpMinted(token: bigint, quote: bigint, r: Reserves): bigint {
  if (r.token === 0n || r.quote === 0n) return 0n;
  const a = (token * r.total) / r.token;
  const b = (quote * r.total) / r.quote;
  return a < b ? a : b;
}

/** What `lp` withdraws, as the pair rounds it: floor(lp · r / T) of each side. */
export function removalAmounts(lp: bigint, r: Reserves): { token: bigint; quote: bigint } {
  if (r.total === 0n) return { token: 0n, quote: 0n };
  return { token: (lp * r.token) / r.total, quote: (lp * r.quote) / r.total };
}

/** `amount` less `slippageBps`, rounded down: a removal's minimum, as a swap's minOut. */
export function lessSlippage(amount: bigint, slippageBps: number): bigint {
  return (amount * BigInt(10_000 - slippageBps)) / 10_000n;
}

/** A share of the pool, in basis points of its LP supply, rounded down. */
export function shareBps(lp: bigint, total: bigint): number {
  return total === 0n ? 0 : Number((lp * 10_000n) / total);
}

/** The value of `lp` in √k units: isqrt(r_token · r_quote) · lp / T, the lp-locker's own measure of a position. */
export function rootValue(lp: bigint, r: Reserves): bigint {
  return r.total === 0n ? 0n : (isqrt(r.token * r.quote) * lp) / r.total;
}

/** The fees a position earned since its cost basis (`principalRoot`, its √k value when it was added): the growth of its
 *  √k value, at least 0, in each token at the pool's reserves now (growth · r / √k). */
export function feesEarned(lp: bigint, principalRoot: bigint, r: Reserves): { token: bigint; quote: bigint } {
  const root = isqrt(r.token * r.quote);
  const value = r.total === 0n ? 0n : (root * lp) / r.total;
  const growth = value > principalRoot ? value - principalRoot : 0n;
  if (root === 0n || growth === 0n) return { token: 0n, quote: 0n };
  return { token: (growth * r.token) / root, quote: (growth * r.quote) / root };
}

/** The estimated yearly fee rate in basis points from a day's volume in the quote: fee × volume × 365 / the pool's
 *  value in the quote (both sides at its price, 2 × r_quote). */
export function feeAprBps(volume24hQuote: bigint, r: Reserves): number {
  if (r.quote === 0n) return 0;
  return Number((BigInt(POOL_FEE_BPS) * volume24hQuote * 365n) / (2n * r.quote));
}

/** What a position withdrawing `tokenAmount` and `quoteAmount` is worth in USD, the coin at the pool's price (so about
 *  twice its quote side), to the cent; null without the quote's price. */
export function positionUsd(tokenAmount: bigint, quoteAmount: bigint, r: Reserves, quoteUsd: number | null, decimals = 7): Usd {
  if (quoteUsd === null) return null;
  const inQuote = quoteAmount + (r.token === 0n ? 0n : (tokenAmount * r.quote) / r.token);
  return Math.round((Number(inQuote) / 10 ** decimals) * quoteUsd * 100) / 100 || 0;
}

/** An add of exactly `tokenAmount` and `quoteAmount` fits the pool now: the router takes both only when the quote is
 *  its own for the token's amount (desired = minimum). 422 amount_too_small when a side is nothing; 409 pool_moved
 *  when the pool's ratio no longer gives these two amounts (it traded since the phone priced them). */
export function checkAddFits(tokenAmount: bigint, quoteAmount: bigint, r: Reserves): void {
  if (tokenAmount <= 0n || quoteAmount <= 0n) {
    throw new ApiError(422, "amount_too_small", "That's too little to add: the pool's ratio leaves nothing on one side.");
  }
  if (quoteFor(tokenAmount, r) !== quoteAmount) throw new ApiError(409, "pool_moved", POOL_MOVED, { action: "add" });
}

/** A removal of exactly `lp` with these minimums, against the account's LP (`held`) and the pool now: what it would pay
 *  and its share of the position in basis points, to the nearest (display). 422 nothing_to_remove without LP; 409 position_changed
 *  when the account holds less LP than the phone read; 422 amount_too_small when a side would pay nothing; 409
 *  pool_moved (action remove) when the pool now pays less than a minimum. */
export function checkRemoval(lp: bigint, held: bigint, minToken: bigint, minQuote: bigint, r: Reserves): { est: { token: bigint; quote: bigint }; bps: number } {
  if (held <= 0n) throw new ApiError(422, "nothing_to_remove", "This account has no liquidity in this pool.");
  if (lp > held) {
    throw new ApiError(409, "position_changed", "Your liquidity in this pool changed since your review. Nothing was built. Review it again.", {
      lp: lp.toString(),
      held: held.toString(),
    });
  }
  const est = removalAmounts(lp, r);
  if (est.token <= 0n || est.quote <= 0n) throw new ApiError(422, "amount_too_small", "That's too little to remove: one side would pay nothing.");
  if (minToken > est.token || minQuote > est.quote) {
    throw new ApiError(409, "pool_moved", POOL_MOVED_REMOVE, { action: "remove" });
  }
  // The share removed, as the user picked it: to the nearest basis point (half of an odd balance is still 50%), at
  // least 1, and 100% only for the whole balance.
  const bps = lp === held ? 10_000 : Math.min(9_999, Math.max(1, Number((lp * ALL * 2n + held) / (2n * held))));
  return { est, bps };
}

// ------------------------------------------------------------------------------------------------ reads

/** The launch's pool, once it graduated to Soroswap: 422 liquidity_closed otherwise (on the curve, refunded, or
 *  graduated elsewhere). The pair is the one the factory derives for the launch token and its quote, which the phone
 *  derives too. A removal (`removal`) only needs the pool to exist. */
export async function launchPool(token: string, removal = false): Promise<LaunchPool> {
  if (!isContractId(token)) throw bad("bad_token", "token must be a launch's C… address.");
  const status = await launchStatusV2(token, { probe: false });
  const soroswap = status.phase === "graduated" && status.pool !== null && status.graduatedVenue?.kind === "Soroswap";
  if (!soroswap || (!removal && !status.actions.addLiquidity)) {
    throw new ApiError(422, "liquidity_closed", "Liquidity opens when this coin graduates to Soroswap.");
  }
  const launch = await launchRecordV2(token);
  const pair = soroswapPair(env.network.contracts.soroswapFactory, token, launch.quote, env.network.passphrase);
  if (pair !== status.pool) throw new ApiError(502, "pool_unknown", "This coin's pool isn't the one Soroswap's factory names. Nothing was built.");
  const asset = assetById(env.network, launch.quote);
  return {
    token,
    quote: launch.quote,
    pair,
    symbol: launch.symbol,
    quoteId: asset?.id ?? launch.quote,
    quoteCode: asset?.code ?? launch.quote.slice(0, 4),
    quoteDecimals: asset?.decimals ?? 7,
    holderSharing: launch.holderSharing,
  };
}

/** The pool's reserves and LP supply, read now. */
export async function reservesOf(pool: LaunchPool): Promise<Reserves> {
  const [reserves, token0, total] = await Promise.all([view(pool.pair, "get_reserves"), view(pool.pair, "token_0"), view(pool.pair, "total_supply")]);
  const tokenFirst = String(token0) === pool.token;
  return { token: BigInt(reserves[tokenFirst ? 0 : 1]), quote: BigInt(reserves[tokenFirst ? 1 : 0]), total: BigInt(total) };
}

/** How long a public view reads a pair's reserves from this isolate's copy: an account's public view reads each pool at
 *  most once a minute, whoever asks (as Earn's public view reads Blend's pools). */
const PUBLIC_RESERVES_MS = 60_000;
const publicReserves = new Map<string, { at: number; r: Reserves }>();

/** A pair's reserves for a public view: this isolate's copy when under a minute old, else read and kept. */
async function publicReservesOf(pool: LaunchPool, now: number): Promise<Reserves> {
  const hit = publicReserves.get(pool.pair);
  if (hit && now - hit.at < PUBLIC_RESERVES_MS && now >= hit.at) return hit.r;
  const r = await reservesOf(pool);
  if (publicReserves.size >= 1_000) publicReserves.clear();
  publicReserves.set(pool.pair, { at: now, r });
  return r;
}

/** Drops the public views' reserves (tests). */
export function forgetPublicReserves(): void {
  publicReserves.clear();
}

/** Positions read at once: each is up to four simulations (three for its pool, one for the account's LP). */
export const POSITION_READS = 8;

/** `fn` over `items`, at most `limit` at once, in order. */
async function mapLimited<T, R>(items: T[], limit: number, fn: (item: T) => Promise<R>): Promise<R[]> {
  const out: R[] = new Array(items.length);
  let next = 0;
  const worker = async () => {
    while (next < items.length) {
      const i = next++;
      out[i] = await fn(items[i]);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return out;
}

/** `holder`'s balance of `contract` (a token, or a pair's LP), in base units. */
async function balanceOf(contract: string, holder: string): Promise<bigint> {
  return BigInt((await view(contract, "balance", [sv.addr(holder)])) ?? 0n);
}

/** The quote that traded in the launch's pool over the last 24 hours, as the indexer recorded its swaps. */
async function volume24h(token: string): Promise<bigint> {
  const rows = await sql()`select coalesce(sum(quote_amount), 0)::text as v from lite.pool_swaps where token = ${token} and ts > now() - interval '24 hours'`;
  return BigInt(String(rows[0]?.v ?? "0").split(".")[0]);
}

/** GET /v1/launches/:token/liquidity (docs/DESIGN-launch-liquidity.md §4.2): the pool's depth, split into the locked
 *  LP and what users added, its fee and an estimate of its yearly rate from the last day's volume. Closed (open false,
 *  the rest null) until the launch graduates to Soroswap. */
export async function launchLiquidity(token: string): Promise<LaunchLiquidity> {
  let pool: LaunchPool;
  try {
    pool = await launchPool(token);
  } catch (err) {
    if (err instanceof ApiError && err.code === "liquidity_closed") return { open: false, token, pair: null, quote: null, pool: null };
    throw err;
  }
  const [r, locked, volume] = await Promise.all([reservesOf(pool), lockedPositionOf(pool.pair, pool.token), volume24h(pool.token)]);
  const lockedLp = locked?.lp ?? 0n;
  const usersLp = r.total - lockedLp - MINIMUM_LIQUIDITY;
  return {
    open: true,
    token,
    pair: pool.pair,
    quote: pool.quoteId,
    pool: {
      tokenReserve: r.token.toString(),
      quoteReserve: r.quote.toString(),
      totalLp: r.total.toString(),
      lockedLp: lockedLp.toString(),
      usersLp: (usersLp > 0n ? usersLp : 0n).toString(),
      feeBps: POOL_FEE_BPS,
      volume24hQuote: volume.toString(),
      feeApr24hBps: feeAprBps(volume, r),
      holderSharing: pool.holderSharing,
    },
  };
}


// ------------------------------------------------------------------------------------------------ positions

/** GET /v1/liquidity/positions (docs/DESIGN-launch-liquidity.md §4.6): `address`'s positions as the indexer recorded
 *  them (lite.lp_positions, the 50 most recently changed), each valued with its pool's reserves (which it carries): for
 *  the owner, its LP read live from the pair, what it would withdraw now, and while the basis is known and the indexer
 *  has caught up with the LP, its fees earned and its value against holding what it deposited. With `token`, that
 *  launch's pool alone, read live even before the indexer has seen the account's LP.
 *  The public view (`scope` "public") reads no account balance: the indexed LP, each pool's reserves at most a minute
 *  old, and no cost basis (fees earned and the comparison null), as holdings' public view leaves DyorHQ's history out. */
export async function liquidityPositions(
  address: string,
  token: string | null = null,
  opts: { refs?: Record<PriceRef, RefPrice>; scope?: View; now?: number } = {},
): Promise<LiquidityPositions> {
  const owner = (opts.scope ?? "owner") === "owner";
  const now = opts.now ?? Date.now();
  const rows = token === null
    ? await sql()`
        select p.pair, p.token, p.lp::text as lp, p.principal_root::text as principal, p.deposited_token::text as dt,
               p.deposited_quote::text as dq, p.basis_known, l.symbol, l.quote
          from lite.lp_positions p join lite.launches l on l.token = p.token
         where p.account = ${address} and p.lp > 0
         order by p.updated_ledger desc limit 50`
    : await sql()`
        select p.pair, p.token, p.lp::text as lp, p.principal_root::text as principal, p.deposited_token::text as dt,
               p.deposited_quote::text as dq, p.basis_known, l.symbol, l.quote
          from lite.lp_positions p join lite.launches l on l.token = p.token
         where p.account = ${address} and p.token = ${token}`;
  const known = new Map(rows.map((r) => [String(r.token), r]));
  const pools: { token: string; quote: string; pair: string; symbol: string }[] = rows.map((r) => ({
    token: String(r.token),
    quote: String(r.quote),
    pair: String(r.pair),
    symbol: String(r.symbol),
  }));
  if (owner && token !== null && pools.length === 0) {
    const pool = await launchPool(token, true).catch((err) => {
      if (err instanceof ApiError && err.code === "liquidity_closed") return null;
      throw err;
    });
    if (pool) pools.push({ token, quote: pool.quote, pair: pool.pair, symbol: pool.symbol });
  }
  const prices = pools.length === 0 ? null : opts.refs ?? await referencePrices();
  const positions = await mapLimited(pools, POSITION_READS, async (p): Promise<LiquidityPosition | null> => {
    const pool = { token: p.token, quote: p.quote, pair: p.pair } as LaunchPool;
    const quote = assetById(env.network, p.quote);
    const row = known.get(p.token);
    const indexed = row ? BigInt(String(row.lp).split(".")[0]) : 0n;
    const [r, lp] = owner
      ? await Promise.all([reservesOf(pool), balanceOf(p.pair, address)])
      : [await publicReservesOf(pool, now), indexed];
    if (lp <= 0n) return null;
    const pending = !row || indexed !== lp;
    const basisKnown = row ? row.basis_known === true : false;
    const paid = removalAmounts(lp, r);
    let feesEarnedOut: LiquidityPosition["feesEarned"] = null;
    let vsHold: string | null = null;
    if (owner && row && basisKnown && !pending) {
      const fees = feesEarned(lp, BigInt(String(row.principal).split(".")[0]), r);
      feesEarnedOut = { token: fees.token.toString(), quote: fees.quote.toString() };
      const inQuote = (t: bigint, q: bigint) => q + (r.token === 0n ? 0n : (t * r.quote) / r.token);
      const held = inQuote(BigInt(String(row.dt).split(".")[0]), BigInt(String(row.dq).split(".")[0]));
      vsHold = (inQuote(paid.token, paid.quote) - held).toString();
    }
    return {
      token: p.token,
      symbol: p.symbol,
      quote: quote?.id ?? p.quote,
      pair: p.pair,
      lp: lp.toString(),
      shareBps: shareBps(lp, r.total),
      tokenAmount: paid.token.toString(),
      quoteAmount: paid.quote.toString(),
      feesEarned: feesEarnedOut,
      vsHoldQuote: vsHold,
      basisKnown,
      pending,
      valueUsd: positionUsd(paid.token, paid.quote, r, quote?.priceRef && prices ? prices[quote.priceRef].usd : null, quote?.decimals),
      reserves: { token: r.token.toString(), quote: r.quote.toString(), totalLp: r.total.toString() },
    };
  });
  return { positions: positions.filter((p): p is LiquidityPosition => p !== null) };
}

// ------------------------------------------------------------------------------------------------ adding

/** What the user typed for a quote: the amount on one side, the other following the pool's ratio. */
export interface LiquidityQuoteInput {
  token: string;
  side: "token" | "quote";
  amount: bigint;
}

/** An add as the phone priced it from its own read of the pool: exactly these two amounts. */
export interface LiquidityAddInput {
  token: string;
  tokenAmount: bigint;
  quoteAmount: bigint;
}

/** POST /v1/liquidity/quote: what an add typed as `input` takes now, the LP it mints and the share it leaves the account
 *  with. Nothing is kept: the phone prices the add itself from a fresh read when it builds. */
export async function liquidityQuote(user: string, input: LiquidityQuoteInput): Promise<LiquidityQuote> {
  const pool = await launchPool(input.token);
  const [r, held] = await Promise.all([reservesOf(pool), balanceOf(pool.pair, user)]);
  const amounts = addAmounts(input.side, input.amount, r);
  if (amounts.token <= 0n || amounts.quote <= 0n) {
    throw new ApiError(422, "amount_too_small", "That's too little to add: the pool's ratio leaves nothing on one side.");
  }
  const minted = lpMinted(amounts.token, amounts.quote, r);
  return {
    token: pool.token,
    quote: pool.quoteId,
    pair: pool.pair,
    tokenAmount: amounts.token.toString(),
    quoteAmount: amounts.quote.toString(),
    lpEstimate: minted.toString(),
    shareAfterBps: shareBps(held + minted, r.total + minted),
    reserves: { token: r.token.toString(), quote: r.quote.toString(), totalLp: r.total.toString() },
  };
}

/** POST /v1/liquidity/add: one lp_add step of exactly the phone's two amounts, when they fit the pool now
 *  (`checkAddFits`) and the account holds the launch token (and a quote other than XLM, whose affordability createPlan
 *  checks with the fees). */
export async function liquidityAddPlan(user: string, input: LiquidityAddInput, ip: string | null = null): Promise<PlanView> {
  const pool = await launchPool(input.token);
  const r = await reservesOf(pool);
  checkAddFits(input.tokenAmount, input.quoteAmount, r);
  const amounts = { token: input.tokenAmount, quote: input.quoteAmount };
  const short: { contract: string; code: string; need: bigint; decimals: number }[] = [{ contract: pool.token, code: pool.symbol, need: amounts.token, decimals: 7 }];
  if (pool.quoteId !== "XLM") short.push({ contract: pool.quote, code: pool.quoteCode, need: amounts.quote, decimals: pool.quoteDecimals });
  for (const s of short) {
    const balance = await balanceOf(s.contract, user);
    if (balance < s.need) {
      throw new ApiError(409, "not_enough_balance", `Not enough ${s.code}. This adds ${fromStroops(s.need, s.decimals)} ${s.code}.`, {
        asset: s.contract,
        assetCode: s.code,
        need: s.need.toString(),
        balance: balance.toString(),
      });
    }
  }
  const spec = {
    kind: "lp_add",
    token: pool.token,
    quote: pool.quote,
    pair: pool.pair,
    symbol: pool.symbol,
    quoteCode: pool.quoteCode,
    tokenAmount: amounts.token.toString(),
    quoteAmount: amounts.quote.toString(),
  };
  return await createPlan(user, "lp_add", [{ label: `Add ${pool.symbol}/${pool.quoteCode} liquidity`, spec }], ip);
}

// ------------------------------------------------------------------------------------------------ removing

/** A removal as the phone priced it from its own read of the position and the pool: exactly `lp`, for at least these
 *  minimums. */
export interface LiquidityRemoveInput {
  token: string;
  lp: bigint;
  minToken: bigint;
  minQuote: bigint;
}

/** POST /v1/liquidity/remove: one lp_remove step of exactly the phone's LP and minimums, when the account still holds
 *  that LP and the pool still pays at least the minimums for it (`checkRemoval`). */
export async function liquidityRemovePlan(user: string, input: LiquidityRemoveInput, ip: string | null = null): Promise<PlanView> {
  const pool = await launchPool(input.token, true);
  const [r, held] = await Promise.all([reservesOf(pool), balanceOf(pool.pair, user)]);
  const { est, bps } = checkRemoval(input.lp, held, input.minToken, input.minQuote, r);
  const spec = {
    kind: "lp_remove",
    token: pool.token,
    quote: pool.quote,
    pair: pool.pair,
    symbol: pool.symbol,
    quoteCode: pool.quoteCode,
    lp: input.lp.toString(),
    bps,
    estToken: est.token.toString(),
    estQuote: est.quote.toString(),
    minToken: input.minToken.toString(),
    minQuote: input.minQuote.toString(),
  };
  return await createPlan(user, "lp_remove", [{ label: `Remove ${pool.symbol}/${pool.quoteCode} liquidity`, spec }], ip);
}

// ------------------------------------------------------------------------------------------------ builders

/** Whether a simulation failed on the router's or its library's InsufficientA/BAmount: the pool's ratio moved since
 *  the amounts were priced (an add's exact amounts no longer fit, or a removal pays less than its minimums). */
export function poolMoved(err: unknown): boolean {
  if (!(err instanceof ApiError) || err.code !== "simulation_failed") return false;
  const raw = String((err.detail as { raw?: unknown } | undefined)?.raw ?? "");
  return /Error\(Contract, #(405|406|505|506)\)/.test(raw);
}

const POOL_MOVED = "The pool's price moved since your review, so nothing was added. Review it again.";
const POOL_MOVED_REMOVE = "The pool's price moved past your minimums since your review, so nothing was built. Review it again.";

registerBuilder("lp_add", async (user, spec) => {
  const router = env.network.contracts.soroswapRouter;
  const [token, quote, pair] = [String(spec.token), String(spec.quote), String(spec.pair)];
  const [a, b] = [String(spec.tokenAmount), String(spec.quoteAmount)];
  const acct = await requireAccount(user);
  const deadline = BigInt(Math.floor(Date.now() / 1000) + DEADLINE_SECS);
  let tx;
  try {
    // Desired = minimum: exactly these amounts, or the router refuses.
    tx = await invoke(acct, router, "add_liquidity", [sv.addr(token), sv.addr(quote), sv.i128(a), sv.i128(b), sv.i128(a), sv.i128(b), sv.addr(user), sv.u64(deadline)]);
  } catch (err) {
    if (poolMoved(err)) throw new ApiError(409, "pool_moved", POOL_MOVED, { action: "add" });
    throw err;
  }
  const intent: Intent = {
    kind: "lp_add",
    summary: `Add ${spec.symbol}/${spec.quoteCode} liquidity`,
    spend: { [token]: a, [quote]: b },
    calls: [{ contract: router, fn: "add_liquidity" }],
    liquidity: { pair, token, quote, tokenAmount: a, quoteAmount: b },
    display: { symbol: String(spec.symbol), quoteCode: String(spec.quoteCode), venue: "Soroswap" },
  };
  return { tx, intent };
});

registerBuilder("lp_remove", async (user, spec) => {
  const router = env.network.contracts.soroswapRouter;
  const [token, quote, pair, lp] = [String(spec.token), String(spec.quote), String(spec.pair), String(spec.lp)];
  const [minToken, minQuote] = [String(spec.minToken), String(spec.minQuote)];
  const acct = await requireAccount(user);
  const deadline = BigInt(Math.floor(Date.now() / 1000) + DEADLINE_SECS);
  let tx;
  try {
    tx = await invoke(acct, router, "remove_liquidity", [sv.addr(token), sv.addr(quote), sv.i128(lp), sv.i128(minToken), sv.i128(minQuote), sv.addr(user), sv.u64(deadline)]);
  } catch (err) {
    // The pool moved past the minimums between the plan's check and this build (a restore step can come first).
    if (poolMoved(err)) throw new ApiError(409, "pool_moved", POOL_MOVED_REMOVE, { action: "remove" });
    throw err;
  }
  const intent: Intent = {
    kind: "lp_remove",
    summary: `Remove ${spec.symbol}/${spec.quoteCode} liquidity`,
    spend: { [pair]: lp },
    receive: { [token]: minToken, [quote]: minQuote },
    calls: [{ contract: router, fn: "remove_liquidity" }],
    liquidity: { pair, token, quote },
    display: {
      symbol: String(spec.symbol),
      quoteCode: String(spec.quoteCode),
      venue: "Soroswap",
      bps: Number(spec.bps),
      estToken: String(spec.estToken),
      estQuote: String(spec.estQuote),
    },
  };
  return { tx, intent };
});
