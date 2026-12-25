// The settle job's sponsorships (lite-indexer/jobs/settle.ts settleSponsorships): one still open a quarter of an hour
// after it was made, because its request stopped halfway, is closed by what became of its transaction. Settled when the
// transaction landed or failed; freed, so the address can be set up again, when there was none or the network never took
// it; left for the next run when RPC can't be asked, without holding up the others.
// backend/tests/sql/settle_sponsorships_test.sql runs the job's own statement on Postgres, as lite_api; the last test
// here checks that it is the same one.
import { xdr } from "@stellar/stellar-sdk";
import { assert, assertEquals, assertRejects } from "jsr:@std/assert@1";
import { fakeSql, type Row, setTestEnv } from "../fixtures/routes/harness.ts";

setTestEnv();
const { replaceSql } = await import("../../supabase/functions/_shared/db.ts");
const { settlePending } = await import("../../supabase/functions/lite-indexer/jobs/settle.ts");

const OPEN = "select id, status, tx_hash from lite.sponsorships s where created_at < now() - make_interval(secs => ?) " +
  "and (status = 'reserved' or status = 'sent' and not exists (select 1 from lite.tx_log t where t.hash = s.tx_hash)) " +
  "and (tx_hash is null or created_at > now() - interval '6 hours') order by created_at limit 20";

/** RPC's getTransaction, by hash: the status it answers (NOT_FOUND unless named), or an error. */
let known: Record<string, "SUCCESS" | "FAILED" | "down" | undefined> = {};
let asked: string[] = [];
globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
  const body = await (input instanceof Request ? input : new Request(String(input), init)).json();
  if (body.method !== "getTransaction") throw new Error(`unexpected RPC ${body.method}`);
  asked.push(body.params.hash);
  const status = known[body.params.hash] ?? "NOT_FOUND";
  if (status === "down") return new Response("offline", { status: 503 });
  const at = { latestLedger: 5_200_000, latestLedgerCloseTime: "0", oldestLedger: 1, oldestLedgerCloseTime: "0" };
  if (status === "NOT_FOUND") return Response.json({ jsonrpc: "2.0", id: body.id, result: { status, ...at } });
  const outcome = status === "SUCCESS" ? xdr.TransactionResultResult.txSuccess([]) : xdr.TransactionResultResult.txFailed([]);
  const resultXdr = new xdr.TransactionResult({ feeCharged: xdr.Int64.fromString("400"), result: outcome, ext: new xdr.TransactionResultExt(0) }).toXDR("base64");
  const meta = new xdr.TransactionMeta(3, new xdr.TransactionMetaV3({
    ext: new xdr.ExtensionPoint(0), txChangesBefore: [], operations: [], txChangesAfter: [], sorobanMeta: null,
  }));
  return Response.json({
    jsonrpc: "2.0", id: body.id,
    result: { status, ...at, ledger: 5_199_000, createdAt: "0", applicationOrder: 1, feeBump: false, envelopeXdr: ENVELOPE, resultXdr, resultMetaXdr: meta.toXDR("base64") },
  });
}) as typeof fetch;
const { Account, Asset, Keypair, Networks, Operation, TransactionBuilder } = await import("@stellar/stellar-sdk");
const ENVELOPE = new TransactionBuilder(new Account(Keypair.random().publicKey(), "1"), { fee: "100", networkPassphrase: Networks.TESTNET })
  .addOperation(Operation.payment({ destination: Keypair.random().publicKey(), asset: Asset.native(), amount: "1" })).setTimeout(600).build().toEnvelope().toXDR("base64");

/** Runs the job over these open sponsorships; answers what it wrote to each sponsorship, in order. */
async function run(open: Row[]): Promise<{ settled: number; writes: string[] }> {
  const writes: string[] = [];
  asked = [];
  replaceSql(fakeSql((q, p) => {
    if (q.startsWith("select hash, status, plan_id")) return [];
    if (q === OPEN) {
      assertEquals(p, [900], "a quarter of an hour, past the ten minutes a transaction is valid for");
      return open;
    }
    // A failed one holds no reserves.
    if (q.startsWith("update lite.sponsorships set reserves = 0")) return [];
    if (q.startsWith("update lite.sponsorships set")) {
      writes.push(`${/status = '?(\w+|\?)/.exec(q)![1].replace("?", String(p[0]))} ${p.filter((x) => x !== "success" && x !== "failed").join(" ")}`);
      return [];
    }
    if (q.startsWith("select to_regclass(?)")) return [{ present: false }];
    throw new Error(`unexpected query: ${q}`);
  }));
  return { settled: await settlePending(), writes };
}
const [LANDED, FAILED, UNSEEN] = ["aa", "bb", "cc"].map((x) => x.repeat(32));

Deno.test("a reservation left open is settled by its transaction, or released when there was none or the network never took it", async () => {
  known = { [LANDED]: "SUCCESS", [FAILED]: "FAILED" };
  const open = [["one", LANDED], ["two", FAILED], ["three", UNSEEN], ["four", null]].map(([id, tx_hash]) => ({ id, status: "reserved", tx_hash }));
  const { settled, writes } = await run(open);
  assertEquals(settled, 4);
  // As sent and then settled, the way every other sponsorship goes: the caps count the fee it really cost.
  assertEquals(writes.slice(0, 2), [`sent ${LANDED} one`, `success 400 ${LANDED}`]);
  assertEquals(writes.slice(2, 4), [`sent ${FAILED} two`, `failed 400 ${FAILED}`]);
  assertEquals(writes.slice(-2), ["released three", "released four"]);
  assertEquals(asked, [LANDED, FAILED, UNSEEN], "one that was never signed has nothing to ask about");
});

Deno.test("one counted as sent with no logged transaction is settled the same way, and failed at no cost when the network never took it", async () => {
  known = { [LANDED]: "SUCCESS", [FAILED]: "FAILED" };
  const { settled, writes } = await run([["one", LANDED], ["two", FAILED], ["three", UNSEEN]].map(([id, tx_hash]) => ({ id, status: "sent", tx_hash })));
  assertEquals(settled, 3);
  // sponsorshipSent changes only a reserved row, so for these it writes nothing.
  assertEquals(writes.filter((x) => /^(success|failed)/.test(x)), [`success 400 ${LANDED}`, `failed 400 ${FAILED}`, `failed 0 ${UNSEEN}`]);
  assert(!writes.some((x) => x.startsWith("released three")), writes.join("; "));
});

Deno.test("one RPC can't be asked about stays as it is, and the others are closed", async () => {
  known = { [UNSEEN]: "down", [LANDED]: "SUCCESS" };
  const warn = console.warn;
  const warned: string[] = [];
  console.warn = (...args: unknown[]) => void warned.push(args.join(" "));
  try {
    const { settled, writes } = await run([{ id: "three", status: "reserved", tx_hash: UNSEEN }, { id: "one", status: "reserved", tx_hash: LANDED }]);
    assertEquals([settled, writes], [1, [`sent ${LANDED} one`, `success 400 ${LANDED}`]]);
    assert(warned.some((x) => x.includes("sponsorship three not closed this run")), warned.join("; "));
  } finally {
    console.warn = warn;
  }
});

Deno.test("the SQL test runs the job's own statement", async () => {
  const text = (await Deno.readTextFile(new URL("../sql/settle_sponsorships_test.sql", import.meta.url))).replace(/\s+/g, " ");
  assert(text.includes(OPEN.replace("?", "900")), "backend/tests/sql/settle_sponsorships_test.sql");
});
