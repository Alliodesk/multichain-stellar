// Every 10 minutes, on mainnet (LITE_SPONSOR_WATCH; DyorHQ on Stellar, plan step 2): watches the sponsor and sends an
// alert to LITE_ALERT_WEBHOOK, when set, for each of these that is new since the last run:
//   - float: the hot account can spend less than LITE_SPONSOR_MIN_XLM (its balance less the reserves its own entries
//     and every account it sponsors hold), or Horizon doesn't know it;
//   - spend: today's sponsorships (fees and reserves, lite.sponsorships) passed 80% of LITE_SPONSOR_DAILY_CEILING;
//   - refusals: LITE_SPONSOR_REFUSAL_ALERT or more sponsorships failed or were released in the last hour;
//   - keys: the hot account's signers or thresholds changed since the last run that read them, or, with no run before
//     it to compare with, the hot account has signers besides its own key. A change nobody planned is someone else
//     holding the account.
// There is no sponsor vault: the owner tops the hot account up by hand, so the float alert is the cue to do it.
// Every alert is logged too. An alert that still holds is sent again only once it has cleared and come back, so a low
// float is one message, not one every 10 minutes. The run's result (lite.job_runs) keeps the accounts' signers and
// thresholds and the alerts it raised, which is what the next run compares with, and any change of keys the webhook
// didn't take, which the next run sends again. Nothing sent or logged holds a secret:
// accounts by address, amounts in XLM, the webhook never quoted.
import { sql, tableExists } from "../../_shared/db.ts";
import { env } from "../../_shared/env.ts";
import { baseReserve, xlmPosition } from "../../_shared/fees.ts";
import { errorText } from "../../_shared/http.ts";
import { fromStroops, horizon, sponsorAddress } from "../../_shared/stellar.ts";

/** Who may sign for an account, and how much each operation needs. */
export interface Keys {
  thresholds: [number, number, number];
  /** key:weight, sorted. */
  signers: string[];
}

export interface AccountRead {
  address: string;
  /** Null: Horizon doesn't know the account. */
  keys: Keys | null;
  /** XLM, as a decimal; null when Horizon doesn't know the account. */
  xlm: string | null;
  /** The XLM it can spend, as a decimal: its balance less the minimum balance its own entries and the entries it
   *  sponsors hold back, and less what its offers have on sale (fees.ts xlmPosition). Each sponsored setup holds
   *  reserves on the hot account, so the float is this, not the balance. Null when Horizon doesn't know the account. */
  available?: string | null;
}

export interface Alert {
  /** What the alert is about, stable while it holds: compared with the last run's to tell a new alert. */
  key: string;
  text: string;
}

/** The hot account's signers and thresholds that the next run compares with. */
export interface Baseline {
  address: string;
  keys: Keys | null;
}

export interface SponsorWatch {
  hot: AccountRead;
  /** What the next run compares the keys with: this run's read. */
  baseline: Baseline | null;
  /** Changes of keys the webhook didn't take: carried into the next run and sent again until it takes them, so a
   *  change made and undone again while the webhook was down is still reported. */
  pendingKeys?: Alert[];
  /** Today's fees and reserves, in XLM, and the ceiling. */
  spent: string;
  ceiling: string;
  refusedLastHour: number;
  /** The alerts that hold and were raised: sent, or logged where no webhook is set. */
  alerts: Alert[];
  /** How many new alerts were sent to the webhook (0 when none is set or it failed). */
  sent: number;
}

/** At what share of the daily ceiling today's spend alerts. */
export const SPEND_ALERT_PCT = 80n;
/** How long the webhook gets. */
export const WEBHOOK_TIMEOUT_MS = 5_000;

