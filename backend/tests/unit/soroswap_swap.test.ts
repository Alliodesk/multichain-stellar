// Swap through the Soroswap aggregator API on testnet (swap.ts, soroswap.ts), with the API, Horizon, RPC and the
// database answered in memory: a quote asks the API beside the app's own venues, and a router route it answers, sell
// asset to buy asset, takes the place of the app's own Soroswap route, marked `provider: "soroswap_api"`; without the
// key, or when the API fails, is slow, answers anything unreadable, another platform or another path, the app's own
// routes stand as they are. Every route says how it splits (`plan`) and its network fee estimate (`networkFee`).
// Building the API's route asks the API for its transaction and hands it out as built only when it is exactly the
// router call the quote showed; anything else is refused and the app builds the router call itself along the same
// path. Mainnet never asks the API.
import { Account, Address, Keypair, Memo, nativeToScVal, Operation, SorobanDataBuilder, StrKey, Transaction, TransactionBuilder, xdr } from "@stellar/stellar-sdk";
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1";
import { fakeSql, MAINNET_SPONSOR_ENV, setTestEnv, USER, XLM_SAC } from "../fixtures/routes/harness.ts";

setTestEnv();
const KEY = "soroswap-swap-unit-test-key";
Deno.env.set("SOROSWAP_API_KEY", KEY);
const { replaceSql } = await import("../../supabase/functions/_shared/db.ts");
const { quote, buildSwap } = await import("../../supabase/functions/_shared/swap.ts");
const { replaceSoroswapFetch, routerRouteOf, routerSwapRefusal, soroswapApiUsed, SOROSWAP_WAIT, ROUTER_DEADLINE_MAX_S } = await import("../../supabase/functions/_shared/soroswap.ts");
const { resetInclusionFees } = await import("../../supabase/functions/_shared/fees.ts");
const { ApiError } = await import("../../supabase/functions/_shared/http.ts");
const { MAINNET, TESTNET } = await import("../../supabase/functions/_shared/networks.ts");

const PASS = TESTNET.passphrase;
const ONE = 10_000_000n;
const ROUTER = TESTNET.contracts.soroswapRouter;
const USDC = TESTNET.assets.find((a) => a.id === "USDC")!;
/** A Soroswap pair: what the router pulls the user's XLM into. */
const PAIR = StrKey.encodeContract(new Uint8Array(32).fill(0x33) as any);
const OTHER = StrKey.encodeContract(new Uint8Array(32).fill(0x44) as any);
const SEQ = 22096910953218048n;
const AMOUNT = 50n * ONE;
const SLIPPAGE = 100;
const MAINNET_USDC_ISSUER = MAINNET.assets.find((a) => a.id === "USDC")!.classic!.split(":")[1];

/** The app's own Soroswap route: 1.8 USDC a XLM along the direct pair. The API quotes the same pair at 1.85. */
const OWN_RATE = 1_800_000n;
const API_OUT = (AMOUNT * 1_850_000n) / ONE;
const minOut = (out: bigint) => (out * BigInt(10_000 - SLIPPAGE)) / 10_000n;

// ------------------------------------------------------------------------------------------------ the network

/** The calls the RPC simulated, by function. */
const simulated: string[] = [];
let feeHistory: { step_kind: string; p90: string; latest: Date }[] = [];

function accountEntry(address: string, seq: bigint) {
  const key = xdr.LedgerKey.account(new xdr.LedgerKeyAccount({ accountId: Keypair.fromPublicKey(address).xdrAccountId() }));
  const val = xdr.LedgerEntryData.account(
    new xdr.AccountEntry({
      accountId: Keypair.fromPublicKey(address).xdrAccountId(),
      balance: xdr.Int64.fromString("100000000000"),
      seqNum: xdr.Int64.fromString(seq.toString()),
      numSubEntries: 1,
      inflationDest: null,
      flags: 0,
      homeDomain: "",
      thresholds: Buffer.from([1, 0, 0, 0]),
      signers: [],
      ext: new xdr.AccountEntryExt(0),
    }),
  );
  return { entries: [{ key: key.toXDR("base64"), xdr: val.toXDR("base64"), lastModifiedLedgerSeq: 1 }], latestLedger: 5_200_000 };
}

