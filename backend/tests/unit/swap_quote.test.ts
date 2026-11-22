// A swap quote offers only routes both verifiers sign (docs/DESIGN-stellar-parity.md §5.2, §6.8): a Soroswap path or an
// Aquarius chain runs the code of every token it goes through, so verify.ts (routeListed) and the phone's TxVerifier
// refuse a route through a token off the allowlist, apart from the one sold and the one bought. quote() drops such a
// route, so the best it offers is one /swap/build can build, and a route that stays on listed tokens stays offered.
// Swap asks the Stellar DEX, Soroswap and Aquarius at once, and the best is the route that brings the most, whichever
// venue it is; a venue that doesn't answer within its wait is left out. Each route's price impact is read along that
// route's own path or chain, never another one, and every call a quote makes goes out in one round. An Aquarius answer
// counts only with a whole amount and a chain from the token sold to the token bought, its path read from the chain.
import { Address, Asset, Keypair, nativeToScVal, SorobanDataBuilder, Transaction, TransactionBuilder, xdr } from "@stellar/stellar-sdk";
import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { fakeSql, setTestEnv, USER, XLM_SAC } from "../fixtures/routes/harness.ts";

setTestEnv();
const { replaceSql } = await import("../../supabase/functions/_shared/db.ts");
const { quote, buildSwap, isBuy, SWAP_VENUES, VENUE_WAIT, IMPACT_BLOCK_BPS } = await import("../../supabase/functions/_shared/swap.ts");
const { forgetReferencePrices } = await import("../../supabase/functions/_shared/refprices.ts");
type Venue = import("../../supabase/functions/_shared/swap.ts").Venue;
const { ApiError } = await import("../../supabase/functions/_shared/http.ts");
const { TESTNET } = await import("../../supabase/functions/_shared/networks.ts");

const PASS = TESTNET.passphrase;
const ONE = 10_000_000n;
/** Every venue: what Swap asks. */
const ALL: Venue[] = ["sdex", "soroswap", "aquarius"];
const USDC = TESTNET.assets.find((a) => a.id === "USDC")!;
/** Blend's testnet USDC: listed, so a chain through it is one both verifiers would sign. */
const BUSDC = TESTNET.assets.find((a) => a.id === "BUSDC")!.contract;
/** Tokens off the allowlist that testnet's Aquarius routes XLM → USDC through (AQUA, and its issuer's own USDC and USDT). */
const AQUA_ISSUER = Keypair.fromRawEd25519Seed(new Uint8Array(32).fill(21) as any).publicKey();
const AQUA = new Asset("AQUA", AQUA_ISSUER).contractId(PASS);
const OTHER_USDC = new Asset("USDC", AQUA_ISSUER).contractId(PASS);
const USDT = new Asset("USDT", AQUA_ISSUER).contractId(PASS);
const POOL_HASH = Buffer.alloc(32, 5);

/** What each venue brings for 1 XLM, in USDC base units. */
const rates = { sdex: 1_700_000n, soroswap: 1_800_000n, aquarius: 3_000_000n };
/** Set to a depth in XLM base units to give a venue a pool's curve: `amount × rate × depth / (depth + amount)`, so a
 *  bigger trade gets a worse rate. Null: the same rate at any size. */
const depths: { sdex: bigint | null; soroswap: bigint | null } = { sdex: null, soroswap: null };
/** A second Stellar DEX path, through EURC, that Horizon finds besides the direct one: its rate and depth, and the least
 *  it finds it for (in XLM base units; 0: any amount). */
let sdexViaEurc: { rate: bigint; depth: bigint; from?: bigint } | null = null;
const EURC_ISSUER = Keypair.fromRawEd25519Seed(new Uint8Array(32).fill(22) as any).publicKey();

function along(amount: bigint, rate: bigint, depth: bigint | null): bigint {
  return depth === null ? (amount * rate) / ONE : (amount * rate * depth) / (ONE * (depth + amount));
}