async function readAccount(address: string): Promise<AccountRead> {
  let a: any;
  try {
    a = await horizon().loadAccount(address);
  } catch (err: any) {
    if (err?.response?.status === 404 || String(err).includes("Not Found")) return { address, keys: null, xlm: null };
    throw new Error(`couldn't read ${address}: ${errorText(err, 120) || "Horizon's answer couldn't be read"}`);
  }
  const t = a.thresholds ?? {};
  const signers = ((a.signers ?? []) as { key: string; weight: number }[]).map((s) => `${s.key}:${s.weight}`).sort();
  const native = ((a.balances ?? []) as { asset_type: string; balance: string; selling_liabilities?: string }[]).find((b) => b.asset_type === "native");
  const position = xlmPosition({
    balance: stroops(native?.balance ?? "0"),
    sellingLiabilities: stroops(native?.selling_liabilities ?? "0"),
    subentries: Number(a.subentry_count ?? 0),
    sponsoring: Number(a.num_sponsoring ?? 0),
    sponsored: Number(a.num_sponsored ?? 0),
  }, await baseReserve());
  return {
    address,
    keys: { thresholds: [Number(t.low_threshold ?? 0), Number(t.med_threshold ?? 0), Number(t.high_threshold ?? 0)], signers },
    xlm: native?.balance ?? "0",
    available: fromStroops(position.spendable),
  };
}

const sameKeys = (a: Keys | null, b: Keys | null) => JSON.stringify(a) === JSON.stringify(b);
const describe = (k: Keys | null) => (k ? `thresholds ${k.thresholds.join("/")}, signers ${k.signers.join(", ") || "none"}` : "no account");
const stroops = (xlm: string) => {
  const [whole, frac = ""] = xlm.split(".");
  return BigInt(whole) * 10_000_000n + BigInt((frac + "0000000").slice(0, 7));
};

/** The last recorded run's result that read the accounts, if any: a skipped run (LITE_SPONSOR_WATCH=off) read none,
 *  so it's never what this run compares with. */
async function lastRun(): Promise<Partial<SponsorWatch> | null> {
  if (!(await tableExists("lite.job_runs"))) return null;
  const rows = await sql()`select result from lite.job_runs where job = 'sponsor_watch' and ok and result -> 'hot' is not null order by started_at desc limit 1`;
  const result = rows[0]?.result;
  return result && typeof result === "object" ? result as Partial<SponsorWatch> : null;
}

/** The keys the last run left to compare with: its baseline, or what it read (a result from before baselines were
 *  recorded). */
function baselineOf(last: Partial<SponsorWatch> | null): Baseline | null {
  if (!last) return null;
  if ("baseline" in last) return last.baseline ?? null;
  return last.hot ? { address: last.hot.address, keys: last.hot.keys } : null;
}

/** What the alerts are, from what this run read and what the last one recorded. */
export function alertsFor(
  now: { hot: AccountRead; spent: bigint; ceiling: bigint; refusedLastHour: number },
  last: Partial<SponsorWatch> | null,
  limits: { minXlm: number; refusalAlert: number },
): Alert[] {
  const alerts: Alert[] = [];
  const hot = now.hot;
  if (hot.keys === null) alerts.push({ key: "float", text: `The sponsor's hot account ${hot.address} doesn't exist on the network: sponsored setups will fail.` });
  else if (stroops(hot.available ?? hot.xlm ?? "0") < BigInt(limits.minXlm) * 10_000_000n) {
    const free = hot.available == null ? "" : `, ${hot.available} XLM of it free after its reserves`;
    alerts.push({ key: "float", text: `The sponsor's hot account ${hot.address} holds ${hot.xlm} XLM${free}, under ${limits.minXlm} XLM: top it up.` });
  }
  if (now.ceiling > 0n && now.spent * 100n >= now.ceiling * SPEND_ALERT_PCT) {
    alerts.push({ key: "spend", text: `Today's sponsorships have committed ${fromStroops(now.spent)} of the ${fromStroops(now.ceiling)} XLM daily ceiling.` });
  }
  if (now.refusedLastHour >= limits.refusalAlert) {
    alerts.push({ key: "refusals", text: `${now.refusedLastHour} sponsorships failed or were released in the last hour.` });
  }
  const before = baselineOf(last);
  if (before && before.address === hot.address) {
    if (!sameKeys(before.keys, hot.keys)) {
      alerts.push({
        key: `keys:${hot.address}:${describe(hot.keys)}`,
        text: `The sponsor's hot account ${hot.address} changed: was ${describe(before.keys)}, now ${describe(hot.keys)}. If nobody planned this, act now.`,
      });
    }
  } else if (hot.keys) {
    // No baseline for this account yet (the first run, or a new hot account): the hot account is a single key, so any
    // signer besides its own key is flagged rather than taken as the baseline.
    const others = hot.keys.signers.filter((s) => !s.startsWith(`${hot.address}:`));
    if (others.length > 0) {
      alerts.push({
        key: `keys:${hot.address}:${describe(hot.keys)}`,
        text: `The sponsor's hot account ${hot.address} has signers besides its own key: ${others.join(", ")} (${describe(hot.keys)}). If nobody planned this, act now.`,
      });
    }
  }
  return alerts;
}