/** The user's authorization of a router call: the call itself, with its pull of the user's XLM into the pair. */
function routerAuth(call: xdr.InvokeContractArgs, amount: bigint, token = XLM_SAC): xdr.SorobanAuthorizationEntry {
  const pull = new xdr.InvokeContractArgs({
    contractAddress: new Address(token).toScAddress(),
    functionName: "transfer",
    args: [new Address(USER.publicKey()).toScVal(), new Address(PAIR).toScVal(), nativeToScVal(amount, { type: "i128" })],
  });
  const inv = (ic: xdr.InvokeContractArgs, subs: xdr.SorobanAuthorizedInvocation[] = []) =>
    new xdr.SorobanAuthorizedInvocation({ function: xdr.SorobanAuthorizedFunction.sorobanAuthorizedFunctionTypeContractFn(ic), subInvocations: subs });
  return new xdr.SorobanAuthorizationEntry({ credentials: xdr.SorobanCredentials.sorobanCredentialsSourceAccount(), rootInvocation: inv(call, [inv(pull)]) });
}

function simulate(params: { transaction: string }) {
  const tx = TransactionBuilder.fromXDR(params.transaction, PASS) as Transaction;
  const call = (tx.operations[0] as any).func.invokeContract() as xdr.InvokeContractArgs;
  const fn = call.functionName().toString();
  simulated.push(fn);
  const transactionData = new SorobanDataBuilder().setResources(1_000_000, 1_000, 1_000).setResourceFee(100_000).build().toXDR("base64");
  if (fn === "router_get_amounts_out") {
    const [amount, path] = call.args();
    const amountIn = BigInt(amount.i128().lo().toString());
    const hops = (path.vec() ?? []).map((v) => Address.fromScAddress(v.address()).toString());
    if (hops.join() !== [XLM_SAC, USDC.contract].join()) return { latestLedger: 1, error: "HostError: Error(Contract, #2)" };
    const amounts = nativeToScVal([amountIn, (amountIn * OWN_RATE) / ONE], { type: ["i128", "i128"] });
    return { latestLedger: 1, minResourceFee: "100000", transactionData, results: [{ auth: [], xdr: amounts.toXDR("base64") }], events: [] };
  }
  if (fn === "swap_exact_tokens_for_tokens") {
    const amountIn = BigInt(call.args()[0].i128().lo().toString());
    const result = nativeToScVal([amountIn, 1n], { type: ["i128", "i128"] });
    return { latestLedger: 1, minResourceFee: "100000", transactionData, results: [{ auth: [routerAuth(call, amountIn).toXDR("base64")], xdr: result.toXDR("base64") }], events: [] };
  }
  return { latestLedger: 1, error: "HostError: unexpected call" };
}

function rpc(method: string, params: any): unknown {
  if (method === "simulateTransaction") return simulate(params);
  if (method === "getFeeStats") return { sorobanInclusionFee: { p90: "100" }, inclusionFee: { p90: "100" }, latestLedger: 1 };
  if (method === "getLedgerEntries") return accountEntry(USER.publicKey(), SEQ);
  throw new Error(`unexpected RPC ${method}`);
}

globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
  const req = input instanceof Request ? input : new Request(String(input), init);
  const url = new URL(req.url);
  if (url.host.startsWith("horizon") && url.pathname === `/accounts/${USER.publicKey()}`) {
    return Response.json({
      id: USER.publicKey(),
      account_id: USER.publicKey(),
      sequence: SEQ.toString(),
      subentry_count: 1,
      num_sponsoring: 0,
      num_sponsored: 0,
      signers: [],
      balances: [
        { balance: "0.0000000", limit: "922337203685.4775807", selling_liabilities: "0", asset_type: "credit_alphanum4", asset_code: "USDC", asset_issuer: USDC.classic!.split(":")[1] },
        // Mainnet's USDC too, so a mainnet swap into it needs no trust step first.
        { balance: "0.0000000", limit: "922337203685.4775807", selling_liabilities: "0", asset_type: "credit_alphanum4", asset_code: "USDC", asset_issuer: MAINNET_USDC_ISSUER },
        { balance: "10000.0000000", selling_liabilities: "0.0000000", asset_type: "native" },
      ],
    });
  }
  if (url.host.startsWith("horizon") && url.pathname === "/ledgers") {
    return Response.json({ _embedded: { records: [{ base_reserve_in_stroops: 5_000_000, base_fee_in_stroops: 100 }] }, _links: {} });
  }
  if (url.host === "horizon-testnet.stellar.org" && url.pathname === "/paths/strict-send") {
    // The Stellar DEX: 1.7 USDC a XLM, directly.
    const [code, issuer] = USDC.classic!.split(":");
    const amount = BigInt(Math.round(Number(url.searchParams.get("source_amount")) * 1e7));
    const out = (amount * 1_700_000n) / ONE;
    const dest = `${out / ONE}.${(out % ONE).toString().padStart(7, "0")}`;
    return Response.json({ _links: {}, _embedded: { records: [{ source_asset_type: "native", destination_asset_type: "credit_alphanum4", destination_asset_code: code, destination_asset_issuer: issuer, destination_amount: dest, path: [] }] } });
  }
  if (url.host === "soroban-testnet.stellar.org") {
    const body = await req.json();
    try {
      return Response.json({ jsonrpc: "2.0", id: body.id, result: rpc(body.method, body.params) });
    } catch (err) {
      return Response.json({ jsonrpc: "2.0", id: body.id, error: { code: -32000, message: String((err as Error).message) } });
    }
  }
  return new Response("offline: unit tests make no network calls", { status: 503 });
}) as typeof fetch;

