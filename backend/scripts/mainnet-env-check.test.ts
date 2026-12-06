// Tests for mainnet-env-check.ts: a complete mainnet environment passes, each missing or wrong setting fails on its own
// line through the functions' own checks, and no line ever prints a secret.
import { assert, assertEquals } from "jsr:@std/assert@1";
import { Buffer } from "node:buffer";
import { Keypair } from "@stellar/stellar-sdk";
import { MAINNET_FUNCTION_ENV, main, mainnetEnvLines, MAINNET_CUSTODY } from "./mainnet-env-check.ts";
import { type Custody, parseCustody } from "./lib/custody.ts";

const kp = (n: number) => Keypair.fromRawEd25519Seed(Buffer.alloc(32, n));
const SPONSOR = kp(61);
const KEEPER = kp(62);
const TOKEN = "mainnet-check-token-".repeat(3);
const JWT = "mainnet-check-session-secret-".repeat(2);
const CRON = "mainnet-check-cron-secret-".repeat(2);
const SOROSWAP = "mainnet-check-soroswap-".repeat(2);

const GOOD: Record<string, string> = {
  LITE_NETWORK: "mainnet",
  LITE_DB_URL: "postgresql://lite_api@db.example.test:5432/postgres?sslmode=require",
  LITE_JWT_SECRET: JWT,
  LITE_CRON_SECRET: CRON,
  SPONSOR_SIGNER_URL: "https://sponsor-signer.example.test",
  SPONSOR_SIGNER_TOKEN: TOKEN,
  SPONSOR_PUBLIC_KEY: SPONSOR.publicKey(),
  KEEPER_SECRET: KEEPER.secret(),
  SOROSWAP_API_KEY: SOROSWAP,
  STELLAR_RPC_URL: "https://rpc.example.test/mainnet",
  LITE_ALERT_WEBHOOK: "https://alerts.example.test/hook",
};
const NAMES = [...new Set([...Object.keys(GOOD), ...MAINNET_FUNCTION_ENV.map((v) => v.name)])];

/** A mainnet custody file whose sponsor hot and keeper accounts are this test's keys. */
function custodyWith(sponsor: string | null, keeper: string | null): Custody {
  const single = (account: string | null) => ({ policy: "single-key", account, signers: [] });
  return parseCustody(JSON.stringify({
    format: "dyorhq-custody/1",
    network: "mainnet",
    roles: {
      admin: single(kp(71).publicKey()),
      guardian: single(kp(72).publicKey()),
      treasury: single(kp(73).publicKey()),
      sponsorHot: single(sponsor),
      keeper: single(keeper),
    },
  }), "mainnet");
}
const CUSTODY = custodyWith(SPONSOR.publicKey(), KEEPER.publicKey());

async function withEnv<T>(vars: Record<string, string | undefined>, fn: () => T | Promise<T>): Promise<T> {
  const before = Object.fromEntries(NAMES.map((k) => [k, Deno.env.get(k)]));
  try {
    for (const k of NAMES) Deno.env.delete(k);
    for (const [k, v] of Object.entries(vars)) if (v !== undefined) Deno.env.set(k, v);
    return await fn();
  } finally {
    for (const [k, v] of Object.entries(before)) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v);
  }
}

async function run(
  vars: Record<string, string | undefined>,
  custody: Custody = CUSTODY,
  args: string[] = [],
  fetcher?: typeof fetch,
): Promise<{ code: number; out: string[] }> {
  const out: string[] = [];
  const code = await withEnv(vars, () => main(args, (l) => out.push(l), { custody, fetcher }));
  for (const secret of [TOKEN, JWT, CRON, SOROSWAP, KEEPER.secret(), SPONSOR.secret()]) assert(!out.join("\n").includes(secret), "a line printed a secret");
  return { code, out };
}

const failing = (out: string[]) => out.filter((l) => l.startsWith("✗"));