const asUnits = (out: bigint) => `${out / ONE}.${(out % ONE).toString().padStart(7, "0")}`;
/** The chain Aquarius's find-path answers with, hop by hop: the pool's tokens and the token out. */
let aquariusChain: { tokens: string[]; out: string }[] = [];
/** Set to answer find-path with this chain instead (one the router couldn't read). */
let aquariusChainXdr: string | null = null;
/** Set to answer amounts below `below` with another chain, at another rate, as testnet's find-path answers a small XLM →
 *  USDC trade through AQUA and USDT while a big one goes through the direct pool. */
let aquariusSmall: { below: bigint; chain: { tokens: string[]; out: string }[]; rate: bigint } | null = null;
/** The amounts find-path was asked for. */
const findPathAsked: bigint[] = [];
/** Set to make find-path fail, as an API that is down does. */
let aquariusDown = false;
/** Fields find-path's answer gets instead of its own: another `amount`, other `tokens_addresses`. */
let aquariusAnswer: Record<string, unknown> | null = null;
/** Set to hold the Stellar DEX's path search, or Soroswap's simulations, until the test lets them go, as a Horizon or
 *  an RPC that keeps a request open does. */
const hung = { horizon: false, soroban: false };
const letGo: (() => void)[] = [];
function hang(): Promise<Response> {
  return new Promise((resolve) => letGo.push(() => resolve(new Response("let go", { status: 503 }))));
}
/** Set to answer each venue call this many ms late, and count how many of each are out at once. */
let late = 0;
const out: Record<string, number> = {};
const peak: Record<string, number> = {};
async function answerLate<T>(call: string, answer: () => T | Promise<T>): Promise<T> {
  out[call] = (out[call] ?? 0) + 1;
  peak[call] = Math.max(peak[call] ?? 0, out[call]);
  try {
    if (late > 0) await new Promise((r) => setTimeout(r, late));
    return await answer();
  } finally {
    out[call]--;
  }
}

const addr = (c: string) => Address.fromString(c).toScVal();

function chainXdr(chain = aquariusChain): string {
  const hops = chain.map((h) => xdr.ScVal.scvVec([xdr.ScVal.scvVec(h.tokens.map(addr)), xdr.ScVal.scvBytes(POOL_HASH), addr(h.out)]));
  return xdr.ScVal.scvVec(hops).toXDR("base64");
}

/** Soroswap's router_get_amounts_out: the direct XLM–USDC pair only. */
function simulate(params: { transaction: string }) {
  const tx = TransactionBuilder.fromXDR(params.transaction, PASS) as Transaction;
  const call = (tx.operations[0] as any).func.invokeContract() as xdr.InvokeContractArgs;
  const [amount, path] = call.args();
  const hops = (path.vec() ?? []).map((v) => Address.fromScAddress(v.address()).toString());
  const amountIn = BigInt(amount.i128().lo().toString());
  if (call.functionName().toString() !== "router_get_amounts_out" || hops.join() !== [XLM_SAC, USDC.contract].join()) {
    return { latestLedger: 1, error: "HostError: Error(Contract, #2)" };
  }
  const amounts = nativeToScVal([amountIn, along(amountIn, rates.soroswap, depths.soroswap)], { type: ["i128", "i128"] });
  const transactionData = new SorobanDataBuilder().setResources(1_000_000, 1_000, 1_000).setResourceFee(1_000).build().toXDR("base64");
  return { latestLedger: 1, minResourceFee: "1000", transactionData, results: [{ auth: [], xdr: amounts.toXDR("base64") }], events: [] };
}

globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
  const req = input instanceof Request ? input : new Request(String(input), init);
  const url = new URL(req.url);
  if (url.host === "horizon-testnet.stellar.org" && url.pathname === `/accounts/${USER.publicKey()}`) {
    return Response.json({
      id: USER.publicKey(),
      account_id: USER.publicKey(),
      sequence: "22096910953218048",
      subentry_count: 1,
      num_sponsoring: 0,
      num_sponsored: 0,
      signers: [],
      balances: [
        { balance: "0.0000000", limit: "922337203685.4775807", selling_liabilities: "0", asset_type: "credit_alphanum4", asset_code: "USDC", asset_issuer: USDC.classic!.split(":")[1] },
        { balance: "10000.0000000", selling_liabilities: "0.0000000", asset_type: "native" },
      ],
    });
  }
  if (url.host === "horizon-testnet.stellar.org" && url.pathname === "/ledgers") {
    return Response.json({ _embedded: { records: [{ base_reserve_in_stroops: 5_000_000, base_fee_in_stroops: 100 }] }, _links: {} });
  }
  if (url.host === "horizon-testnet.stellar.org" && url.pathname === "/paths/strict-send") {
    if (hung.horizon) return hang();
    return answerLate("strict-send", () => strictSend(url));
  }
  if (url.host === "soroban-testnet.stellar.org") {
    const body = await req.json();
    if (body.method !== "simulateTransaction") return Response.json({ jsonrpc: "2.0", id: body.id, result: null });
    if (hung.soroban) return hang();
    return answerLate("simulate", () => Response.json({ jsonrpc: "2.0", id: body.id, result: simulate(body.params) }));
  }
  if (url.host === "amm-api-testnet.aqua.network" && url.pathname.endsWith("/find-path/")) {
    const body = await req.json();
    findPathAsked.push(BigInt(body.amount));
    return answerLate("find-path", () => findPath(BigInt(body.amount)));
  }
  return new Response("offline", { status: 503 });
}) as typeof fetch;

/** Horizon's /paths/strict-send: the direct path, and the one through EURC when set. */
function strictSend(url: URL): Response {
  const amount = BigInt(Math.round(Number(url.searchParams.get("source_amount")) * 1e7));
  const [code, issuer] = USDC.classic!.split(":");
  const record = (out: bigint, path: unknown[]) => ({
    source_asset_type: "native",
    source_amount: url.searchParams.get("source_amount"),
    destination_asset_type: "credit_alphanum4",
    destination_asset_code: code,
    destination_asset_issuer: issuer,
    destination_amount: asUnits(out),
    path,
  });
  const records = [record(along(amount, rates.sdex, depths.sdex), [])];
  if (sdexViaEurc && amount >= (sdexViaEurc.from ?? 0n)) {
    const eurc = { asset_type: "credit_alphanum4", asset_code: "EURC", asset_issuer: EURC_ISSUER };
    records.push(record(along(amount, sdexViaEurc.rate, sdexViaEurc.depth), [eurc]));
  }
  return Response.json({ _links: {}, _embedded: { records } });
}

/** Aquarius's find-path, as its API answers: the amount a JSON number. */
function findPath(asked: bigint): Response {
  if (aquariusDown) return new Response("unavailable", { status: 503 });
  const small = aquariusSmall && asked < aquariusSmall.below ? aquariusSmall : null;
  const chain = small?.chain ?? aquariusChain;
  const amount = (asked * (small?.rate ?? rates.aquarius)) / ONE;
  const tokens = [chain[0].tokens[0], ...chain.map((h) => h.out)];
  return Response.json({
    success: true,
    swap_chain_xdr: aquariusChainXdr ?? chainXdr(chain),
    tokens_addresses: tokens,
    amount: Number(amount),
    amount_with_fee: Number(amount),
    ...aquariusAnswer,
  });
}