/** What the database stored: each quote's routes, as /swap/build reads them back. */
const stored: { request: unknown; best: Record<string, unknown>; alternatives: Record<string, unknown>[] }[] = [];
const QUOTE_ID = "2a4e1f53-4f7a-4f0c-9d1e-6b0b7d9e7c11";
replaceSql(fakeSql((q, ps) => {
  if (q.startsWith("insert into lite.swap_quotes")) {
    stored.push({ request: ps[1], best: ps[2] as Record<string, unknown>, alternatives: ps[3] as Record<string, unknown>[] });
    return [{ id: QUOTE_ID, expires_at: new Date(Date.now() + 60_000) }];
  }
  if (q.startsWith("select request, best, alternatives, expires_at from lite.swap_quotes")) {
    const last = stored.at(-1)!;
    return [{ request: last.request, best: last.best, alternatives: last.alternatives, expires_at: new Date(Date.now() + 60_000) }];
  }
  // No history unless a test gives some: the read fails, and the defaults are used without being kept.
  if (q.startsWith("select step_kind, percentile_disc(0.9)")) {
    if (feeHistory.length === 0) throw new Error("no fee history here");
    return feeHistory;
  }
  if (q.startsWith("select ref, usd, source")) return [];
  if (q.startsWith("insert into lite.plans")) return [{ id: "7d1f0c2e-1111-4222-8333-944455556666", expires_at: new Date(Date.now() + 600_000) }];
  throw new Error(`unexpected query: ${q}`);
}));

// ------------------------------------------------------------------------------------------------ the API

/** The API's calls: each path asked and the body sent. */
const apiCalls: { path: string; body: Record<string, unknown> }[] = [];
/** The API's answer to /quote, as testnet's Soroswap pools quote XLM → USDC through the router. */
function routerQuote(o: Record<string, unknown> = {}): Record<string, unknown> {
  return {
    assetIn: XLM_SAC,
    assetOut: USDC.contract,
    amountIn: AMOUNT.toString(),
    amountOut: API_OUT.toString(),
    otherAmountThreshold: minOut(API_OUT).toString(),
    priceImpactPct: "0.42",
    platform: "router",
    routePlan: [{ swapInfo: { protocol: "soroswap", path: [XLM_SAC, USDC.contract] }, percent: "100" }],
    rawTrade: { amountIn: AMOUNT.toString(), amountOutMin: minOut(API_OUT).toString(), path: [XLM_SAC, USDC.contract] },
    tradeType: "EXACT_IN",
    ...o,
  };
}

/** What a built router call looks like, and what of it a test changes. */
interface Built {
  contract?: string;
  fn?: string;
  amountIn?: bigint;
  minOut?: bigint;
  path?: string[];
  to?: string;
  deadline?: bigint;
  maxTime?: number;
  memo?: Memo;
  /** Conditions beyond the expiry, as TransactionBuilder takes them (ledgerbounds, minAccountSequence, …). */
  cond?: Record<string, unknown>;
}
/** The transaction /quote/build returns: the router call the quote shows, valid 180 s, unless `o` changes it. */
function builtXdr(o: Built = {}): string {
  const now = Math.floor(Date.now() / 1000);
  const call = new xdr.InvokeContractArgs({
    contractAddress: new Address(o.contract ?? ROUTER).toScAddress(),
    functionName: o.fn ?? "swap_exact_tokens_for_tokens",
    args: [
      nativeToScVal(o.amountIn ?? AMOUNT, { type: "i128" }),
      nativeToScVal(o.minOut ?? minOut(API_OUT), { type: "i128" }),
      xdr.ScVal.scvVec((o.path ?? [XLM_SAC, USDC.contract]).map((c) => new Address(c).toScVal())),
      new Address(o.to ?? USER.publicKey()).toScVal(),
      nativeToScVal(o.deadline ?? BigInt(now + 180), { type: "u64" }),
    ],
  });
  const op = Operation.invokeHostFunction({ func: xdr.HostFunction.hostFunctionTypeInvokeContract(call), auth: [routerAuth(call, o.amountIn ?? AMOUNT)] });
  const data = new SorobanDataBuilder().setResources(2_000_000, 2_000, 2_000).setResourceFee(250_000).build();
  return new TransactionBuilder(new Account(USER.publicKey(), SEQ.toString()), {
    fee: "100",
    networkPassphrase: PASS,
    timebounds: { minTime: 0, maxTime: o.maxTime ?? now + 180 },
    memo: o.memo,
    ...(o.cond ?? {}),
  }).setSorobanData(data).addOperation(op).build().toEnvelope().toXDR("base64");
}