Deno.test("a complete mainnet environment passes, one line per setting", async () => {
  const { code, out } = await run(GOOD);
  assertEquals(failing(out), []);
  assertEquals(code, 0);
  assert(out.includes(`✓ the sponsor signs through its signing service: sponsor-signer.example.test, sponsor ${SPONSOR.publicKey()}`));
  assert(out.includes(`✓ KEEPER_SECRET: keeper ${KEEPER.publicKey()}`));
});

Deno.test("each needed setting that is missing or wrong fails the check", async () => {
  const cases: [Record<string, string | undefined>, string][] = [
    [{ LITE_NETWORK: "testnet" }, "✗ LITE_NETWORK: must be mainnet"],
    [{ LITE_DB_URL: undefined }, "✗ LITE_DB_URL: LITE_DB_URL is not set"],
    [{ LITE_JWT_SECRET: undefined }, "✗ LITE_JWT_SECRET"],
    [{ LITE_CRON_SECRET: undefined }, "✗ LITE_CRON_SECRET: LITE_CRON_SECRET is not set"],
    [{ SPONSOR_SECRET: SPONSOR.secret() }, "✗ SPONSOR_SECRET: must not be set: remove it"],
    [{ SPONSOR_SIGNER_URL: undefined }, "✗ the sponsor signs through its signing service: SPONSOR_SIGNER_URL is not set"],
    [{ SPONSOR_SIGNER_URL: "http://sponsor-signer.example.test" }, "✗ the sponsor signs through its signing service: SPONSOR_SIGNER_URL must be https"],
    [{ SPONSOR_SIGNER_TOKEN: "short" }, "✗ the sponsor signs through its signing service: SPONSOR_SIGNER_TOKEN must be at least 32 characters"],
    [{ KEEPER_SECRET: undefined }, "✗ KEEPER_SECRET: KEEPER_SECRET is not set"],
    [{ KEEPER_SECRET: SPONSOR.secret() }, "✗ KEEPER_SECRET: the keeper's account is the sponsor's"],
    [{ SOROSWAP_API_KEY: undefined }, "✗ SOROSWAP_API_KEY: not set: swaps skip the Soroswap aggregator and its partner fee"],
    [{ SOROSWAP_API_KEY: "s".repeat(5) }, "✗ SOROSWAP_API_KEY: " + "SOROSWAP_API_KEY doesn't look like an API key"],
    [{ STELLAR_RPC_URL: undefined }, "✗ STELLAR_RPC_URL: not set: mainnet has no public RPC"],
    [{ STELLAR_RPC_URL: "" }, "✗ STELLAR_RPC_URL: not set: mainnet has no public RPC"],
  ];
  for (const [change, want] of cases) {
    const { code, out } = await run({ ...GOOD, ...change });
    assertEquals(code, 1, want);
    assert(failing(out).some((l) => l.startsWith(want)), `${want}: got ${failing(out).join(" | ")}`);
  }
});

Deno.test("the recommended settings are reported, never fatal", async () => {
  const { code, out } = await run({ ...GOOD, LITE_ALERT_WEBHOOK: undefined, LITE_SPONSOR_WATCH: "off" });
  assertEquals(code, 0);
  assertEquals(failing(out).length, 2);
  assert(failing(out).every((l) => l.endsWith("(reported only)")));
});

Deno.test("--list names every variable and checks nothing; anything else is usage", async () => {
  const out: string[] = [];
  assertEquals(await withEnv({}, () => main(["--list"], (l) => out.push(l))), 0);
  assertEquals(out.length, MAINNET_FUNCTION_ENV.length);
  assert(out.some((l) => l.startsWith("SPONSOR_SECRET (never)")));
  assertEquals(await main(["--network", "mainnet"], () => {}), 2);
  assertEquals(await main(["--list", "--health"], () => {}), 2);
  assertEquals(mainnetEnvLines(() => undefined).length, 1);
});

