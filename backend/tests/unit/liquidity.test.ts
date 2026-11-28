// Launch liquidity's maths (docs/DESIGN-launch-liquidity.md §4.3, §4.4, §4.6), as Soroswap's router and pair round:
// the exact amounts an add takes for what the user typed on either side, the LP it mints, what a removal pays and its
// minimums, a position's fees earned (the lp-locker's √k measure) and the estimated yearly fee rate. The verifier's rules
// for the router's two calls are judged by the shared vectors (verify.test.ts and StellarCoreTests).
import { assert, assertEquals } from "jsr:@std/assert@1";
import { setTestEnv } from "../fixtures/routes/harness.ts";

setTestEnv();
const { addAmounts, feeAprBps, feesEarned, lessSlippage, lpMinted, POOL_FEE_BPS, quoteFor, removalAmounts, rootValue, shareBps } = await import(
  "../../supabase/functions/_shared/liquidity.ts"
);
const { isqrt } = await import("../../supabase/functions/_shared/launchpad_v2.ts");

/** About what a launch graduates: ~207M launch tokens against ~4,325 XLM (lp-locker's test pool), and its LP. */
const r0 = { token: 2_069_138_080_000_000n, quote: 43_245_550_000n, total: 0n };
r0.total = isqrt(r0.token * r0.quote); // the first deposit's LP, the 1,000 the pair keeps (MINIMUM_LIQUIDITY) included

/** The router's own quote (soroswap_library::quote): amount_a · reserve_b / reserve_a, rounded down. */
const routerQuote = (a: bigint, ra: bigint, rb: bigint) => (a * rb) / ra;

Deno.test("an add typed in the launch token takes exactly that and the router's quote for it", () => {
  const typed = 1_000_000_000_000n; // 100,000 tokens
  const a = addAmounts("token", typed, r0);
  assertEquals(a, { token: typed, quote: routerQuote(typed, r0.token, r0.quote) });
  assertEquals(quoteFor(typed, r0), a.quote);
});

Deno.test("an add typed in the quote takes the most tokens it buys and the router's quote for them, never more than typed", () => {
  for (const typed of [1n, 7n, 10_000_000n, 123_456_789n, 9_999_999_999n]) {
    const a = addAmounts("quote", typed, r0);
    assertEquals(a.token, (typed * r0.token) / r0.quote);
    // What the router computes for token_a = the launch token, so its signed transfer matches it.
    assertEquals(a.quote, routerQuote(a.token, r0.token, r0.quote));
    assert(a.quote <= typed, `${typed}: ${a.quote}`);
  }
});

Deno.test("an add mints the pair's min(a·T/r_a, b·T/r_b), and at the pool's ratio leaves no more than rounding behind", () => {
  const a = addAmounts("token", 5_000_000_000_000n, r0);
  const minted = lpMinted(a.token, a.quote, r0);
  assertEquals(minted, [(a.token * r0.total) / r0.token, (a.quote * r0.total) / r0.quote].reduce((x, y) => (x < y ? x : y)));
  // Taken straight back out, it pays what was added less rounding: the quote's (under one unit of the quote, worth
  // r_token / r_quote tokens) and the LP's (under one LP unit, worth r / T of each side).
  const after = { token: r0.token + a.token, quote: r0.quote + a.quote, total: r0.total + minted };
  const paid = removalAmounts(minted, after);
  const tokenDust = r0.token / r0.quote + r0.token / r0.total + 1n;
  assert(paid.token <= a.token && a.token - paid.token <= tokenDust, `${paid.token} of ${a.token} (dust ${tokenDust})`);
  assert(paid.quote <= a.quote && a.quote - paid.quote <= 1n, `${paid.quote} of ${a.quote}`);
  assertEquals(shareBps(minted, after.total), Number((minted * 10_000n) / after.total));
});

Deno.test("a removal pays floor(lp·r/T) of each side, and its minimums are those less the slippage", () => {
  const lp = 123_456_789n;
  const paid = removalAmounts(lp, r0);
  assertEquals(paid, { token: (lp * r0.token) / r0.total, quote: (lp * r0.quote) / r0.total });
  assertEquals(lessSlippage(10_000n, 100), 9_900n);
  assertEquals(lessSlippage(99n, 100), 98n);
  assertEquals(lessSlippage(1n, 1_000), 0n);
  assertEquals(removalAmounts(5n, { token: 1n, quote: 1n, total: 0n }), { token: 0n, quote: 0n });
});

Deno.test("fees earned are the √k growth of a position since its basis, in each token at today's reserves", () => {
  const lp = r0.total / 4n;
  const basis = rootValue(lp, r0);
  assertEquals(feesEarned(lp, basis, r0), { token: 0n, quote: 0n });
  // Swaps leave 0.3% of their input in the reserves: √k grows, the LP supply doesn't.
  const traded = { token: r0.token + r0.token / 1_000n, quote: r0.quote + r0.quote / 1_000n, total: r0.total };
  const fees = feesEarned(lp, basis, traded);
  assert(fees.token > 0n && fees.quote > 0n);
  // A quarter of the pool earned about a quarter of the 0.1% added to each side.
  const share = (x: bigint, whole: bigint) => Number(x) / Number(whole);
  assert(Math.abs(share(fees.quote, r0.quote / 1_000n) - 0.25) < 0.001, `${fees.quote}`);
  // A position worth less than its basis earned nothing (never negative).
  assertEquals(feesEarned(lp, basis * 2n, traded), { token: 0n, quote: 0n });
});

Deno.test("the yearly fee rate is fee × the day's volume × 365 / the pool's value in the quote", () => {
  assertEquals(POOL_FEE_BPS, 30);
  // A day's volume equal to the pool's quote side: 0.3% × 365 / 2 = 54.75% a year.
  assertEquals(feeAprBps(r0.quote, r0), 5_475);
  assertEquals(feeAprBps(0n, r0), 0);
  assertEquals(feeAprBps(1n, { token: 0n, quote: 0n, total: 0n }), 0);
});