type Answer = { status: number; body: unknown } | "hang";
let quoteAnswer: Answer = { status: 200, body: routerQuote() };
let buildAnswer: Answer = { status: 200, body: { xdr: builtXdr() } };

function answer(a: Answer, signal: AbortSignal | null | undefined): Promise<Response> {
  if (a === "hang") {
    // As a server that never answers: only the client's own timeout ends it.
    return new Promise((_, reject) => signal?.addEventListener("abort", () => reject(signal.reason)));
  }
  return Promise.resolve(new Response(typeof a.body === "string" ? a.body : JSON.stringify(a.body), { status: a.status }));
}

function api(): void {
  replaceSoroswapFetch(((url: string | URL | Request, init?: RequestInit) => {
    const u = new URL(String(url));
    apiCalls.push({ path: `${u.pathname}${u.search}`, body: JSON.parse(String(init?.body ?? "{}")) });
    return answer(u.pathname === "/quote/build" ? buildAnswer : quoteAnswer, init?.signal);
  }) as typeof fetch);
}

/** Runs `test` with a fresh API (its quote cache cleared), the key set, and the answers back to the router's. */
function fresh(test: () => Promise<void>): () => Promise<void> {
  return async () => {
    Deno.env.set("SOROSWAP_API_KEY", KEY);
    quoteAnswer = { status: 200, body: routerQuote() };
    buildAnswer = { status: 200, body: { xdr: builtXdr() } };
    apiCalls.length = 0;
    simulated.length = 0;
    feeHistory = [];
    resetInclusionFees();
    api();
    try {
      await test();
    } finally {
      replaceSoroswapFetch(null);
      Deno.env.set("SOROSWAP_API_KEY", KEY);
    }
  };
}

const swapQuote = () => quote(USER.publicKey(), "XLM", "USDC", AMOUNT, SLIPPAGE);

// ------------------------------------------------------------------------------------------------ quotes

Deno.test("an API quote along the router takes the place of the app's own Soroswap route, marked as the API's", fresh(async () => {
  const q = await swapQuote();
  assertEquals(q.routes!.map((r) => r.venue), ["soroswap", "sdex"], "each venue once");
  const soroswap = q.routes![0];
  assertEquals([soroswap.provider, soroswap.amountOut, soroswap.minOut, soroswap.path], ["soroswap_api", API_OUT.toString(), minOut(API_OUT).toString(), [XLM_SAC, USDC.contract]]);
  assertEquals("provider" in q.routes![1], false, "the app's own route carries no provider");
  // Asked at the same time as the venues, for testnet's Soroswap pools only.
  assertEquals(apiCalls.map((c) => c.path), ["/quote?network=testnet"]);
  assertEquals(apiCalls[0].body, { assetIn: XLM_SAC, assetOut: USDC.contract, amount: AMOUNT.toString(), tradeType: "EXACT_IN", protocols: ["soroswap"], slippageBps: SLIPPAGE });
  // The API's own quote stays with the stored quote, for the build, and never reaches the phone.
  assertEquals(stored.at(-1)!.best.apiQuote, routerQuote());
  assert(!JSON.stringify(q).includes("rawTrade"), "the API's quote went to the phone");
  assert(!JSON.stringify(q).includes(KEY));
}));

Deno.test("the API's route is measured against the app's own spot on the same path, else at the impact the API states", fresh(async () => {
  // The same path: against the app's own route's spot, as any Soroswap route is. 1.85 beats that pool's 1.8 at any
  // size, so its impact is unknown (never refused), as any route that beats its own spot.
  assertEquals((await swapQuote()).routes![0].priceImpactBps, null);
  // Another path (through Blend's test USDC, a listed token) the app's own route didn't take: the API's 0.42%.
  const busdc = TESTNET.assets.find((a) => a.id === "BUSDC")!.contract;
  replaceSoroswapFetch(null);
  api();
  quoteAnswer = { status: 200, body: routerQuote({ routePlan: [{ swapInfo: { protocol: "soroswap", path: [XLM_SAC, busdc, USDC.contract] }, percent: "100" }] }) };
  const via = (await swapQuote()).routes![0];
  assertEquals([via.provider, via.path, via.priceImpactBps, via.plan], ["soroswap_api", [XLM_SAC, busdc, USDC.contract], 42, [{ percent: 100, venues: ["soroswap"], pools: 2 }]]);
}));

