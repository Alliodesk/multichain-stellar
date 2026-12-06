// Tests for custody.ts: the custody files' form, the rules between roles, that every mainnet role is a single key (the
// multisig policies are parked, testnet's rehearsal only), and that the files in the repository hold exactly the
// owner's mainnet accounts and testnet's v2 role accounts.
import { assertEquals, assertFalse, assertStringIncludes, assertThrows } from "jsr:@std/assert@1";
import { Buffer } from "node:buffer";
import { Keypair } from "@stellar/stellar-sdk";
import {
  allowedPolicies,
  type Custody,
  custodyErrors,
  custodyPath,
  CUSTODY_ROLES,
  type CustodyRole,
  type CustodySlot,
  NETWORK_ROLES,
  parseCustody,
  requireComplete,
} from "./custody.ts";

const repo = new URL("../../../", import.meta.url).pathname;
const kp = (n: number) => Keypair.fromRawEd25519Seed(Buffer.alloc(32, n)).publicKey();
const keys = (from: number) => [kp(from), kp(from + 1), kp(from + 2)];

/** A complete mainnet file that keeps every rule: each role its own single-key account. */
function mainnet() {
  return {
    format: "dyorhq-custody/1",
    network: "mainnet",
    roles: {
      admin: { policy: "single-key", account: kp(1), signers: [] as string[] },
      guardian: { policy: "single-key", account: kp(2), signers: [] as string[] },
      treasury: { policy: "single-key", account: kp(3), signers: [] as string[] },
      sponsorHot: { policy: "single-key", account: kp(5), signers: [] as string[] },
      keeper: { policy: "single-key", account: kp(6), signers: [] as string[] },
    },
  };
}

/** Parked: a testnet file that rehearses the multisig tooling, its three roles each a 2-of-3 of its own keys. */
function testnetMultisig() {
  return {
    format: "dyorhq-custody/1",
    network: "testnet",
    roles: {
      admin: { policy: "2-of-3", account: kp(1), signers: keys(10) },
      guardian: { policy: "2-of-3", account: kp(2), signers: keys(20) },
      treasury: { policy: "2-of-3", account: kp(3), signers: keys(30) },
    },
  };
}
const parse = (f: unknown, network: "mainnet" | "testnet" = "mainnet"): Custody => parseCustody(JSON.stringify(f), network);
const errorsOf = (mutate: (f: ReturnType<typeof testnetMultisig>) => void) => {
  const f = testnetMultisig();
  mutate(f);
  return custodyErrors(parse(f, "testnet")).join("\n");
};

/** Testnet's v2 role accounts, as the testnet deployment file names them. */
async function testnetRoles(): Promise<Record<string, string>> {
  const d = JSON.parse(await Deno.readTextFile(`${repo}backend/supabase/functions/_shared/deployments/testnet-v2.json`));
  assertEquals(d.roles.launchpadGuardian, d.roles.momentsGuardian);
  return { admin: d.roles.admin, guardian: d.roles.launchpadGuardian, treasury: d.roles.treasury };
}

/** The mainnet accounts the owner sent (2026-12-05): one single-key account per function, no sponsor vault. */
const OWNER_MAINNET: Record<string, string | null> = {
  admin: "GCNORDLUEAMRREWXV35ZF2LZC22SOTTF45V334DCVB5GPT5LVD37LSBK",
  guardian: "GA2AYDEI3CM6NNHDXUSM3XU3OPMTSJHYLMFSS7RMW2H66YIW7N5A62O2",
  treasury: "GDHIVVDS3R6PLVTXESN2MUAG4XUQWPTVP2LC63PX6ASEEND2J3LO2UXE",
  sponsorHot: "GA6UYY5UHSDBINVDE2S2SAWQEVNGWTMTGBMXXRX2Z6UZBUMEWEGYJWVK",
  keeper: "GA4VRJU4MMLHFNS3VIYGDRPLKOHG5HXWCNN2RSNWUTDOZXARV3AWWV5U",
};

Deno.test("the mainnet custody file holds exactly the owner's accounts, one single key per function, and nothing invented", async () => {
  const c = parseCustody(await Deno.readTextFile(custodyPath(repo, "mainnet")), "mainnet");
  assertEquals(c.slots.map((s) => s.role), NETWORK_ROLES.mainnet);
  assertEquals(Object.fromEntries(c.slots.map((s) => [s.role, s.account])), OWNER_MAINNET);
  for (const s of c.slots) {
    assertEquals(s.policy, "single-key", s.role);
    assertEquals([s.signers, s.hot], [[], null], s.role);
  }
  assertEquals(c.empty, []);
  assertEquals(custodyErrors(c), []);
  requireComplete(c);
});

