// The indexer's sponsor watch (lite-indexer/jobs/sponsor_watch.ts): on mainnet, or where LITE_SPONSOR_WATCH=on, it
// alerts on a low hot float, a day's spend near the ceiling, a run of failed or released sponsorships, and any change
// to the hot account's signers or thresholds (there is no sponsor vault); each alert is sent once while it holds, and
// never with a secret in it.
import { Keypair } from "@stellar/stellar-sdk";
import { assert, assertEquals } from "jsr:@std/assert@1";
import { fakeSql, setTestEnv, SPONSOR } from "../fixtures/routes/harness.ts";

setTestEnv();
const OTHER = Keypair.fromRawEd25519Seed(new Uint8Array(32).fill(52) as never).publicKey();
const WEBHOOK = "https://alerts.example/hook";
const { replaceSql } = await import("../../supabase/functions/_shared/db.ts");
const { alertsFor, sponsorWatch } = await import("../../supabase/functions/lite-indexer/jobs/sponsor_watch.ts");
type Watch = Exclude<Awaited<ReturnType<typeof sponsorWatch>>, { skipped: string }>;

interface Horizon {
  xlm: string;
  /** Entries the account's own reserves hold (its subentries) and the reserves it pays for others (its sponsorships). */
  subentries?: number;
  sponsoring?: number;
  signers: { key: string; weight: number }[];
  thresholds: [number, number, number];
}
let accounts: Record<string, Horizon | "missing" | "down"> = {};
let webhookStatus = 200;
const posted: { url: string; body: { text: string; content: string } }[] = [];

globalThis.fetch = (async (input: string | URL | Request, init?: RequestInit) => {
  const req = input instanceof Request ? input : new Request(String(input), init);
  const url = new URL(req.url);
  if (req.url === WEBHOOK) {
    posted.push({ url: req.url, body: await req.json() });
    return new Response("ok", { status: webhookStatus });
  }
  // The latest ledger's header: the network's base reserve, 0.5 XLM.
  if (url.host === "horizon-testnet.stellar.org" && url.pathname === "/ledgers") {
    return Response.json({ _links: {}, _embedded: { records: [{ sequence: 9, base_reserve_in_stroops: 5_000_000, base_fee_in_stroops: 100 }] } });
  }
  if (url.host !== "horizon-testnet.stellar.org" || !url.pathname.startsWith("/accounts/")) return new Response("offline", { status: 503 });
  const id = url.pathname.split("/")[2];
  const a = accounts[id] ?? "missing";
  if (a === "missing") return Response.json({ title: "Resource Missing", status: 404 }, { status: 404 });
  if (a === "down") return Response.json({ title: "Internal Server Error", status: 500 }, { status: 500 });
  return Response.json({
    id,
    account_id: id,
    sequence: "1",
    subentry_count: a.subentries ?? 0,
    num_sponsoring: a.sponsoring ?? 0,
    num_sponsored: 0,
    thresholds: { low_threshold: a.thresholds[0], med_threshold: a.thresholds[1], high_threshold: a.thresholds[2] },
    signers: a.signers.map((s) => ({ ...s, type: "ed25519_public_key" })),
    balances: [{ balance: a.xlm, buying_liabilities: "0.0000000", selling_liabilities: "0.0000000", asset_type: "native" }],
  });
}) as typeof fetch;

let lastResult: unknown = null;
/** The run recorded before lastResult, if any. */
let earlierResult: unknown = null;
let today = { spent: "0", refused: 0 };
replaceSql(fakeSql((q) => {
  if (q === "select to_regclass(?) is not null as present") return [{ present: true }];
  if (q.startsWith("select result from lite.job_runs where job = 'sponsor_watch' and ok")) {
    // The recorded runs, newest first; a query that asks for one that read the accounts skips a skipped run's.
    const runs = [lastResult, earlierResult].filter((r) => r !== null);
    const read = q.includes("result -> 'hot' is not null") ? runs.filter((r) => (r as Record<string, unknown>).hot) : runs;
    return read.length ? [{ result: read[0] }] : [];
  }
  if (q.startsWith("select coalesce(sum(coalesce(fee_charged, fee_reserved) + reserves)")) return [today];
  throw new Error(`unexpected query: ${q}`);
}));