Deno.test("every route says how it splits: the API's routePlan, or the whole amount along its own path", fresh(async () => {
  const q = await swapQuote();
  const by = Object.fromEntries(q.routes!.map((r) => [r.venue, r.plan]));
  assertEquals(by.soroswap, [{ percent: 100, venues: ["soroswap"], pools: 1 }]);
  assertEquals(by.sdex, [{ percent: 100, venues: ["sdex"], pools: 1 }]);
  // The app's own Soroswap route, without the API, the same way.
  Deno.env.delete("SOROSWAP_API_KEY");
  const own = await swapQuote();
  assertEquals(own.routes!.find((r) => r.venue === "soroswap")!.plan, [{ percent: 100, venues: ["soroswap"], pools: 1 }]);
}));

Deno.test("routerRouteOf: one router path from the sell asset to the buy asset, its hops' venues where the quote names them", () => {
  const raw = routerQuote({ routePlan: [{ swapInfo: { protocol: "soroswap", path: [XLM_SAC, OTHER, USDC.contract] }, percent: 100 }] });
  assertEquals(routerRouteOf(raw, XLM_SAC, USDC.contract), { path: [XLM_SAC, OTHER, USDC.contract], plan: [{ percent: 100, venues: ["soroswap"], pools: 2 }] });
  const hops = { rawTrade: { distribution: [{ hops: [{ protocol: "soroswap" }, { protocol: "aqua" }] }] } };
  assertEquals(routerRouteOf({ ...raw, ...hops }, XLM_SAC, USDC.contract), { path: [XLM_SAC, OTHER, USDC.contract], plan: [{ percent: 100, venues: ["soroswap", "aquarius"], pools: 2 }] });
  const split = routerQuote({
    routePlan: [
      { swapInfo: { protocol: "soroswap", path: [XLM_SAC, USDC.contract] }, percent: "60" },
      { swapInfo: { protocol: "soroswap", path: [XLM_SAC, OTHER, USDC.contract] }, percent: "40" },
    ],
  });
  assertEquals(routerRouteOf(split, XLM_SAC, USDC.contract), "split across 2 paths");
  assertEquals(routerRouteOf(routerQuote({ platform: "aggregator" }), XLM_SAC, USDC.contract), "platform aggregator");
  assertEquals(routerRouteOf(routerQuote({ routePlan: [{ swapInfo: { path: [XLM_SAC, USDC.contract] }, percent: "90" }] }), XLM_SAC, USDC.contract), "shares that don't add up to 100");
  assertEquals(routerRouteOf(routerQuote({ routePlan: [{ swapInfo: { path: ["XLM", "USDC"] }, percent: "100" }] }), XLM_SAC, USDC.contract), "a path that isn't contract ids");
  assertEquals(routerRouteOf(routerQuote(), USDC.contract, XLM_SAC), "a path for another pair");
});

Deno.test("every route says its network fee estimate, from the fee estimates for its step kind", fresh(async () => {
  // Soroswap swaps declared 120,000 stroops (p90) this week: estimated at 5/4 of it. The Stellar DEX has no history.
  feeHistory = [{ step_kind: "swap_soroswap", p90: "120000", latest: new Date() }];
  const q = await swapQuote();
  const by = Object.fromEntries(q.routes!.map((r) => [r.venue, r.networkFee]));
  assertEquals(by, { soroswap: "150000", sdex: "10000" });
}));

/** The routes a quote answers when the API's answer can't be used: the app's own, exactly as without the API. */
async function ownRoutesStand(what: string): Promise<void> {
  const q = await swapQuote();
  const soroswap = q.routes!.find((r) => r.venue === "soroswap")!;
  assertEquals([soroswap.provider, soroswap.amountOut], [undefined, ((AMOUNT * OWN_RATE) / ONE).toString()], what);
  assertEquals(q.routes!.map((r) => r.venue), ["soroswap", "sdex"], what);
  assertEquals("apiQuote" in stored.at(-1)!.best, false, what);
}

Deno.test("without the key the API isn't asked, and the app's own routes stand", fresh(async () => {
  Deno.env.delete("SOROSWAP_API_KEY");
  await ownRoutesStand("no key");
  assertEquals(apiCalls.length, 0);
}));

