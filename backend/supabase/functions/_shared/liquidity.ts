// Launch liquidity (docs/DESIGN-launch-liquidity.md §4): anyone may add to a graduated launch's Soroswap pair and take
// their own liquidity back out, through Soroswap's router. No DyorHQ contract sits in between and DyorHQ takes no share:
// the user's LP earns the pool's whole fee on its share, as the locked LP does on its own.
//
// - An add takes exactly the amounts the review shows or nothing: its desired amounts are its minimums, and the
//   transfers the user signs carry the amounts the router computes from the reserves when it runs. A pool that trades
//   between the review and the build makes the simulation refuse (pool_moved); one that trades after the signature makes
//   the network refuse it, and nothing moves either way.
// - A removal signs only the LP it sends, so it goes through at any price above its minimums (the swap's slippage).
import type { LaunchLiquidity, LiquidityPosition, LiquidityPositions, LiquidityQuote, PlanView } from "./contract.ts";
import { sql } from "./db.ts";
import { env } from "./env.ts";
import { ApiError, bad } from "./http.ts";
import { isqrt, launchRecordV2, launchStatusV2, lockedPositionOf } from "./launchpad_v2.ts";
import { assetById } from "./networks.ts";
import { createPlan, registerBuilder } from "./plans.ts";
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
 *  them (lite.lp_positions), each valued live: its LP read from the pair, what it would withdraw now, and while the basis
 *  is known and the indexer has caught up with the LP, its fees earned and its value against holding what it deposited.
 *  With `token`, that launch's pool alone, read live even before the indexer has seen the account's LP. */
export async function liquidityPositions(address: string, token: string | null = null): Promise<LiquidityPositions> {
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
  if (token !== null && pools.length === 0) {
    const pool = await launchPool(token, true).catch((err) => {
      if (err instanceof ApiError && err.code === "liquidity_closed") return null;
      throw err;
    });
    if (pool) pools.push({ token, quote: pool.quote, pair: pool.pair, symbol: pool.symbol });
  }
  const positions = await Promise.all(pools.map(async (p): Promise<LiquidityPosition | null> => {
    const pool = { token: p.token, quote: p.quote, pair: p.pair } as LaunchPool;
    const [r, lp] = await Promise.all([reservesOf(pool), balanceOf(p.pair, address)]);
    if (lp <= 0n) return null;
    const row = known.get(p.token);
    const indexedLp = row ? BigInt(String(row.lp).split(".")[0]) : null;
    const pending = indexedLp !== lp;
    const basisKnown = row ? row.basis_known === true : false;
    const now = removalAmounts(lp, r);
    let feesEarnedOut: LiquidityPosition["feesEarned"] = null;
    let vsHold: string | null = null;
    if (row && basisKnown && !pending) {
      const fees = feesEarned(lp, BigInt(String(row.principal).split(".")[0]), r);
      feesEarnedOut = { token: fees.token.toString(), quote: fees.quote.toString() };
      const inQuote = (t: bigint, q: bigint) => q + (r.token === 0n ? 0n : (t * r.quote) / r.token);
      const held = inQuote(BigInt(String(row.dt).split(".")[0]), BigInt(String(row.dq).split(".")[0]));
      vsHold = (inQuote(now.token, now.quote) - held).toString();
    }
    return {
      token: p.token,
      symbol: p.symbol,
      quote: assetById(env.network, p.quote)?.id ?? p.quote,
      pair: p.pair,
      lp: lp.toString(),
      shareBps: shareBps(lp, r.total),
      tokenAmount: now.token.toString(),
      quoteAmount: now.quote.toString(),
      feesEarned: feesEarnedOut,
      vsHoldQuote: vsHold,
      basisKnown,
      pending,
    };
  }));
  return { positions: positions.filter((p): p is LiquidityPosition => p !== null) };
}

// ------------------------------------------------------------------------------------------------ adding

export interface LiquidityAddInput {
  token: string;
  side: "token" | "quote";
  amount: bigint;
}


/** The exact amounts an add of `input` takes now, the LP it mints and the share it leaves the account with; refused
 *  when either side rounds to nothing, or the account lacks the launch token (or a quote other than XLM, whose
 *  affordability createPlan checks with the fees). */
