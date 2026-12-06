// Limit orders as plans (orders.ts, plans.ts): what an order may name, what it must leave the account, and how many an
// account may hold through DyorHQ. The account is read from a ledger held here (Horizon for its balances and offers,
// the RPC for its sequence), the database answers from memory, and nothing reaches the network.
import { Keypair, StrKey, Transaction, TransactionBuilder, xdr } from "@stellar/stellar-sdk";
import { assertEquals, assertRejects } from "jsr:@std/assert@1";
import { fakeSql, setTestEnv, USER } from "../fixtures/routes/harness.ts";

setTestEnv();

const { replaceSql } = await import("../../supabase/functions/_shared/db.ts");
const { ApiError } = await import("../../supabase/functions/_shared/http.ts");
const { TESTNET } = await import("../../supabase/functions/_shared/networks.ts");
const { placeLimitOrder, editLimitOrder, cancelLimitOrder, MAX_OPEN_ORDERS } = await import(
  "../../supabase/functions/_shared/orders.ts"
);
const { buildStep, submitStep } = await import("../../supabase/functions/_shared/plans.ts");
// The Enable step's builder.
await import("../../supabase/functions/_shared/account.ts");

const PASS = TESTNET.passphrase;
const ME = USER.publicKey();
const ONE = 10_000_000n;
const USDC = TESTNET.assets.find((a) => a.id === "USDC")!.classic!;
const BUSDC = TESTNET.assets.find((a) => a.id === "BUSDC")!.classic!;
const PLAN_ID = "3f1c2a9e-0000-4000-8000-0000000000aa";

interface Offer {
  id: string;
  selling: string;
  buying: string;
  amount: bigint;
}

/** The account as the ledger holds it: its XLM, its trustlines and its open offers. */
const ledger = {
  xlm: 0n,
  lines: new Map<string, bigint>(),
  offers: [] as Offer[],
  /** Transactions sent to the network. */
  sent: 0,
};

/** The one plan the database holds, as the last statement wrote it. */
let stored: unknown[] | null = null;

const stroops = (n: bigint) => `${n / ONE}.${(n % ONE).toString().padStart(7, "0")}`;
const asset = (spec: string) =>
  spec === "native"
    ? { asset_type: "native" }
    : { asset_type: "credit_alphanum4", asset_code: spec.split(":")[0], asset_issuer: spec.split(":")[1] };

function selling(spec: string): bigint {
  return ledger.offers.filter((o) => o.selling === spec).reduce((sum, o) => sum + o.amount, 0n);
}

function horizonAccount() {
  const lines = [...ledger.lines].map(([spec, balance]) => ({
    ...asset(spec),
    balance: stroops(balance),
    limit: "922337203685.4775807",
    selling_liabilities: stroops(selling(spec)),
    buying_liabilities: "0.0000000",
  }));
  return {
    id: ME,
    account_id: ME,
    sequence: "22096910953218050",
    subentry_count: lines.length + ledger.offers.length,
    num_sponsoring: 0,
    num_sponsored: 0,
    signers: [],
    balances: [...lines, {
      asset_type: "native",
      balance: stroops(ledger.xlm),
      selling_liabilities: stroops(selling("native")),
      buying_liabilities: "0.0000000",
    }],
  };
}

function horizonOffer(o: Offer) {
  const side = (spec: string) => spec === "native" ? { asset_type: "native" } : asset(spec);
  return {
    id: o.id,
    seller: ME,
    selling: side(o.selling),
    buying: side(o.buying),
    amount: stroops(o.amount),
    price_r: { n: 1, d: 5 },
    price: "0.2",
    last_modified_time: "2026-12-05T10:00:00Z",
  };
}

/** The account's ledger entry, as the RPC answers getLedgerEntries (its sequence, for the builders). */
function accountEntry(key: string) {
  const k = xdr.LedgerKey.fromXDR(key, "base64");
  if (
    k.switch() !== xdr.LedgerEntryType.account() ||
    StrKey.encodeEd25519PublicKey(k.account().accountId().ed25519()) !== ME
  ) return [];
  const data = xdr.LedgerEntryData.account(
    new xdr.AccountEntry({
      accountId: k.account().accountId(),
      balance: xdr.Int64.fromString(ledger.xlm.toString()),
      seqNum: xdr.Int64.fromString("22096910953218050"),
      numSubEntries: ledger.lines.size + ledger.offers.length,
      inflationDest: null,
      flags: 0,
      homeDomain: "",
      thresholds: Buffer.from([1, 0, 0, 0]),
      signers: [],
      ext: new xdr.AccountEntryExt(0),
    }),
  );
  return [{ key, xdr: data.toXDR("base64"), lastModifiedLedgerSeq: 1 }];
}

globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
  const req = input instanceof Request ? input : new Request(String(input), init);
  const url = new URL(req.url);
  if (url.host === "horizon-testnet.stellar.org") {
    if (url.pathname === `/accounts/${ME}`) return Response.json(horizonAccount());
    if (url.pathname === `/accounts/${ME}/offers`) {
      return Response.json({ _embedded: { records: ledger.offers.map(horizonOffer) }, _links: {} });
    }
    if (url.pathname === "/ledgers") {
      return Response.json({
        _embedded: { records: [{ base_reserve_in_stroops: 5_000_000, base_fee_in_stroops: 100 }] },
        _links: {},
      });
    }
  }
  if (url.host === "soroban-testnet.stellar.org") {
    const body = await req.json();
    if (body.method === "sendTransaction") {
      ledger.sent += 1;
      const hash = (TransactionBuilder.fromXDR(body.params.transaction, PASS) as Transaction).hash().toString("hex");
      return Response.json({
        jsonrpc: "2.0",
        id: body.id,
        result: { status: "PENDING", hash, latestLedger: 1, latestLedgerCloseTime: "0" },
      });
    }
    const result = body.method === "getLedgerEntries"
      ? { entries: (body.params.keys as string[]).flatMap(accountEntry), latestLedger: 1 }
      : body.method === "getFeeStats"
      ? { sorobanInclusionFee: { p90: "150" }, inclusionFee: { p90: "100" }, latestLedger: 1 }
      : null;
    return Response.json({ jsonrpc: "2.0", id: body.id, result });
  }
  return new Response("offline", { status: 503 });
}) as typeof fetch;

replaceSql(fakeSql((q, params) => {
  if (q.startsWith("select step_kind, percentile_disc(0.9)")) return [];
  if (q.startsWith("insert into lite.plans")) {
    stored = params[2] as unknown[];
    return [{ id: PLAN_ID, expires_at: new Date(Date.now() + 1_800_000) }];
  }
  if (q.startsWith("select kind, steps, expires_at from lite.plans")) {
    return stored
      ? [{ kind: "limit_order", steps: structuredClone(stored), expires_at: new Date(Date.now() + 1_800_000) }]
      : [];
  }
  if (q.startsWith("update lite.plans set steps")) {
    stored = params[0] as unknown[];
    return [];
  }
  if (q.startsWith("insert into lite.tx_log")) return [];
  throw new Error(`unexpected query: ${q}`);
}));

/** The ledger as each test starts: `xlm` XLM, the given trustlines, no offers, nothing stored or sent. */
function seed(xlm: bigint, lines: [string, bigint][] = [], offers: Offer[] = []): void {
  ledger.xlm = xlm;
  ledger.lines = new Map(lines);
  ledger.offers = offers;
  ledger.sent = 0;
  stored = null;
}

const fraction = { n: 1, d: 5 };
const refusal = async (p: Promise<unknown>) => {
  const e = await assertRejects(() => p, ApiError);
  return [e.status, e.code];
};

Deno.test("an XLM sell that needs the asset bought enabled must leave both reserves: the order's and the trustline's", async () => {
  // 11.6 XLM, no subentries: 1 XLM is the minimum balance, 10.6 XLM spendable. Selling 10 XLM for USDC, not yet enabled,
  // holds 0.5 XLM for the order and 0.5 XLM for the trustline: 11 XLM.
  seed(116n * ONE / 10n);
  assertEquals(
    await refusal(placeLimitOrder(ME, { side: "sell", sell: "XLM", buy: "USDC", amount: 10n * ONE, price: fraction })),
    [409, "not_enough_xlm"],
  );
  // With USDC enabled, only the order's reserve: 10.5 XLM (the trustline is a subentry, so 1.5 XLM is the minimum).
  seed(121n * ONE / 10n, [[USDC, 0n]]);
  const plan = await placeLimitOrder(ME, {
    side: "sell",
    sell: "XLM",
    buy: "USDC",
    amount: 10n * ONE,
    price: fraction,
  });
  assertEquals(plan.steps.map((s) => s.stepKind), ["limit_order"]);
});

Deno.test("an XLM sell is counted in what the plan takes from the account, with its fee and reserve", async () => {
  // USDC enabled: 1.5 XLM minimum. Exactly the order and its reserve spendable (10.5 XLM), nothing for the fee.
  seed(12n * ONE, [[USDC, 0n]]);
  assertEquals(
    await refusal(placeLimitOrder(ME, { side: "sell", sell: "XLM", buy: "USDC", amount: 10n * ONE, price: fraction })),
    [409, "not_enough_xlm"],
  );
  // A buy that pays in XLM: 50 USDC at 0.2 XLM each costs 10 XLM, counted the same way.
  assertEquals(
    await refusal(placeLimitOrder(ME, { side: "buy", sell: "XLM", buy: "USDC", amount: 50n * ONE, price: fraction })),
    [409, "not_enough_xlm"],
  );
});