Deno.test("an API that is slow, refuses, answers unreadably, quotes another platform or another path leaves the own routes", async (t) => {
  const cases: [string, Answer][] = [
    ["http error", { status: 500, body: "oops" }],
    ["rate limited", { status: 429, body: { message: "slow down" } }],
    ["not json", { status: 200, body: "<html>" }],
    ["unreadable amounts", { status: 200, body: routerQuote({ amountOut: "lots" }) }],
    ["another amount in", { status: 200, body: routerQuote({ amountIn: "1" }) }],
    ["aggregator platform", { status: 200, body: routerQuote({ platform: "aggregator" }) }],
    ["Stellar DEX platform", { status: 200, body: routerQuote({ platform: "sdex" }) }],
    ["no routePlan", { status: 200, body: routerQuote({ routePlan: undefined }) }],
    ["path for another pair", { status: 200, body: routerQuote({ routePlan: [{ swapInfo: { protocol: "soroswap", path: [USDC.contract, XLM_SAC] }, percent: "100" }] }) }],
    ["path ending elsewhere", { status: 200, body: routerQuote({ routePlan: [{ swapInfo: { protocol: "soroswap", path: [XLM_SAC, OTHER] }, percent: "100" }] }) }],
    ["path through an unlisted token", { status: 200, body: routerQuote({ routePlan: [{ swapInfo: { protocol: "soroswap", path: [XLM_SAC, OTHER, USDC.contract] }, percent: "100" }] }) }],
  ];
  for (const [name, a] of cases) {
    await t.step(name, fresh(async () => {
      quoteAnswer = a;
      await ownRoutesStand(name);
      assertEquals(apiCalls.length, 1, name);
    }));
  }
  await t.step("timeout", fresh(async () => {
    const wait = SOROSWAP_WAIT.ms;
    SOROSWAP_WAIT.ms = 50;
    quoteAnswer = "hang";
    try {
      await ownRoutesStand("timeout");
    } finally {
      SOROSWAP_WAIT.ms = wait;
    }
  }));
});

Deno.test("mainnet never asks the API, key or not", fresh(async () => {
  assertEquals([soroswapApiUsed(TESTNET, KEY), soroswapApiUsed(MAINNET, KEY), soroswapApiUsed(TESTNET, "")], [true, false, false]);
  const was = Deno.env.get("LITE_NETWORK");
  Deno.env.set("LITE_NETWORK", "mainnet");
  try {
    const xlm = MAINNET.assets.find((a) => a.id === "XLM")!.contract;
    const usdc = MAINNET.assets.find((a) => a.id === "USDC")!.contract;
    // An API that would quote mainnet's pair: never asked, so the quote has no Soroswap route (mainnet's own venues
    // aren't reachable here).
    quoteAnswer = { status: 200, body: routerQuote({ routePlan: [{ swapInfo: { protocol: "soroswap", path: [xlm, usdc] }, percent: "100" }] }) };
    const e = await assertRejects(() => quote(USER.publicKey(), "XLM", "USDC", AMOUNT, SLIPPAGE, ["soroswap"]), ApiError);
    assertEquals(e.code, "no_route");
    assertEquals(apiCalls.length, 0);
  } finally {
    was === undefined ? Deno.env.delete("LITE_NETWORK") : Deno.env.set("LITE_NETWORK", was);
  }
}));

// ------------------------------------------------------------------------------------------------ builds

/** The plan's swap step's transaction, parsed, and what it calls. */
async function builtStep() {
  const plan = await buildSwap(USER.publicKey(), QUOTE_ID, "soroswap");
  const step = plan.steps.at(-1)!;
  assertEquals([step.status, step.label], ["built", "Swap via Soroswap"]);
  const tx = TransactionBuilder.fromXDR(step.xdr!, PASS) as Transaction;
  const call = (tx.operations[0] as any).func.invokeContract() as xdr.InvokeContractArgs;
  return { step, tx, call, args: call.args() };
}

Deno.test("the API's transaction is handed out as it built it when it is exactly the router call the quote showed", fresh(async () => {
  await swapQuote();
  const sent = TransactionBuilder.fromXDR((buildAnswer as { body: { xdr: string } }).body.xdr, PASS) as Transaction;
  const { tx, call, step } = await builtStep();
  // Built by the API: sent the stored quote unchanged, for the user's own account, and nothing simulated here.
  assertEquals(apiCalls.map((c) => c.path), ["/quote?network=testnet", "/quote/build?network=testnet"]);
  assertEquals(apiCalls[1].body, { quote: routerQuote(), from: USER.publicKey(), to: USER.publicKey() });
  assertEquals(simulated.includes("swap_exact_tokens_for_tokens"), false, "the app built its own");
  // Its sequence, expiry (the API's 180 s: the step expires no later than the API's transaction), call, auth and
  // resources as the API built them; the plan set only the inclusion bid.
  assertEquals([tx.sequence, tx.timeBounds, tx.memo.type], [sent.sequence, sent.timeBounds, "none"]);
  assertEquals(call.toXDR("base64"), (sent.operations[0] as any).func.invokeContract().toXDR("base64"));
  assertEquals((tx.operations[0] as any).auth.map((a: xdr.SorobanAuthorizationEntry) => a.toXDR("base64")), (sent.operations[0] as any).auth.map((a: xdr.SorobanAuthorizationEntry) => a.toXDR("base64")));
  assertEquals(tx.fee, (250_000 + 100).toString());
  assertEquals([step.intent?.kind, step.intent?.calls, step.intent?.receive], ["swap", [{ contract: ROUTER, fn: "swap_exact_tokens_for_tokens" }], { [USDC.contract]: minOut(API_OUT).toString() }]);
}));