/** What quote() stored, by the route it put first. */
const stored: { request: Record<string, unknown>; best: { venue: string }; alternatives: { venue: string }[] }[] = [];
/** The reference prices the database holds (XLM and USDC in USD); none: unknown. */
let refUsd: { XLM?: number; USDC?: number } = {};
replaceSql(fakeSql((q, ps) => {
  if (q.startsWith("insert into lite.swap_quotes")) {
    stored.push({ request: ps[1] as Record<string, unknown>, best: ps[2] as { venue: string }, alternatives: ps[3] as { venue: string }[] });
    return [{ id: "2a4e1f53-4f7a-4f0c-9d1e-6b0b7d9e7c11", expires_at: new Date(Date.now() + 60_000) }];
  }
  if (q.startsWith("select ref, usd, source")) {
    return Object.entries(refUsd).map(([ref, usd]) => ({ ref, usd: String(usd), source: "kraken", market: "XLMUSD", change_24h: null, volume_24h_usd: null, quoted_at: new Date().toISOString() }));
  }
  if (q.startsWith("select request, best, alternatives, expires_at from lite.swap_quotes")) {
    const last = stored.at(-1)!;
    return [{ request: last.request, best: last.best, alternatives: last.alternatives, expires_at: new Date(Date.now() + 60_000) }];
  }
  throw new Error(`unexpected query: ${q}`);
}));

Deno.test("a route through a token off the allowlist is never quoted, however much it brings", async () => {
  // As testnet's Aquarius answers XLM → USDC: XLM → AQUA → its issuer's USDC → USDT → Circle's USDC.
  aquariusChain = [
    { tokens: [XLM_SAC, AQUA], out: AQUA },
    { tokens: [AQUA, OTHER_USDC], out: OTHER_USDC },
    { tokens: [OTHER_USDC, USDT], out: USDT },
    { tokens: [USDT, USDC.contract], out: USDC.contract },
  ];
  const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100, ALL);
  assertEquals(q.routes!.map((r) => r.venue), ["soroswap", "sdex"], "Aquarius's route goes through AQUA and USDT");
  assertEquals([q.best.venue, q.routes![0].best, q.best.amountOut], ["soroswap", true, (50n * rates.soroswap).toString()]);
  assertEquals(q.alternatives.map((r) => r.venue), ["sdex"]);
  assertEquals(stored.at(-1)!.best.venue, "soroswap", "the quote /swap/build redeems has no Aquarius route either");
  assertEquals(stored.at(-1)!.alternatives.map((r) => r.venue), ["sdex"]);
});

Deno.test("an Aquarius chain on listed tokens only stays quoted, and is the best when it brings the most", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100, ALL);
  assertEquals(q.routes!.map((r) => r.venue), ["aquarius", "soroswap", "sdex"]);
  assertEquals([q.best.venue, q.best.amountOut], ["aquarius", (50n * rates.aquarius).toString()]);
});

Deno.test("an Aquarius chain that can't be read is never quoted", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  // A hop that is not (tokens, pool, token out).
  aquariusChainXdr = xdr.ScVal.scvVec([xdr.ScVal.scvVec([addr(USDC.contract)])]).toXDR("base64");
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100, ALL);
    assertEquals(q.routes!.map((r) => r.venue), ["soroswap", "sdex"]);
  } finally {
    aquariusChainXdr = null;
  }
});

Deno.test("with no route left to sign, the quote says there is none", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, AQUA], out: AQUA }, { tokens: [AQUA, USDC.contract], out: USDC.contract }];
  const before = { ...rates };
  rates.sdex = 0n;
  rates.soroswap = 0n;
  try {
    const e = await assertRejects(() => quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100, ALL), ApiError);
    assertEquals([e.status, e.code], [404, "no_route"]);
  } finally {
    Object.assign(rates, before);
  }
});

/** Monad's price impact (V3Router): 10,000 less the rate for `amountIn` against the rate for a thousandth of it, in
 *  basis points. */
function impactOf(out: bigint, smallOut: bigint, amountIn: bigint): number {
  const small = amountIn / 1_000n;
  return Math.max(0, 10_000 - Number((out * small * 10_000n) / (smallOut * amountIn)));
}