Deno.test("the testnet custody file holds testnet's v2 role accounts, one single key each, and nothing invented", async () => {
  const c = parseCustody(await Deno.readTextFile(custodyPath(repo, "testnet")), "testnet");
  assertEquals(c.slots.map((s) => s.role), NETWORK_ROLES.testnet);
  assertEquals(Object.fromEntries(c.slots.map((s) => [s.role, s.account])), await testnetRoles());
  for (const s of c.slots) {
    assertEquals(s.policy, "single-key", s.role);
    assertEquals([s.signers, s.hot], [[], null], s.role);
  }
  assertEquals(c.empty, []);
  assertEquals(custodyErrors(c), []);
  requireComplete(c);
});

Deno.test("single-key is every role's default, and the only policy a mainnet role may have", () => {
  for (const role of Object.keys(CUSTODY_ROLES) as CustodyRole[]) {
    assertEquals(CUSTODY_ROLES[role].policies[0], "single-key", role);
    assertEquals(allowedPolicies(role, "mainnet"), ["single-key"], role);
  }
  // A mainnet file with a multisig role is refused: those policies are parked for later.
  const multi = mainnet() as any;
  multi.roles.treasury = { policy: "2-of-3", account: kp(3), signers: keys(30) };
  assertThrows(() => parse(multi), Error, 'treasury.policy must be "single-key": every mainnet role is a single key, and "2-of-3" is parked for later');
  const hot = mainnet() as any;
  hot.roles.sponsorHot = { policy: "hot-with-owners", account: kp(5), signers: keys(40), hot: kp(50) };
  assertThrows(() => parse(hot), Error, 'sponsorHot.policy must be "single-key": every mainnet role is a single key, and "hot-with-owners" is parked for later');
  // Testnet may still rehearse the parked multisig tooling.
  assertEquals(allowedPolicies("admin", "testnet"), ["single-key", "2-of-3"]);
  assertEquals(parse(testnetMultisig(), "testnet").slots.map((s) => s.policy), ["2-of-3", "2-of-3", "2-of-3"]);
});

Deno.test("mainnet has no sponsor vault role", () => {
  const f = mainnet() as any;
  f.roles.sponsorVault = { policy: "2-of-3", account: kp(4), signers: keys(60) };
  assertThrows(() => parse(f), Error, "roles mainnet doesn't have: sponsorVault");
});

Deno.test("a complete file that keeps every rule parses and gives every role's spec", () => {
  const c = parse(mainnet());
  assertEquals(c.empty, []);
  assertEquals(custodyErrors(c), []);
  const specs = requireComplete(c);
  for (const s of specs.values()) assertEquals([s.policy, s.signers, s.hot], ["single-key", [], undefined]);
  assertEquals(specs.get("treasury")?.account, kp(3));
  // Parked: testnet's multisig rehearsal gives each role its three signers.
  const t = requireComplete(parse(testnetMultisig(), "testnet"));
  assertEquals(t.get("admin")?.policy, "2-of-3");
  assertEquals(t.get("guardian")?.signers, keys(20));
});

Deno.test("parseCustody refuses a wrong format, network, role set or policy, and never echoes a bad value", () => {
  const f = mainnet();
  assertThrows(() => parse({ ...f, format: "x" }), Error, "format isn't dyorhq-custody/1");
  assertThrows(() => parse(f, "testnet"), Error, "it is for mainnet, not testnet");
  assertThrows(() => parseCustody("{", "mainnet"), Error, "not valid JSON");
  const extra = mainnet() as any;
  extra.roles.platform = { policy: "2-of-3", account: null, signers: [null, null, null] };
  assertThrows(() => parse(extra), Error, "roles mainnet doesn't have: platform");
  const missing = mainnet() as any;
  delete missing.roles.keeper;
  assertThrows(() => parse(missing), Error, "the keeper role is missing");
  // Only the policies a role allows: nothing is a "1-of-1" or a made-up shape.
  const madeUp = mainnet() as any;
  madeUp.roles.admin.policy = "1-of-1";
  assertThrows(() => parse(madeUp), Error, 'admin.policy must be "single-key"');
  const madeUpTestnet = testnetMultisig() as any;
  madeUpTestnet.roles.admin.policy = "1-of-1";
  assertThrows(() => parse(madeUpTestnet, "testnet"), Error, 'admin.policy must be "single-key" or "2-of-3"');
  const two = testnetMultisig() as any;
  two.roles.treasury.signers = keys(30).slice(0, 2);
  assertThrows(() => parse(two, "testnet"), Error, "treasury.signers must list 3 keys");
  const field = mainnet() as any;
  field.roles.guardian.secret = "x";
  assertThrows(() => parse(field), Error, "fields a custody file doesn't use: secret");
  const keeperSigners = mainnet() as any;
  keeperSigners.roles.keeper.signers = [kp(7)];
  assertThrows(() => parse(keeperSigners), Error, "keeper is a single key: it lists no signers");
  // A seed pasted in by mistake: refused, and its value is in no message.
  const seed = Keypair.random().secret();
  const pasted = mainnet() as any;
  pasted.roles.admin.account = seed;
  const e = assertThrows(() => parse(pasted), Error, "admin.account isn't a Stellar public key");
  assertFalse(e.message.includes(seed));
  const pastedSigner = testnetMultisig() as any;
  pastedSigner.roles.admin.signers[1] = seed;
  const e2 = assertThrows(() => parse(pastedSigner, "testnet"), Error, "admin.signers[2] isn't a Stellar public key");
  assertFalse(e2.message.includes(seed));
});