Deno.test("the sponsor and keeper addresses must be the custody file's sponsor hot and keeper accounts", async () => {
  const { out } = await run(GOOD);
  assert(out.includes(`✓ SPONSOR_PUBLIC_KEY is the custody file's sponsor hot account: ${SPONSOR.publicKey()}`));
  assert(out.includes(`✓ the keeper is the custody file's keeper account: ${KEEPER.publicKey()}`));
  const other = kp(81).publicKey();
  const cases: [Custody, string][] = [
    [custodyWith(other, KEEPER.publicKey()), `✗ SPONSOR_PUBLIC_KEY is the custody file's sponsor hot account: SPONSOR_PUBLIC_KEY is ${SPONSOR.publicKey()}, the custody file's sponsorHot.account is ${other}`],
    [custodyWith(SPONSOR.publicKey(), other), `✗ the keeper is the custody file's keeper account: KEEPER_SECRET's account is ${KEEPER.publicKey()}, the custody file's keeper.account is ${other}`],
    [custodyWith(null, KEEPER.publicKey()), "✗ SPONSOR_PUBLIC_KEY is the custody file's sponsor hot account: the custody file's sponsorHot.account is still a placeholder"],
    [custodyWith(SPONSOR.publicKey(), null), "✗ the keeper is the custody file's keeper account: the custody file's keeper.account is still a placeholder"],
  ];
  for (const [custody, want] of cases) {
    const { code, out } = await run(GOOD, custody);
    assertEquals(code, 1, want);
    assert(failing(out).includes(want), `${want}: got ${failing(out).join(" | ")}`);
  }
});

Deno.test("the repository's mainnet custody file is read and complete for the sponsor hot and keeper roles", async () => {
  const roles = new Map(MAINNET_CUSTODY.slots.map((slot) => [slot.role, slot.account]));
  assert(roles.get("sponsorHot")?.startsWith("G"));
  assert(roles.get("keeper")?.startsWith("G"));
});

Deno.test("--health: the signing service's public health check must name mainnet and SPONSOR_PUBLIC_KEY", async () => {
  const asked: string[] = [];
  const health = (status: number, body: unknown): typeof fetch => (async (input: string | URL | Request) => {
    asked.push(String(input instanceof Request ? input.url : input));
    return Response.json(body, { status });
  }) as typeof fetch;
  const label = "the signing service's health check names mainnet and SPONSOR_PUBLIC_KEY";
  const good = await run(GOOD, CUSTODY, ["--health"], health(200, { ok: true, network: "mainnet", sponsor: SPONSOR.publicKey() }));
  assertEquals(good.code, 0);
  assert(good.out.includes(`✓ ${label}: sponsor-signer.example.test, sponsor ${SPONSOR.publicKey()}`));
  assertEquals(asked, ["https://sponsor-signer.example.test/v1/health"]);
  const other = kp(82).publicKey();
  const cases: [typeof fetch, string][] = [
    [health(200, { ok: true, network: "mainnet", sponsor: other }), `✗ ${label}: sponsor-signer.example.test signs as ${other}, SPONSOR_PUBLIC_KEY is ${SPONSOR.publicKey()}`],
    [health(200, { ok: true, network: "testnet", sponsor: SPONSOR.publicKey() }), `✗ ${label}: sponsor-signer.example.test doesn't sign on mainnet`],
    [health(200, { ok: true, network: "mainnet", sponsor: "S-not-a-key" }), `✗ ${label}: sponsor-signer.example.test signs as an unreadable key, SPONSOR_PUBLIC_KEY is ${SPONSOR.publicKey()}`],
    [health(503, { error: "down" }), `✗ ${label}: sponsor-signer.example.test answered 503`],
    [(() => Promise.reject(new Error("offline"))) as typeof fetch, `✗ ${label}: sponsor-signer.example.test didn't answer`],
  ];
  for (const [fetcher, want] of cases) {
    const { code, out } = await run(GOOD, CUSTODY, ["--health"], fetcher);
    assertEquals(code, 1, want);
    assert(failing(out).includes(want), `${want}: got ${failing(out).join(" | ")}`);
  }
  // Without --health nothing is asked.
  asked.length = 0;
  await run(GOOD, CUSTODY, [], health(200, {}));
  assertEquals(asked, []);
});