Deno.test("each venue's price impact is its rate for the amount against its own rate for a thousandth of it", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  const amountIn = 50n * ONE;
  // The Stellar DEX's book and Soroswap's pool as 1,000 and 500 XLM deep curves; Aquarius at one rate for any size.
  depths.sdex = 1_000n * ONE;
  depths.soroswap = 500n * ONE;
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", amountIn, 100, ALL);
    const impact = Object.fromEntries(q.routes!.map((r) => [r.venue, r.priceImpactBps]));
    const expect = (rate: bigint, depth: bigint) => impactOf(along(amountIn, rate, depth), along(amountIn / 1_000n, rate, depth), amountIn);
    assertEquals(impact.sdex, expect(rates.sdex, depths.sdex));
    assertEquals(impact.soroswap, expect(rates.soroswap, depths.soroswap));
    assertEquals(impact.aquarius, 0, "the same rate at any size moves no price");
    // 50 XLM against 1,000 XLM of depth costs about 4.8%, against 500 XLM about 9.1%: what the rows show.
    assertEquals([impact.sdex! > 470 && impact.sdex! < 480, impact.soroswap! > 900 && impact.soroswap! < 915], [true, true]);
  } finally {
    depths.sdex = null;
    depths.soroswap = null;
  }
});

Deno.test("the Stellar DEX's impact is read along the path it quotes, not a better one for the small trade", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, AQUA], out: AQUA }, { tokens: [AQUA, USDC.contract], out: USDC.contract }];
  const amountIn = 50n * ONE;
  // Direct: 1.7 at 1,000 XLM of depth. Through EURC: a better rate on a book so thin that 50 XLM gets less.
  depths.sdex = 1_000n * ONE;
  sdexViaEurc = { rate: 2_500_000n, depth: 20n * ONE };
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", amountIn, 100);
    const sdex = q.routes!.find((r) => r.venue === "sdex")!;
    assertEquals(sdex.path, ["native", USDC.classic!], "50 XLM brings the most directly");
    const direct = impactOf(along(amountIn, rates.sdex, depths.sdex), along(amountIn / 1_000n, rates.sdex, depths.sdex), amountIn);
    assertEquals(sdex.priceImpactBps, direct);
  } finally {
    depths.sdex = null;
    sdexViaEurc = null;
  }
});

Deno.test("an amount whose thousandth rounds to nothing has no price impact", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  const q = await quote(USER.publicKey(), "XLM", "USDC", 999n, 100, ALL);
  assertEquals(q.routes!.map((r) => r.priceImpactBps), q.routes!.map(() => null));
});

Deno.test("Swap asks the Stellar DEX, Soroswap and Aquarius at once, and the best wins whichever venue it is", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  assertEquals([...SWAP_VENUES], ["sdex", "soroswap", "aquarius"]);
  const before = { ...rates };
  try {
    for (const [winner, set] of [["aquarius", { sdex: 1_700_000n, soroswap: 1_800_000n, aquarius: 3_000_000n }],
      ["soroswap", { sdex: 1_700_000n, soroswap: 3_100_000n, aquarius: 3_000_000n }],
      ["sdex", { sdex: 3_200_000n, soroswap: 3_100_000n, aquarius: 3_000_000n }]] as const) {
      Object.assign(rates, set);
      findPathAsked.length = 0;
      const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
      assertEquals(q.best.venue, winner, `${winner} brings the most`);
      assertEquals(q.routes![0].venue, winner, "sent first");
      assertEquals(q.routes!.map((r) => r.best), [true, false, false]);
      assertEquals(new Set(q.routes!.map((r) => r.venue)), new Set(ALL), "every venue's route is kept");
      assertEquals(stored.at(-1)!.best.venue, winner, "the quote /swap/build redeems puts it first too");
      assertEquals(findPathAsked.length > 0, true, "find-path was asked");
    }
  } finally {
    Object.assign(rates, before);
  }
});