const hotKeys = () => ({ xlm: "800.0000000", signers: [{ key: SPONSOR.publicKey(), weight: 1 }], thresholds: [0, 0, 0] as [number, number, number] });

/** Runs the watch with these variables set (undefined: unset), console.warn captured. */
async function run(vars: Record<string, string | undefined>): Promise<{ out: Awaited<ReturnType<typeof sponsorWatch>>; warnings: string[] }> {
  const all: Record<string, string | undefined> = { LITE_SPONSOR_WATCH: "on", LITE_ALERT_WEBHOOK: WEBHOOK, ...vars };
  const before = Object.fromEntries(Object.keys(all).map((k) => [k, Deno.env.get(k)]));
  const warnings: string[] = [];
  const warn = console.warn;
  console.warn = (...args: unknown[]) => warnings.push(args.join(" "));
  try {
    for (const [k, v] of Object.entries(all)) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v);
    const out = await sponsorWatch();
    return { out, warnings };
  } finally {
    console.warn = warn;
    for (const [k, v] of Object.entries(before)) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v);
  }
}

function reset() {
  accounts = { [SPONSOR.publicKey()]: hotKeys() };
  lastResult = null;
  earlierResult = null;
  today = { spent: "0", refused: 0 };
  webhookStatus = 200;
  posted.length = 0;
}

Deno.test("off on testnet unless LITE_SPONSOR_WATCH=on", async () => {
  reset();
  assertEquals((await run({ LITE_SPONSOR_WATCH: undefined })).out, { skipped: "LITE_SPONSOR_WATCH=off" });
  assertEquals(posted.length, 0);
});

Deno.test("all well: the accounts are read and recorded, nothing is sent", async () => {
  reset();
  const { out, warnings } = await run({});
  const w = out as Watch;
  assertEquals(w.alerts, []);
  assertEquals(w.sent, 0);
  // 800 XLM, 1 XLM of it the account's own two base reserves.
  assertEquals(w.hot, { address: SPONSOR.publicKey(), keys: { thresholds: [0, 0, 0], signers: [`${SPONSOR.publicKey()}:1`] }, xlm: "800.0000000", available: "799" });
  assertEquals("vault" in w, false);
  assertEquals(w.ceiling, "5000");
  assertEquals(warnings, []);
  assertEquals(posted.length, 0);
});

Deno.test("each alert is sent once while it holds, and again once it clears and comes back", async () => {
  reset();
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), xlm: "40.5000000" };
  today = { spent: String(4_100n * 10_000_000n), refused: 25 };
  const first = await run({});
  const w1 = first.out as Watch;
  assertEquals(w1.alerts.map((a) => a.key), ["float", "spend", "refusals"]);
  assertEquals(w1.sent, 3);
  assertEquals(posted.length, 1);
  const text = posted[0].body.text;
  assertEquals(posted[0].body.content, text);
  assert(text.startsWith("DyorHQ sponsor (testnet):\n"));
  assert(text.includes(`${SPONSOR.publicKey()} holds 40.5000000 XLM, 39.5 XLM of it free after its reserves, under 100 XLM`), text);
  assert(text.includes("4100 of the 5000 XLM daily ceiling"));
  assert(text.includes("25 sponsorships failed or were released in the last hour"));
  assertEquals(first.warnings.length, 3);
  assert(!text.includes(SPONSOR.secret()) && !text.includes(WEBHOOK));

  // Still low, still near the ceiling: logged, not sent again.
  lastResult = JSON.parse(JSON.stringify(w1));
  today = { spent: String(4_200n * 10_000_000n), refused: 3 };
  const second = (await run({})).out as Watch;
  assertEquals(second.alerts.map((a) => a.key), ["float", "spend"]);
  assertEquals(second.sent, 0);
  assertEquals(posted.length, 1);

  // Topped up, then low again: sent again.
  lastResult = JSON.parse(JSON.stringify(second));
  accounts[SPONSOR.publicKey()] = hotKeys();
  const third = (await run({})).out as Watch;
  assertEquals(third.alerts.map((a) => a.key), ["spend"]);
  lastResult = JSON.parse(JSON.stringify(third));
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), xlm: "1.0000000" };
  const fourth = (await run({})).out as Watch;
  assertEquals(fourth.sent, 1);
  assertEquals(posted.length, 2);
  assert(posted[1].body.text.includes("holds 1.0000000 XLM, 0 XLM of it free after its reserves"));
});