Deno.test("an edit of an XLM sell checks the XLM it would sell, counting the order's own as free, the others' as held, and its fee", async () => {
  // 20 XLM, two open orders selling 10 XLM and 5 XLM (two subentries: 2 XLM minimum). The edited order's own 10 XLM is
  // free for it, the other order's 5 XLM is not, and the network takes the edit's own fee from the balance before it
  // changes the order: 20 - 2 - 5 = 13 XLM, less that fee, for the edited order.
  const edited: Offer = { id: "4242", selling: "native", buying: USDC, amount: 10n * ONE };
  const other: Offer = { id: "4243", selling: "native", buying: USDC, amount: 5n * ONE };
  seed(20n * ONE, [], [edited, other]);
  const fee = BigInt((await editLimitOrder(ME, "4242", ONE, fraction)).steps[0].maxFee ?? "0");
  assertEquals(fee > 0n, true, "the edit pays a fee");
  const most = 13n * ONE - fee;
  assertEquals(await refusal(editLimitOrder(ME, "4242", most + 1n, fraction)), [409, "not_enough_xlm"]);
  assertEquals(
    await refusal(editLimitOrder(ME, "4242", 13n * ONE, fraction)),
    [409, "not_enough_xlm"],
    "nothing left for the fee",
  );
  const plan = await editLimitOrder(ME, "4242", most, fraction);
  assertEquals([plan.steps.map((s) => s.stepKind), plan.steps[0].maxFee], [["limit_order"], fee.toString()]);
});

Deno.test("an order of an asset the network doesn't list is refused before any trustline is built", async () => {
  seed(100n * ONE);
  assertEquals(
    await refusal(placeLimitOrder(ME, { side: "sell", sell: "XLM", buy: "BUSDC", amount: 10n * ONE, price: fraction })),
    [400, "unsupported_asset"],
  );
  assertEquals(stored, null, "no plan, so no Enable step");
  seed(100n * ONE, [[BUSDC, 50n * ONE]]);
  assertEquals(
    await refusal(placeLimitOrder(ME, { side: "sell", sell: "BUSDC", buy: "XLM", amount: 10n * ONE, price: fraction })),
    [400, "unsupported_asset"],
  );
});

Deno.test(`an order is sent only while the account holds fewer than ${MAX_OPEN_ORDERS} open orders`, async () => {
  const open = (n: number): Offer[] =>
    Array.from({ length: n }, (_, i) => ({ id: String(1000 + i), selling: USDC, buying: "native", amount: ONE }));
  // At 19 open orders a new one is placed and built; by the time it is sent another plan's order has gone out.
  seed(100n * ONE, [[USDC, 100n * ONE]], open(MAX_OPEN_ORDERS - 1));
  const plan = await placeLimitOrder(ME, {
    side: "sell",
    sell: "XLM",
    buy: "USDC",
    amount: 10n * ONE,
    price: fraction,
  });
  const step = plan.steps[0];
  const tx = TransactionBuilder.fromXDR(step.xdr!, PASS) as Transaction;
  tx.sign(Keypair.fromSecret(USER.secret()));
  ledger.offers = open(MAX_OPEN_ORDERS);
  assertEquals(await refusal(submitStep(ME, PLAN_ID, step.id, tx.toEnvelope().toXDR("base64"), "198.51.100.7")), [
    409,
    "too_many_orders",
  ]);
  assertEquals(ledger.sent, 0, "nothing was sent");
  assertEquals(
    (stored as { status: string }[])[0].status,
    "built",
    "the step stays built, to send once an order closes",
  );
  // An order after an Enable step is counted again as it is built.
  seed(100n * ONE, [], open(MAX_OPEN_ORDERS - 1));
  const enabling = await placeLimitOrder(ME, {
    side: "sell",
    sell: "XLM",
    buy: "USDC",
    amount: 10n * ONE,
    price: fraction,
  });
  assertEquals(enabling.steps.map((s) => s.stepKind), ["trust", "limit_order"]);
  (stored as { status: string }[])[0].status = "done";
  ledger.lines.set(USDC, 0n);
  ledger.offers = open(MAX_OPEN_ORDERS);
  assertEquals(await refusal(buildStep(ME, PLAN_ID, "s2")), [409, "too_many_orders"]);
  // At the limit, a cancel and a change of an open order take no new place: each is built and sent.
  seed(100n * ONE, [[USDC, 100n * ONE]], open(MAX_OPEN_ORDERS));
  const cancel = () => cancelLimitOrder(ME, "1000");
  const edit = () => editLimitOrder(ME, "1001", 2n * ONE, fraction);
  for (const [name, change] of Object.entries({ cancel, edit })) {
    const made = (await change()).steps[0];
    const signed = TransactionBuilder.fromXDR(made.xdr!, PASS) as Transaction;
    signed.sign(Keypair.fromSecret(USER.secret()));
    const sent = ledger.sent;
    const res = await submitStep(ME, PLAN_ID, made.id, signed.toEnvelope().toXDR("base64"), "198.51.100.7");
    assertEquals(
      [res.status, ledger.sent],
      ["pending", sent + 1],
      `the ${name} at ${MAX_OPEN_ORDERS} open orders is sent`,
    );
  }
});
