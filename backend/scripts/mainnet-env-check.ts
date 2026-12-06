// Checks the settings the mainnet functions (lite and lite-indexer) will run with, without printing a value (DyorHQ on
// Stellar, plan step 2). Read-only: it reads its own environment and nothing else, so run it against the file you
// would hand to `supabase secrets set --env-file`:
//
//   deno run --env-file=<mainnet env file> --allow-env --config backend/supabase/functions/deno.json \
//     backend/scripts/mainnet-env-check.ts
//   deno run --allow-env --config backend/supabase/functions/deno.json backend/scripts/mainnet-env-check.ts --list
//
// --health (with --allow-net) also asks the signing service's public GET /v1/health, which needs no token, and checks
// that it signs on mainnet as SPONSOR_PUBLIC_KEY: a service started with another key would refuse nothing here but
// sign as an account the custody file doesn't name.
//
// One ✓ or ✗ line per setting, through the functions' own checks (_shared/env.ts), so it fails exactly where they would
// refuse to start or to sign; the sponsor's and the keeper's addresses are also compared with the reviewed custody
// file (custody-mainnet.json). Exit 0 only when every needed line passes; the recommended ones are reported only.
// --list prints every variable by name, what it is and whether it is needed, and checks nothing.
import { Keypair } from "@stellar/stellar-sdk";
import { checkEnv, env } from "../supabase/functions/_shared/env.ts";
import custodyFile from "../supabase/functions/_shared/deployments/custody-mainnet.json" with { type: "json" };
import { type Custody, type CustodyRole, parseCustody } from "./lib/custody.ts";
import { isAccountKey } from "./lib/multisig.ts";
import { type CheckLine, renderCheck } from "./lib/preflight-v2.ts";
import { HEALTH_PATH } from "../supabase/functions/_shared/sponsor_protocol.ts";

/** The reviewed mainnet custody file (custody-mainnet.json): the sponsor and keeper addresses set here must be its
 *  sponsor hot and keeper accounts, so no other account signs for those roles. */
export const MAINNET_CUSTODY: Custody = parseCustody(JSON.stringify(custodyFile), "mainnet");

export const USAGE =
  "usage: mainnet-env-check.ts [--list | --health]\nRead-only: it reads its own environment (and with --health the signing service's public health check), prints no value, and never signs or sends.";

/** How long the signing service's health check gets. */
export const HEALTH_TIMEOUT_MS = 5_000;

export type Need = "needed" | "recommended" | "never";

/** Every variable the mainnet functions read that the owner sets, by name. Rate ceilings and other tuning have
 *  defaults (env.ts) and are checked, when set, by the last line. */
export const MAINNET_FUNCTION_ENV: { name: string; need: Need; what: string }[] = [
  { name: "LITE_NETWORK", need: "needed", what: "mainnet" },
  { name: "LITE_DB_URL", need: "needed", what: "the lite_api role's connection (TLS on); never SUPABASE_DB_URL" },
  { name: "LITE_JWT_SECRET", need: "needed", what: "signs the API's sessions: a new random value for mainnet, never testnet's" },
  { name: "LITE_CRON_SECRET", need: "needed", what: "signs pg_cron's calls to lite-indexer: the same value as the Vault secret lite_cron_secret" },
  { name: "SPONSOR_SIGNER_URL", need: "needed", what: "the sponsor signing service's https address (backend/sponsor-signer)" },
  { name: "SPONSOR_SIGNER_TOKEN", need: "needed", what: "the secret shared with the signing service (its SIGNER_TOKEN), 32 characters or more" },
  { name: "SPONSOR_PUBLIC_KEY", need: "needed", what: "the sponsor hot account's address (the custody file's sponsorHot account; the owner tops it up by hand)" },
  { name: "KEEPER_SECRET", need: "needed", what: "the keeper's key: its own account, never the sponsor's" },
  { name: "SOROSWAP_API_KEY", need: "needed", what: "the Soroswap aggregator API's key, with DyorHQ's partner fee set on it in Soroswap's console; unset, swaps skip the aggregator" },
  { name: "SPONSOR_SECRET", need: "never", what: "the sponsor's key lives only in its signing service on mainnet" },
  { name: "STELLAR_RPC_URL", need: "needed", what: "a provider's RPC for the API (https, key in the path only): mainnet has no public one" },
  { name: "SOROSWAP_RPS", need: "recommended", what: "the Soroswap plan's calls a second: 10 on Starter, 50 on Professional; unset, 1 (the Free plan's)" },
  { name: "LITE_ALERT_WEBHOOK", need: "recommended", what: "where the sponsor watch sends alerts (https); unset, they are only logged" },
  { name: "LITE_SPONSOR_WATCH", need: "recommended", what: "leave unset (on); off stops the sponsor alerts" },
];