Deno.test("the float alert counts what the hot account can spend: the reserves its sponsorships hold aren't float", async () => {
  // 1,000 XLM, but 1,990 sponsored entries hold 995 XLM of it (0.5 XLM each), and its own two base reserves 1 XLM more:
  // 4 XLM to pay the next setups with.
  reset();
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), xlm: "1000.0000000", sponsoring: 1_990 };
  const w = (await run({})).out as Watch;
  assertEquals(w.alerts.map((alert) => alert.text), [
    `The sponsor's hot account ${SPONSOR.publicKey()} holds 1000.0000000 XLM, 4 XLM of it free after its reserves, under 100 XLM: top it up.`,
  ]);
  assertEquals(w.hot.available, "4");
  // Its own entries count too: 10 subentries hold 5 XLM.
  reset();
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), xlm: "105.0000000", subentries: 10 };
  const sub = (await run({})).out as Watch;
  assertEquals([sub.hot.available, sub.alerts.length], ["99", 1]);
  // Free XLM at the threshold is enough.
  reset();
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), xlm: "106.0000000", subentries: 10 };
  assertEquals(((await run({})).out as Watch).alerts, []);
});

Deno.test("a change to the hot account's signers or thresholds is alerted", async () => {
  reset();
  lastResult = JSON.parse(JSON.stringify((await run({})).out));
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), thresholds: [1, 1, 1], signers: [...hotKeys().signers, { key: OTHER, weight: 2 }] };
  const w = (await run({})).out as Watch;
  assertEquals(w.alerts.length, 1);
  assert(w.alerts[0].text.startsWith(`The sponsor's hot account ${SPONSOR.publicKey()} changed: was thresholds 0/0/0`));
  assert(w.alerts[0].text.includes("now thresholds 1/1/1"));
  assert(w.alerts[0].text.includes(`${OTHER}:2`));
  assertEquals(posted.length, 1);
  // The next run compares with what this one read: no change, no alert.
  lastResult = JSON.parse(JSON.stringify(w));
  assertEquals(((await run({})).out as Watch).alerts, []);
  // A hot account address that changed in the settings isn't a change of keys: the new account has no baseline, so it
  // is checked as on a first run, and its signer besides its own key (OTHER:2) is flagged.
  lastResult = { ...JSON.parse(JSON.stringify(w)), hot: { address: OTHER, keys: null, xlm: null }, baseline: { address: OTHER, keys: null } };
  const moved = (await run({})).out as Watch;
  assertEquals(kinds(moved), ["keys"]);
  assert(moved.alerts[0].text.includes(`has signers besides its own key: ${OTHER}:2`), moved.alerts[0].text);
  assert(!moved.alerts[0].text.includes("changed: was"), "never compared with the other account's keys");
});