Deno.test("a venue that doesn't answer is left out, and the others still quote", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  aquariusDown = true;
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    assertEquals(q.routes!.map((r) => r.venue), ["soroswap", "sdex"], "Aquarius's API is down");
    assertEquals(q.best.venue, "soroswap");
  } finally {
    aquariusDown = false;
  }
  const before = { ...rates };
  rates.soroswap = 0n;
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    assertEquals(q.routes!.map((r) => r.venue), ["aquarius", "sdex"], "Soroswap brings nothing");
  } finally {
    Object.assign(rates, before);
  }
});

Deno.test("Aquarius's impact is read along its own chain: another chain for the small trade gives none", async () => {
  // Owner bug 8, as testnet answered it: 5,000 XLM goes through the direct XLM/USDC pool, while find-path answers 5 XLM
  // through AQUA and USDT at a far better rate for that size, and that other chain read as an impact of 64%.
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  const amountIn = 5_000n * ONE;
  aquariusSmall = {
    below: amountIn,
    chain: [{ tokens: [XLM_SAC, AQUA], out: AQUA }, { tokens: [AQUA, USDT], out: USDT }, { tokens: [USDT, USDC.contract], out: USDC.contract }],
    rate: rates.aquarius * 3n,
  };
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", amountIn, 100, ALL);
    const aquarius = q.routes!.find((r) => r.venue === "aquarius")!;
    assertEquals(aquarius.path, [XLM_SAC, USDC.contract], "the route is the direct pool's");
    assertEquals(aquarius.priceImpactBps, null, "no impact from another chain's rate");
    // The same chain for the small trade: its impact, which a pool at one rate for any size puts at nothing.
    aquariusSmall = null;
    const same = await quote(USER.publicKey(), "XLM", "USDC", amountIn, 100, ALL);
    assertEquals(same.routes!.find((r) => r.venue === "aquarius")!.priceImpactBps, 0);
  } finally {
    aquariusSmall = null;
  }
});

Deno.test("the Stellar DEX's impact is none when Horizon no longer finds its path for the small trade", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  const amountIn = 50n * ONE;
  // Through EURC at a better rate than direct, on a deep book, but Horizon lists it only from 1 XLM: the small trade
  // (0.05 XLM) finds only the direct path, whose rate says nothing about the EURC one.
  sdexViaEurc = { rate: 2_500_000n, depth: 1_000_000n * ONE, from: ONE };
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", amountIn, 100);
    const sdex = q.routes!.find((r) => r.venue === "sdex")!;
    assertEquals(sdex.path.length, 3, "50 XLM brings the most through EURC");
    assertEquals(sdex.priceImpactBps, null);
  } finally {
    sdexViaEurc = null;
  }
});

/** `call`'s answer, or an error once `ms` have passed without one. */
async function answersWithin<T>(ms: number, call: Promise<T>): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const never = new Promise<T>((_, no) => (timer = setTimeout(() => no(new Error(`no answer in ${ms} ms`)), ms)));
  try {
    return await Promise.race([call, never]);
  } finally {
    clearTimeout(timer);
  }
}

Deno.test("a venue that keeps its request open is left out after its wait, and the others still quote", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  const wait = VENUE_WAIT.ms;
  VENUE_WAIT.ms = 400;
  try {
    for (const [stuck, left] of [["horizon", ["aquarius", "soroswap"]], ["soroban", ["aquarius", "sdex"]]] as const) {
      hung[stuck] = true;
      const started = Date.now();
      const q = await answersWithin(3_000, quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100));
      const took = Date.now() - started;
      hung[stuck] = false;
      assertEquals(q.routes!.map((r) => r.venue), [...left], `${stuck} never answers`);
      // The quote waits for the venue that doesn't answer once, VENUE_WAIT, then answers with the others.
      assertEquals(took >= 400 && took < 750, true, `the quote took ${took} ms`);
    }
  } finally {
    VENUE_WAIT.ms = wait;
    hung.horizon = hung.soroban = false;
    for (const go of letGo.splice(0)) go();
    await new Promise((r) => setTimeout(r, 50));
  }
});