Deno.test("an API transaction that isn't exactly the swap quoted is refused, and the app builds the router call along the same path", async (t) => {
  const now = Math.floor(Date.now() / 1000);
  const cases: [string, Built | { status: number; body: unknown }][] = [
    ["another contract", { contract: OTHER }],
    ["another function", { fn: "swap_tokens_for_exact_tokens" }],
    ["another amount in", { amountIn: AMOUNT - 1n }],
    ["a minimum below the quote's", { minOut: minOut(API_OUT) - 1n }],
    ["a minimum of 0", { minOut: 0n }],
    ["another recipient", { to: Keypair.fromRawEd25519Seed(new Uint8Array(32).fill(9) as any).publicKey() }],
    // Through Blend's test USDC, a listed token both verifiers would take: not the path quoted.
    ["another path", { path: [XLM_SAC, TESTNET.assets.find((a) => a.id === "BUSDC")!.contract, USDC.contract] }],
    ["a deadline an hour out", { deadline: BigInt(now + 3_600) }],
    // Within the verifiers' 30 minutes, past the app's own 10.
    ["an expiry 15 minutes out", { maxTime: now + 900 }],
    ["a memo", { memo: Memo.text("hi") }],
    ["a refused build", { status: 409, body: { message: "fee changed" } }],
    ["no transaction", { status: 200, body: { xdr: "<script>" } }],
  ];
  for (const [name, change] of cases) {
    await t.step(name, fresh(async () => {
      await swapQuote();
      buildAnswer = "status" in change ? change : { status: 200, body: { xdr: builtXdr(change as Built) } };
      const { args, tx } = await builtStep();
      assertEquals(apiCalls.at(-1)!.path, "/quote/build?network=testnet", name);
      assertEquals(simulated.includes("swap_exact_tokens_for_tokens"), true, `${name}: the app's own build`);
      // The app's own call: the quote's amount and minimum, the API's path, to the user, its own deadline and expiry.
      assertEquals(Address.fromScAddress(((tx.operations[0] as any).func.invokeContract() as xdr.InvokeContractArgs).contractAddress()).toString(), ROUTER, name);
      assertEquals(BigInt(args[0].i128().lo().toString()), AMOUNT, name);
      assertEquals(BigInt(args[1].i128().lo().toString()), minOut(API_OUT), name);
      assertEquals((args[2].vec() ?? []).map((v) => Address.fromScAddress(v.address()).toString()), [XLM_SAC, USDC.contract], name);
      assertEquals(Address.fromScAddress(args[3].address()).toString(), USER.publicKey(), name);
      assertEquals(tx.memo.type, "none", name);
    }));
  }
});

Deno.test("a quote the API answered, built after the key is gone, takes the app's own router call", fresh(async () => {
  await swapQuote();
  Deno.env.delete("SOROSWAP_API_KEY");
  await builtStep();
  assertEquals(apiCalls.map((c) => c.path), ["/quote?network=testnet"], "no build asked");
  assertEquals(simulated.includes("swap_exact_tokens_for_tokens"), true);
}));

Deno.test("a build on mainnet never asks the API, even for a stored route the API quoted", fresh(async () => {
  await swapQuote();
  const vars: Record<string, string | undefined> = { ...MAINNET_SPONSOR_ENV, LITE_NETWORK: "mainnet", STELLAR_RPC_URL: "https://soroban-testnet.stellar.org" };
  const was = Object.fromEntries(Object.keys(vars).map((k) => [k, Deno.env.get(k)]));
  const put = (v: Record<string, string | undefined>) => Object.entries(v).forEach(([k, x]) => (x === undefined ? Deno.env.delete(k) : Deno.env.set(k, x)));
  put(vars);
  try {
    // The swap step is built (the app's own router call, which the testnet path then fails mainnet's checks with):
    // it never asks the API.
    const e = await assertRejects(() => buildSwap(USER.publicKey(), QUOTE_ID, "soroswap"), ApiError);
    assertEquals(e.code, "self_check_failed");
    assertEquals(simulated.includes("swap_exact_tokens_for_tokens"), true, "the swap step was built");
    assertEquals(apiCalls.map((c) => c.path), ["/quote?network=testnet"]);
  } finally {
    put(was);
  }
}));