async function send(webhook: string, alerts: Alert[]): Promise<boolean> {
  const text = `DyorHQ sponsor (${env.network.name}):\n${alerts.map((a) => `- ${a.text}`).join("\n")}`;
  try {
    const res = await fetch(webhook, {
      method: "POST",
      headers: { "content-type": "application/json" },
      // Slack reads `text`, Discord `content`.
      body: JSON.stringify({ text, content: text }),
      signal: AbortSignal.timeout(WEBHOOK_TIMEOUT_MS),
      redirect: "error",
    });
    await res.body?.cancel();
    if (!res.ok) console.warn(`sponsor_watch: the alert webhook answered ${res.status}`);
    return res.ok;
  } catch (err) {
    console.warn(`sponsor_watch: the alert webhook didn't answer: ${errorText(err, 120)}`);
    return false;
  }
}

export async function sponsorWatch(): Promise<SponsorWatch | { skipped: string }> {
  if (!env.sponsorWatchEnabled) return { skipped: "LITE_SPONSOR_WATCH=off" };
  const [hot, last] = await Promise.all([readAccount(sponsorAddress()), lastRun()]);
  const [today] = await sql()`
    select coalesce(sum(coalesce(fee_charged, fee_reserved) + reserves) filter (
             where day = (now() at time zone 'utc')::date and status <> 'released'), 0)::text as spent,
           (count(*) filter (where status in ('failed', 'released') and updated_at > now() - interval '1 hour'))::int as refused
      from lite.sponsorships
     where day >= (now() at time zone 'utc')::date - 1`;
  const spent = BigInt(today?.spent ?? "0");
  const ceiling = env.sponsorDailyCeiling;
  const refusedLastHour = Number(today?.refused ?? 0);
  const alerts = alertsFor({ hot, spent, ceiling, refusedLastHour }, last, { minXlm: env.sponsorMinXlm, refusalAlert: env.sponsorRefusalAlert });
  const held = Array.isArray(last?.pendingKeys) ? last.pendingKeys : [];
  alerts.push(...held.filter((p) => !alerts.some((alert) => alert.key === p.key)));
  for (const a of alerts) console.warn(`sponsor_watch: ${a.text}`);
  const before = new Set((last?.alerts ?? []).map((a) => a.key));
  const fresh = alerts.filter((a) => !before.has(a.key));
  const webhook = env.alertWebhook;
  const delivered = fresh.length > 0 && webhook ? await send(webhook, fresh) : false;
  // A new alert the webhook didn't take isn't recorded as raised, so the next run sends it again if it still holds. A
  // change of keys is held as it is (pendingKeys) and sent until the webhook takes it, while the next run compares the
  // keys with this run's read: so a change undone again before the webhook answers is reported, as is the undoing.
  const undelivered = Boolean(webhook) && !delivered;
  const raised = undelivered ? alerts.filter((a) => before.has(a.key)) : alerts;
  const pendingKeys = undelivered ? fresh.filter((alert) => alert.key.startsWith("keys:")) : [];
  return {
    hot,
    baseline: { address: hot.address, keys: hot.keys },
    pendingKeys,
    spent: fromStroops(spent),
    ceiling: fromStroops(ceiling),
    refusedLastHour,
    alerts: raised,
    sent: delivered ? fresh.length : 0,
  };
}