Deno.test("every call a quote makes goes out in one round: each venue's amount and its thousandth at once", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  depths.sdex = 1_000n * ONE;
  late = 100;
  for (const k of Object.keys(peak)) delete peak[k];
  findPathAsked.length = 0;
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    assertEquals(findPathAsked, [50n * ONE, 50n * ONE / 1_000n], "find-path asked for the amount and its thousandth");
    assertEquals(peak, { "strict-send": 2, simulate: 2, "find-path": 2 }, "both calls of each venue out together");
    assertEquals(q.routes!.every((r) => r.priceImpactBps !== null), true, "each route still has its impact");
  } finally {
    late = 0;
    depths.sdex = null;
  }
});

Deno.test("an Aquarius answer whose amount isn't a whole number leaves Aquarius out, and the quote still answers", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  try {
    for (const amount of [undefined, 1.5, -3, 2 ** 60, "1e+21", "150000000.0", " 150000000", null, {}]) {
      aquariusAnswer = { amount };
      const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
      assertEquals(q.routes!.map((r) => r.venue), ["soroswap", "sdex"], `amount ${JSON.stringify(amount)}`);
    }
    // Digits as a string count, as a safe JSON number does.
    aquariusAnswer = { amount: (50n * rates.aquarius).toString() };
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    assertEquals([q.best.venue, q.best.amountOut], ["aquarius", (50n * rates.aquarius).toString()]);
  } finally {
    aquariusAnswer = null;
  }
});

Deno.test("an Aquarius chain counts only from the token sold to the token bought, and its path is read from the chain", async () => {
  try {
    // Every token listed, so only the way the chain goes leaves it out: ending on another token, starting from one.
    for (const chain of [
      [{ tokens: [XLM_SAC, BUSDC], out: BUSDC }],
      [{ tokens: [BUSDC, USDC.contract], out: USDC.contract }],
      [{ tokens: [XLM_SAC, BUSDC], out: BUSDC }, { tokens: [XLM_SAC, USDC.contract], out: USDC.contract }],
      [{ tokens: [XLM_SAC, BUSDC], out: USDC.contract }],
    ]) {
      aquariusChain = chain;
      const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100, ALL);
      assertEquals(q.routes!.map((r) => r.venue), ["soroswap", "sdex"], JSON.stringify(chain));
    }
    // Through BUSDC to USDC: kept, its path the chain's whatever tokens_addresses says.
    aquariusChain = [{ tokens: [XLM_SAC, BUSDC], out: BUSDC }, { tokens: [BUSDC, USDC.contract], out: USDC.contract }];
    aquariusAnswer = { tokens_addresses: [XLM_SAC, AQUA, USDC.contract] };
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100, ALL);
    assertEquals(q.routes![0].venue, "aquarius");
    assertEquals(q.routes![0].path, [XLM_SAC, BUSDC, USDC.contract]);
  } finally {
    aquariusAnswer = null;
  }
});

Deno.test("each route says what it sells and brings in dollars, and its total loss; an unknown price leaves them null", async () => {
  aquariusChain = [{ tokens: [XLM_SAC, USDC.contract], out: USDC.contract }];
  refUsd = { XLM: 0.12, USDC: 1 };
  forgetReferencePrices();
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    for (const r of q.routes!) {
      assertEquals(r.valueInUsd, 6, `${r.venue}: 50 XLM at $0.12`);
      const out = Math.round((Number(r.amountOut) / 1e7) * 100) / 100;
      assertEquals(r.valueOutUsd, out, `${r.venue}: what it brings, at $1 a USDC`);
      assertEquals(r.totalLossBps, Math.round((1 - out / 6) * 10_000), r.venue);
    }
    // 50 XLM → 15 USDC through Aquarius at mainnet prices is a gain: a negative loss.
    assertEquals(q.routes![0].totalLossBps! < 0, true);
    refUsd = {};
    forgetReferencePrices();
    const unknown = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    assertEquals(unknown.routes!.map((r) => [r.valueInUsd, r.valueOutUsd, r.totalLossBps]), unknown.routes!.map(() => [null, null, null]));
  } finally {
    refUsd = {};
    forgetReferencePrices();
  }
});