Deno.test("custodyErrors on single keys: each role its own account, the keeper's key signs for nothing else", () => {
  const shared = mainnet();
  shared.roles.treasury.account = kp(1);
  assertStringIncludes(custodyErrors(parse(shared)).join(), "treasury and admin are the same account");
  const keeperTwice = mainnet();
  keeperTwice.roles.keeper.account = kp(5);
  assertStringIncludes(custodyErrors(parse(keeperTwice)).join(), "keeper and sponsorHot are the same account");
  // A single key lists no signers, and a single-key sponsor hot account has no hot key.
  const withSigners = mainnet();
  withSigners.roles.admin.signers = keys(10);
  assertThrows(() => parse(withSigners), Error, "admin is a single key: it lists no signers");
  const withHot = mainnet() as any;
  withHot.roles.sponsorHot.hot = kp(50);
  assertThrows(() => parse(withHot), Error, "sponsorHot has no hot key");
});

Deno.test("parked multisig rules: roles share no account, the guardian's keys are none of the admin's", () => {
  assertStringIncludes(errorsOf((f) => (f.roles.treasury.account = kp(1))), "treasury and admin are the same account");
  assertStringIncludes(errorsOf((f) => (f.roles.guardian.signers[0] = kp(10))), `the guardian shares ${kp(10)} with the admin`);
  assertStringIncludes(errorsOf((f) => (f.roles.admin.signers[0] = kp(3))), `admin is signed by ${kp(3)}, which is the treasury account`);
  assertStringIncludes(errorsOf((f) => (f.roles.admin.signers[2] = kp(10))), "admin: the key");
  assertStringIncludes(errorsOf((f) => (f.roles.admin.signers[2] = kp(1))), "admin: the account");
  // A mix works on testnet: a multisig treasury beside single-key roles, but a role's key can't be another's account.
  const mixed = testnetMultisig() as any;
  for (const [role, n] of [["admin", 1], ["guardian", 2]] as const) mixed.roles[role] = { policy: "single-key", account: kp(n), signers: [] };
  assertEquals(custodyErrors(parse(mixed, "testnet")), []);
  mixed.roles.treasury.signers[0] = kp(1);
  assertStringIncludes(custodyErrors(parse(mixed, "testnet")).join(), `treasury is signed by ${kp(1)}, which is the admin account`);
});

Deno.test("parked multisig rules: the keeper's and the sponsor hot key sign for no other role", () => {
  // No file may hold these shapes today (mainnet is single-key only, testnet has no keeper or sponsor role): the
  // rules are checked on the parsed form directly, so they hold when multisig comes back.
  const slot = (role: CustodyRole, policy: CustodySlot["policy"], account: string, signers: string[] = [], hot: string | null = null): CustodySlot =>
    ({ role, policy, account, signers, hot });
  const custody = (treasurySigners: string[], hot: string): Custody => ({
    network: "mainnet",
    empty: [],
    slots: [
      slot("admin", "2-of-3", kp(1), keys(10)),
      slot("guardian", "2-of-3", kp(2), keys(20)),
      slot("treasury", "2-of-3", kp(3), treasurySigners),
      slot("sponsorHot", "hot-with-owners", kp(5), keys(40), hot),
      slot("keeper", "single-key", kp(6)),
    ],
  });
  assertEquals(custodyErrors(custody(keys(30), kp(50))), []);
  assertStringIncludes(custodyErrors(custody([kp(30), kp(31), kp(6)], kp(50))).join(), `the keeper's key ${kp(6)} also signs for treasury`);
  assertStringIncludes(custodyErrors(custody(keys(30), kp(30))).join(), `the sponsor hot key ${kp(30)} also signs for treasury`);
});

Deno.test("custodyErrors ignores placeholders; requireComplete names every one", () => {
  const f = mainnet() as any;
  f.roles.treasury.account = null;
  f.roles.keeper.account = null;
  const c = parse(f);
  assertEquals(custodyErrors(c), []);
  assertEquals(c.empty, ["treasury.account", "keeper.account"]);
  const e = assertThrows(() => requireComplete(c), Error);
  for (const p of c.empty) assertStringIncludes(e.message, `${p} is still a placeholder`);
  // Parked: a multisig signer still to come is a placeholder too.
  const t = testnetMultisig() as any;
  t.roles.guardian.signers[1] = null;
  assertEquals(parse(t, "testnet").empty, ["guardian.signers[2]"]);
});