type Env = (name: string) => string | undefined;

function check(label: string, needed: boolean, fn: () => string): CheckLine {
  try {
    return { ok: true, label, detail: fn(), needed };
  } catch (err) {
    return { ok: false, label, detail: err instanceof Error ? err.message : "failed", needed };
  }
}

/** That `address` (an env setting's account, null when it couldn't be read) is the custody file's account for `role`. */
function custodyMatch(custody: Custody, role: CustodyRole, setting: string, address: string | null): () => string {
  return () => {
    const account = custody.slots.find((slot) => slot.role === role)?.account ?? null;
    if (account === null) throw new Error(`the custody file's ${role}.account is still a placeholder`);
    if (address === null) throw new Error(`${setting} couldn't be read (its own line says why)`);
    if (address !== account) throw new Error(`${setting} is ${address}, the custody file's ${role}.account is ${account}`);
    return address;
  };
}

/** The lines for the environment as it is now (Deno.env, read through env.ts). `get` is only for the presence checks;
 *  no line carries a value but an address. The sponsor and keeper are compared with `custody`, the repository's mainnet
 *  custody file unless a test passes another. */
export function mainnetEnvLines(get: Env = (n) => Deno.env.get(n), custody: Custody = MAINNET_CUSTODY): CheckLine[] {
  const set = (name: string) => (get(name) ?? "").trim() !== "";
  const lines: CheckLine[] = [];
  const mainnet = get("LITE_NETWORK")?.trim() === "mainnet";
  lines.push({ ok: mainnet, label: "LITE_NETWORK", detail: mainnet ? "mainnet" : "must be mainnet", needed: true });
  if (!mainnet) return lines;
  lines.push(check("LITE_DB_URL", true, () => {
    void env.dbUrl;
    return "set, TLS on";
  }));
  lines.push(check("LITE_JWT_SECRET", true, () => {
    void env.jwtSecret;
    return "set";
  }));
  lines.push(check("LITE_CRON_SECRET", true, () => {
    if (!env.cronSecret) throw new Error("LITE_CRON_SECRET is not set: the indexer refuses every call");
    return "set";
  }));
  lines.push({ ok: !set("SPONSOR_SECRET"), label: "SPONSOR_SECRET", detail: set("SPONSOR_SECRET") ? "must not be set: remove it" : "not set", needed: true });
  let sponsor: string | null = null;
  lines.push(check("the sponsor signs through its signing service", true, () => {
    const s = env.sponsorSigning;
    if (s.kind !== "remote") throw new Error("SPONSOR_SIGNER_URL is not set");
    sponsor = s.publicKey;
    return `${new URL(s.url).host}, sponsor ${s.publicKey}`;
  }));
  lines.push(check("SPONSOR_PUBLIC_KEY is the custody file's sponsor hot account", true, custodyMatch(custody, "sponsorHot", "SPONSOR_PUBLIC_KEY", sponsor)));
  let keeper: string | null = null;
  lines.push(check("KEEPER_SECRET", true, () => {
    const key = Keypair.fromSecret(env.keeperSecret).publicKey();
    if (key === sponsor) throw new Error("the keeper's account is the sponsor's: give the keeper an account of its own");
    keeper = key;
    return `keeper ${key}`;
  }));
  lines.push(check("the keeper is the custody file's keeper account", true, custodyMatch(custody, "keeper", "KEEPER_SECRET's account", keeper)));
  lines.push(check("SOROSWAP_API_KEY", true, () => {
    if (!env.soroswapApiKey) throw new Error("not set: swaps skip the Soroswap aggregator and its partner fee");
    return "set";
  }));
  lines.push(check("STELLAR_RPC_URL", true, () => {
    if (!set("STELLAR_RPC_URL") || !env.network.rpcUrl) throw new Error("not set: mainnet has no public RPC, so every RPC route would fail");
    return "set, https";
  }));
  lines.push(check("LITE_ALERT_WEBHOOK", false, () => {
    if (!env.alertWebhook) throw new Error("not set: sponsor alerts are only logged");
    return "set, https";
  }));
  lines.push(check("LITE_SPONSOR_WATCH", false, () => {
    if (!env.sponsorWatchEnabled) throw new Error("off: no sponsor alerts");
    return "on";
  }));
  lines.push(check("every other setting the functions check at start", true, () => {
    checkEnv({ sessions: true });
    return "ok";
  }));
  return lines;
}