Deno.test("past 5% impact the best route says the most it sells within it; within 5% it says nothing", async () => {
  // Aquarius out of the way, so Soroswap's 100 XLM-deep pool is the best: 50 XLM moves its price about 33%.
  aquariusDown = true;
  const before = { ...rates };
  rates.soroswap = 3_000_000n;
  depths.soroswap = 100n * ONE;
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    const best = q.routes![0];
    assertEquals(best.venue, "soroswap");
    assertEquals(best.priceImpactBps! > 500, true, `impact ${best.priceImpactBps}`);
    const max = BigInt(best.maxAmountAtImpact!);
    // Its impact at that amount (against the quote's small-trade rate) is within 5%; at twice that, it isn't.
    const rateSmall = along(50n * ONE / 1_000n, rates.soroswap, depths.soroswap);
    const at = (x: bigint) => Math.max(0, 10_000 - Number((along(x, rates.soroswap, depths.soroswap) * (50n * ONE / 1_000n) * 10_000n) / (rateSmall * x)));
    assertEquals(at(max) <= 500, true, `${max}: ${at(max)}`);
    assertEquals(at(max * 2n) > 500, true, `${max * 2n}: ${at(max * 2n)}`);
    assertEquals(q.routes!.slice(1).every((r) => r.maxAmountAtImpact === null), true, "the best route's only");
    depths.soroswap = 1_000_000n * ONE;
    const deep = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    assertEquals(deep.routes![0].maxAmountAtImpact, null, "within 5% already");
  } finally {
    aquariusDown = false;
    Object.assign(rates, before);
    depths.soroswap = null;
  }
});

Deno.test("a buy above 15% impact is refused unless the user's override is on; a sell never is", async () => {
  assertEquals(IMPACT_BLOCK_BPS, 1_500);
  assertEquals([isBuy("XLM"), isBuy("USDC"), isBuy("BUSDC"), isBuy(AQUA)], [true, true, false, false], "a buy spends XLM or USDC");
  aquariusDown = true;
  const before = { ...rates };
  rates.soroswap = 3_000_000n;
  depths.soroswap = 100n * ONE;
  try {
    const q = await quote(USER.publicKey(), "XLM", "USDC", 50n * ONE, 100);
    assertEquals(q.routes![0].priceImpactBps! > IMPACT_BLOCK_BPS, true);
    const e = await assertRejects(() => buildSwap(USER.publicKey(), q.quoteId), ApiError);
    assertEquals([e.status, e.code, (e.detail as any).maxBps], [422, "price_impact_too_high", 1_500]);
    // With the override, the block doesn't stop it (the build may fail later on this stub, never for its impact).
    const overridden = await buildSwap(USER.publicKey(), q.quoteId, undefined, null, true).then(() => null, (err) => err);
    assertEquals(overridden?.code === "price_impact_too_high", false, "overridden");
    // A sell at the same impact: never refused.
    stored.at(-1)!.request.sell = "BUSDC";
    const sold = await buildSwap(USER.publicKey(), q.quoteId).then(() => null, (err) => err);
    assertEquals(sold?.code === "price_impact_too_high", false, "a sell");
    // A route stored without an impact: allowed.
    stored.at(-1)!.request.sell = "XLM";
    (stored.at(-1)!.best as any).priceImpactBps = null;
    const unknown = await buildSwap(USER.publicKey(), q.quoteId).then(() => null, (err) => err);
    assertEquals(unknown?.code === "price_impact_too_high", false, "unknown impact");
  } finally {
    aquariusDown = false;
    Object.assign(rates, before);
    depths.soroswap = null;
  }
});