Deno.test("a new hot account is checked as on a first run: its own key alone is quiet, any other signer is flagged and sent", async () => {
  // The last run watched another account (OTHER); the settings now name the sponsor's.
  reset();
  const other = { address: OTHER, keys: { thresholds: [0, 0, 0], signers: [`${OTHER}:1`] }, xlm: "500.0000000", available: "499" };
  lastResult = { hot: other, baseline: { address: OTHER, keys: other.keys }, alerts: [] };
  const quiet = (await run({})).out as Watch;
  assertEquals(quiet.alerts, []);
  assertEquals(quiet.baseline, { address: SPONSOR.publicKey(), keys: { thresholds: [0, 0, 0], signers: [`${SPONSOR.publicKey()}:1`] } });
  // The same switch to a hot account that another key can also sign for.
  reset();
  lastResult = { hot: other, baseline: { address: OTHER, keys: other.keys }, alerts: [] };
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), signers: [...hotKeys().signers, { key: OTHER, weight: 1 }] };
  const flagged = (await run({})).out as Watch;
  assertEquals(kinds(flagged), ["keys"]);
  assert(flagged.alerts[0].text.includes(`${SPONSOR.publicKey()} has signers besides its own key: ${OTHER}:1`), flagged.alerts[0].text);
  assertEquals([flagged.sent, posted.length], [1, 1]);
});

Deno.test("a hot account the network doesn't know is alerted; one Horizon can't read fails the run", async () => {
  reset();
  delete accounts[SPONSOR.publicKey()];
  const w = (await run({})).out as Watch;
  assertEquals(w.alerts.map((a) => a.key), ["float"]);
  assert(w.alerts[0].text.includes("doesn't exist on the network"));
  accounts[SPONSOR.publicKey()] = "down";
  let failed: unknown = null;
  try {
    await run({});
  } catch (err) {
    failed = err;
  }
  assert(failed instanceof Error && failed.message.startsWith(`couldn't read ${SPONSOR.publicKey()}`));
});

Deno.test("a new alert the webhook didn't take is sent again next run; without a webhook, alerts are logged", async () => {
  reset();
  today = { spent: "0", refused: 99 };
  webhookStatus = 500;
  const { out, warnings } = await run({});
  const w = out as Watch;
  assertEquals([w.sent, w.alerts], [0, []]);
  assert(warnings.some((l) => l === "sponsor_watch: the alert webhook answered 500"));
  assert(warnings.every((l) => !l.includes(WEBHOOK)));
  lastResult = JSON.parse(JSON.stringify(w));
  webhookStatus = 200;
  assertEquals(((await run({})).out as Watch).sent, 1);

  reset();
  today = { spent: "0", refused: 99 };
  const quiet = await run({ LITE_ALERT_WEBHOOK: undefined });
  assertEquals((quiet.out as Watch).alerts.map((a) => a.key), ["refusals"]);
  assertEquals(posted.length, 0);
  assert(quiet.warnings.some((l) => l.includes("99 sponsorships failed or were released")));
});

Deno.test("alertsFor: the thresholds are inclusive where they should be", () => {
  const hot = { address: SPONSOR.publicKey(), keys: { thresholds: [0, 0, 0] as [number, number, number], signers: [] }, xlm: "100.0000000" };
  const limits = { minXlm: 100, refusalAlert: 20 };
  assertEquals(alertsFor({ hot, spent: 799n, ceiling: 1000n, refusedLastHour: 19 }, null, limits), []);
  assertEquals(
    alertsFor({ hot: { ...hot, xlm: "99.9999999" }, spent: 800n, ceiling: 1000n, refusedLastHour: 20 }, null, limits).map((a) => a.key),
    ["float", "spend", "refusals"],
  );
  assertEquals(alertsFor({ hot, spent: 10n, ceiling: 0n, refusedLastHour: 0 }, null, limits), []);
});

/** What each alert is about, without the account and keys a keys alert names. */
const kinds = (w: Watch) => w.alerts.map((alert) => alert.key.split(":")[0]);

