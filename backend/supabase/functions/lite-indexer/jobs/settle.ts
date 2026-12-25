// Settle (docs/DESIGN-stellar-parity.md §4.8, §6.11): the outcome of logged transactions still pending, from RPC: the
// users' (lite.tx_log: status, the fee charged, what the step delivered, its plan step and sponsorship) and the
// keeper's (lite.keeper_log); and the sponsorships whose request stopped before it recorded what came of them.
import { sql, tableExists } from "../../_shared/db.ts";
import { errorText } from "../../_shared/http.ts";
import { LoggedTx, settle } from "../../_shared/plans.ts";
import { releaseSponsorship, settleSponsorship, sponsorshipSent } from "../../_shared/sponsor.ts";
import { txStatus } from "../../_shared/stellar.ts";

/** A transaction still unseen this long after it was logged has expired without landing (a step is valid for 10
 *  minutes, the keeper's for 2): it failed, too late (Horizon's tx_too_late), and charged nothing. */
const EXPIRED_MS = 15 * 60_000;

/** A logged transaction's outcome from RPC: null while it may still land; failed too late, nothing charged, once it
 *  has gone unseen for EXPIRED_MS. */
async function outcomeOrExpired(hash: string, createdAt: Date): Promise<Awaited<ReturnType<typeof txStatus>> | null> {
  const s = await txStatus(hash);
  if (s.status !== "PENDING") return s;
  if (Date.now() - new Date(createdAt).getTime() < EXPIRED_MS) return null;
  return { status: "FAILED", feeCharged: "0", error: "tx_too_late" };
}

/** Settles the logged transactions the phone stopped polling. Answers how many it settled. */
export async function settlePending(): Promise<number> {
  const rows = await sql()`
    select hash, status, plan_id, step_id, step_kind, fee_payer, created_at from lite.tx_log
     where status = 'pending' and created_at < now() - interval '5 seconds' order by created_at limit 50`;
  let n = 0;
  for (const r of rows) {
    const s = await outcomeOrExpired(r.hash as string, r.created_at as Date);
    if (s === null) continue;
    await settle(r as unknown as LoggedTx, s);
    n++;
  }
  return n + await settleSponsorships() + await settleKeeperLog();
}

/** Closes the sponsorships whose request stopped before it recorded what came of them, EXPIRED_MS after they were made:
 *  still reserved, or sent with no logged transaction for the loop above to settle. While one is open its address can't
 *  be sponsored again. One whose transaction landed or failed is settled by that; a reservation with no transaction, or
 *  whose transaction the network never took and can't any more, is released, and one counted as sent failed. A
 *  transaction is only asked for in its first hours, while RPC surely still knows it (testnet's keeps about 13): after
 *  that "not found" would prove nothing, and the sponsorship stays as it is. One that can't be read now is left for the
 *  next run. */
async function settleSponsorships(): Promise<number> {
  const rows = await sql()`
    select id, status, tx_hash from lite.sponsorships s
     where created_at < now() - make_interval(secs => ${EXPIRED_MS / 1000})
       and (status = 'reserved' or status = 'sent' and not exists (select 1 from lite.tx_log t where t.hash = s.tx_hash))
       and (tx_hash is null or created_at > now() - interval '6 hours')
     order by created_at limit 20`;
  let n = 0;
  for (const r of rows) {
    const id = r.id as string;
    const hash = r.tx_hash as string | null;
    try {
      const s = hash === null ? null : await txStatus(hash);
      if (r.status === "reserved" && (hash === null || s?.status === "PENDING")) {
        await releaseSponsorship(id);
      } else if (hash !== null && s !== null) {
        await sponsorshipSent(id, hash);
        await settleSponsorship(hash, s.status === "SUCCESS" ? "success" : "failed", s.status === "PENDING" ? "0" : s.feeCharged);
      }
      n++;
    } catch (err) {
      console.warn(`settle: sponsorship ${id} not closed this run`, errorText(err, 200));
    }
  }
  return n;
}

async function settleKeeperLog(): Promise<number> {
  if (!(await tableExists("lite.keeper_log"))) return 0;
  const rows = await sql()`
    select hash, created_at from lite.keeper_log where status = 'pending' and created_at < now() - interval '5 seconds' order by created_at limit 20`;
  let n = 0;
  for (const r of rows) {
    const s = await outcomeOrExpired(r.hash as string, r.created_at as Date);
    if (s === null) continue;
    await sql()`update lite.keeper_log set status = ${s.status === "SUCCESS" ? "success" : "failed"}, ledger = ${s.ledger ?? null},
                fee_charged = ${s.feeCharged ?? null}, error = ${s.error ?? null}, updated_at = now()
                where hash = ${r.hash as string} and status = 'pending'`;
    n++;
  }
  return n;
}