/** The signing service's public health check (GET /v1/health, no token) names mainnet and SPONSOR_PUBLIC_KEY. */
export async function healthLine(fetcher: typeof fetch = fetch): Promise<CheckLine> {
  const label = "the signing service's health check names mainnet and SPONSOR_PUBLIC_KEY";
  const fail = (detail: string): CheckLine => ({ ok: false, label, detail, needed: true });
  let signing;
  try {
    signing = env.sponsorSigning;
  } catch {
    return fail("the signing service's settings couldn't be read (their own line says why)");
  }
  if (signing.kind !== "remote") return fail("SPONSOR_SIGNER_URL is not set");
  const host = new URL(signing.url).host;
  try {
    const res = await fetcher(`${signing.url}${HEALTH_PATH}`, { signal: AbortSignal.timeout(HEALTH_TIMEOUT_MS), redirect: "error" });
    const body = await res.json().catch(() => null) as { network?: unknown; sponsor?: unknown } | null;
    if (!res.ok || !body) return fail(`${host} answered ${res.status}`);
    // Only what is known to be safe is quoted back: a network name DyorHQ uses, an address.
    if (body.network !== "mainnet") return fail(`${host} doesn't sign on mainnet`);
    if (body.sponsor !== signing.publicKey) {
      return fail(`${host} signs as ${isAccountKey(body.sponsor) ? body.sponsor : "an unreadable key"}, SPONSOR_PUBLIC_KEY is ${signing.publicKey}`);
    }
    return { ok: true, label, detail: `${host}, sponsor ${signing.publicKey}`, needed: true };
  } catch {
    return fail(`${host} didn't answer`);
  }
}

export async function main(
  args: string[],
  out: (line: string) => void = console.log,
  opts: { custody?: Custody; fetcher?: typeof fetch } = {},
): Promise<number> {
  if (args.includes("--help") || args.some((a) => a !== "--list" && a !== "--health") || args.length > 1) {
    out(USAGE);
    return args.includes("--help") ? 0 : 2;
  }
  if (args.includes("--list")) {
    for (const v of MAINNET_FUNCTION_ENV) out(`${v.name} (${v.need}): ${v.what}`);
    return 0;
  }
  const lines = mainnetEnvLines(undefined, opts.custody ?? MAINNET_CUSTODY);
  if (args.includes("--health") && lines[0].ok) lines.push(await healthLine(opts.fetcher));
  for (const l of lines) out(renderCheck(l));
  return lines.every((l) => l.ok || !l.needed) ? 0 : 1;
}

if (import.meta.main) Deno.exit(await main(Deno.args));