Deno.test("an API transaction with a condition on the sequence number, or an extra signer, isn't handed out: the app builds the router call itself; one with ledger bounds is", async (t) => {
  const stranger = Keypair.fromRawEd25519Seed(new Uint8Array(32).fill(9) as any).publicKey();
  const refused: [string, Record<string, unknown>][] = [
    ["a sequence floor", { minAccountSequence: "0" }],
    ["a sequence age", { minAccountSequenceAge: 1n }],
    ["a sequence ledger gap", { minAccountSequenceLedgerGap: 1 }],
    ["an extra signer", { extraSigners: [stranger] }],
  ];
  for (const [name, cond] of refused) {
    await t.step(name, fresh(async () => {
      await swapQuote();
      buildAnswer = { status: 200, body: { xdr: builtXdr({ cond }) } };
      const { tx, step } = await builtStep();
      // The swap goes on: simulated and built here, with none of the API transaction's conditions.
      assertEquals(simulated.includes("swap_exact_tokens_for_tokens"), true, "the app's own build");
      assertEquals([tx.minAccountSequence, tx.minAccountSequenceAge, tx.minAccountSequenceLedgerGap, tx.extraSigners], [undefined, undefined, undefined, undefined]);
      assertEquals(step.status, "built");
    }));
  }
  await t.step("ledger bounds", fresh(async () => {
    await swapQuote();
    buildAnswer = { status: 200, body: { xdr: builtXdr({ cond: { ledgerbounds: { minLedger: 0, maxLedger: 60_000_000 } } }) } };
    const { tx, step } = await builtStep();
    assertEquals(simulated.includes("swap_exact_tokens_for_tokens"), false, "handed out as the API built it");
    assertEquals([Number(tx.ledgerBounds?.maxLedger), step.status], [60_000_000, "built"]);
  }));
});

Deno.test("routerSwapRefusal: each rule of the router call, against the quote's own figures", () => {
  const now = Math.floor(Date.now() / 1000);
  const want = { user: USER.publicKey(), passphrase: PASS, router: ROUTER, amountIn: AMOUNT, minOut: minOut(API_OUT), path: [XLM_SAC, USDC.contract], maxFee: 1_000_000n, sequence: SEQ + 1n, now };
  assertEquals(typeof routerSwapRefusal(builtXdr(), want), "object");
  assertEquals(routerSwapRefusal(builtXdr({ contract: OTHER }), want), "another contract than the router");
  assertEquals(routerSwapRefusal(builtXdr({ fn: "swap_tokens_for_exact_tokens" }), want), "another function than swap_exact_tokens_for_tokens");
  assertEquals(routerSwapRefusal(builtXdr({ amountIn: AMOUNT + 1n }), want), "another amount in");
  assertEquals(routerSwapRefusal(builtXdr({ minOut: minOut(API_OUT) - 1n }), want), "a lower minimum out");
  assertEquals(routerSwapRefusal(builtXdr({ minOut: 0n }), { ...want, minOut: 0n }), "a lower minimum out");
  assertEquals(routerSwapRefusal(builtXdr({ path: [XLM_SAC, OTHER, USDC.contract] }), want), "another path");
  assertEquals(routerSwapRefusal(builtXdr({ to: OTHER }), want), "proceeds to another account");
  assertEquals(routerSwapRefusal(builtXdr(), { ...want, user: Keypair.fromRawEd25519Seed(new Uint8Array(32).fill(9) as any).publicKey() }), "from another account");
  assertEquals(routerSwapRefusal(builtXdr({ maxTime: now + ROUTER_DEADLINE_MAX_S + 1 }), want), "an expiry too far out, or none");
  assertEquals(routerSwapRefusal(builtXdr(), { ...want, sequence: SEQ + 2n }), "another sequence number");
  assertEquals(routerSwapRefusal(builtXdr(), { ...want, maxFee: 250_099n }), "a fee above the swap ceiling");
  assertEquals(routerSwapRefusal(builtXdr({ deadline: BigInt(now + ROUTER_DEADLINE_MAX_S + 1) }), want), "a deadline too far out");
  assertEquals(routerSwapRefusal(builtXdr({ deadline: BigInt(now) }), want), "a deadline too far out");
  assertEquals(routerSwapRefusal(builtXdr({ maxTime: now - 1 }), want), "an expiry too far out, or none");
  assertEquals(routerSwapRefusal(builtXdr({ minOut: minOut(API_OUT) + 1n }), want).constructor, Object, "a higher minimum is the user's gain");
  assertEquals(routerSwapRefusal("AAAA", want), "unreadable transaction");
});