async function priced(user: string, input: LiquidityAddInput): Promise<{ pool: LaunchPool; q: LiquidityQuote; amounts: { token: bigint; quote: bigint } }> {
  const pool = await launchPool(input.token);
  const [r, held] = await Promise.all([reservesOf(pool), balanceOf(pool.pair, user)]);
  const amounts = addAmounts(input.side, input.amount, r);
  if (amounts.token <= 0n || amounts.quote <= 0n) {
    throw new ApiError(422, "amount_too_small", "That's too little to add: the pool's ratio leaves nothing on one side.");
  }
  const minted = lpMinted(amounts.token, amounts.quote, r);
  const q: LiquidityQuote = {
    token: pool.token,
    quote: pool.quoteId,
    pair: pool.pair,
    tokenAmount: amounts.token.toString(),
    quoteAmount: amounts.quote.toString(),
    lpEstimate: minted.toString(),
    shareAfterBps: shareBps(held + minted, r.total + minted),
    reserves: { token: r.token.toString(), quote: r.quote.toString(), totalLp: r.total.toString() },
  };
  return { pool, q, amounts };
}

/** POST /v1/liquidity/quote: what an add of `input` takes and gives, read now. Nothing is kept: the plan reads again. */
export async function liquidityQuote(user: string, input: LiquidityAddInput): Promise<LiquidityQuote> {
  return (await priced(user, input)).q;
}

/** POST /v1/liquidity/add: one lp_add step of the exact amounts priced now. */
export async function liquidityAddPlan(user: string, input: LiquidityAddInput, ip: string | null = null): Promise<PlanView> {
  const { pool, amounts } = await priced(user, input);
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

export interface LiquidityRemoveInput {
  token: string;
  /** How much of the account's LP, in basis points: 10,000 removes all of it. */
  bps: number;
  slippageBps: number;
}

/** POST /v1/liquidity/remove: one lp_remove step of `bps` of the account's LP, at its estimate less the slippage. */
export async function liquidityRemovePlan(user: string, input: LiquidityRemoveInput, ip: string | null = null): Promise<PlanView> {
  if (!Number.isInteger(input.bps) || input.bps < 1 || input.bps > 10_000) throw bad("bad_bps", "bps is a whole number from 1 to 10000.");
  if (!Number.isInteger(input.slippageBps) || input.slippageBps < 1 || input.slippageBps > 1_000) {
    throw bad("bad_slippage", "slippageBps is a whole number from 1 to 1000.");
  }
  const pool = await launchPool(input.token, true);
  const [r, held] = await Promise.all([reservesOf(pool), balanceOf(pool.pair, user)]);
  const lp = BigInt(input.bps) === ALL ? held : (held * BigInt(input.bps)) / ALL;
  if (lp <= 0n) throw new ApiError(422, "nothing_to_remove", "This account has no liquidity in this pool.");
  const est = removalAmounts(lp, r);
  const min = { token: lessSlippage(est.token, input.slippageBps), quote: lessSlippage(est.quote, input.slippageBps) };
  if (min.token <= 0n || min.quote <= 0n) throw new ApiError(422, "amount_too_small", "That's too little to remove: one side would pay nothing.");
  const spec = {
    kind: "lp_remove",
    token: pool.token,
    quote: pool.quote,
    pair: pool.pair,
    symbol: pool.symbol,
    quoteCode: pool.quoteCode,
    lp: lp.toString(),
    bps: input.bps,
    estToken: est.token.toString(),
    estQuote: est.quote.toString(),
    minToken: min.token.toString(),
    minQuote: min.quote.toString(),
  };
  return await createPlan(user, "lp_remove", [{ label: `Remove ${pool.symbol}/${pool.quoteCode} liquidity`, spec }], ip);
}

// ------------------------------------------------------------------------------------------------ builders

/** Whether a simulation failed on the router's or its library's InsufficientA/BAmount: the pool's ratio moved since
 *  the amounts were priced. */
function poolMoved(err: unknown): boolean {
  if (!(err instanceof ApiError) || err.code !== "simulation_failed") return false;
  const raw = String((err.detail as { raw?: unknown } | undefined)?.raw ?? "");
  return /Error\(Contract, #(405|406|505|506)\)/.test(raw);
}

const POOL_MOVED = "The pool's price moved since your review, so nothing was added. Review it again.";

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
    if (poolMoved(err)) throw new ApiError(409, "pool_moved", POOL_MOVED);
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
  const tx = await invoke(acct, router, "remove_liquidity", [sv.addr(token), sv.addr(quote), sv.i128(lp), sv.i128(minToken), sv.i128(minQuote), sv.addr(user), sv.u64(deadline)]);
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