Deno.test("a change to the hot account's keys the webhook didn't take is sent again next run, until it is delivered", async () => {
  reset();
  lastResult = JSON.parse(JSON.stringify((await run({})).out));
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), signers: [...hotKeys().signers, { key: OTHER, weight: 1 }] };
  webhookStatus = 500;
  const failed = (await run({})).out as Watch;
  assertEquals([failed.sent, failed.alerts], [0, []]);
  assertEquals(posted.length, 1);
  // The change is held until the webhook takes it: the next run raises it again and sends it.
  lastResult = JSON.parse(JSON.stringify(failed));
  webhookStatus = 200;
  const resent = (await run({})).out as Watch;
  assertEquals(resent.sent, 1);
  assertEquals(kinds(resent), ["keys"]);
  assertEquals(posted.length, 2);
  assert(posted[1].body.text.includes(`${OTHER}:1`));
  // Delivered: nothing is held, and the keys haven't changed since, so the run after is quiet.
  lastResult = JSON.parse(JSON.stringify(resent));
  assertEquals(((await run({})).out as Watch).alerts, []);
  assertEquals(posted.length, 2);
});

Deno.test("a signer added and removed again while the webhook was down is still reported once it answers", async () => {
  // Run N-1 reads K1 (its own key).
  reset();
  lastResult = JSON.parse(JSON.stringify((await run({})).out));
  // Run N reads K2 (OTHER added); the webhook is down.
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), signers: [...hotKeys().signers, { key: OTHER, weight: 1 }] };
  webhookStatus = 503;
  const down = (await run({})).out as Watch;
  assertEquals([down.sent, posted.length], [0, 1]);
  // Run N+1 reads K1 again (OTHER removed), with the webhook up: the change to K2 is sent, and the change back.
  lastResult = JSON.parse(JSON.stringify(down));
  accounts[SPONSOR.publicKey()] = hotKeys();
  webhookStatus = 200;
  const up = (await run({})).out as Watch;
  assertEquals(posted.length, 2);
  const sent = posted[1].body.text;
  const k1 = `thresholds 0/0/0, signers ${SPONSOR.publicKey()}:1`;
  const k2 = `thresholds 0/0/0, signers ${[SPONSOR.publicKey(), OTHER].map((k) => `${k}:1`).sort().join(", ")}`;
  assert(sent.includes(`changed: was ${k1}, now ${k2}.`), sent);
  assert(sent.includes(`changed: was ${k2}, now ${k1}.`), sent);
  assertEquals([up.sent, kinds(up)], [2, ["keys", "keys"]]);
  // Delivered: nothing is held any more, and the run after is quiet.
  lastResult = JSON.parse(JSON.stringify(up));
  assertEquals(((await run({})).out as Watch).alerts, []);
  assertEquals(posted.length, 2);
});

Deno.test("the first run flags signers besides the hot account's own key; its own key alone is quiet", async () => {
  reset();
  assertEquals(((await run({})).out as Watch).alerts, []);
  reset();
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), signers: [...hotKeys().signers, { key: OTHER, weight: 1 }] };
  const w = (await run({})).out as Watch;
  assertEquals(kinds(w), ["keys"]);
  assert(w.alerts[0].text.includes(`${OTHER}:1`));
  assert(w.alerts[0].text.includes("besides its own key"));
  assertEquals(w.sent, 1);
  // Once sent it's the baseline: the next run, the same keys, is quiet.
  lastResult = JSON.parse(JSON.stringify(w));
  assertEquals(((await run({})).out as Watch).alerts, []);
});

Deno.test("a skipped run never becomes the baseline: the change after it is still compared with the last run that read the keys", async () => {
  reset();
  const read = JSON.parse(JSON.stringify((await run({})).out));
  // The watch was off for a run: its result holds no accounts, so it's never what the next run compares with.
  const skipped = (await run({ LITE_SPONSOR_WATCH: "off" })).out;
  assertEquals(skipped, { skipped: "LITE_SPONSOR_WATCH=off" });
  [lastResult, earlierResult] = [skipped, read];
  accounts[SPONSOR.publicKey()] = { ...hotKeys(), thresholds: [2, 2, 2] };
  const w = (await run({})).out as Watch;
  assertEquals(kinds(w), ["keys"]);
  assert(w.alerts[0].text.includes("now thresholds 2/2/2"));
});
