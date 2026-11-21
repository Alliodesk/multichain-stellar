// Every 10 minutes: lite-media's uploads checked against their tickets (docs/DESIGN-stellar-parity.md §6.9;
// _shared/media.ts sweepUploads). Rejected uploads are deleted again when a delete failed, or, once their URL can no
// longer store a file (UPLOAD_URL_SPENT_S after the ticket), when the last delete was made before then. Tickets still
// issued are checked once they are 10 minutes old, never-checked ones first and the newest of those first, in batches
// until the run's 10 seconds are spent: an upload that fits is verified, one that doesn't is rejected and deleted
// through the Storage API, and one never stored ends missing once its upload URL has expired. An upload Storage can't
// answer for waits 10 minutes behind the others. Skipped until migration 18 has added the tickets' state (and its
// 10-argument lite.reserve_media_upload), and where no storage can be checked.
import { sql } from "../../_shared/db.ts";
import { type SweepResult, sweepUploads, uploadsCheckable } from "../../_shared/media.ts";

export async function media(): Promise<SweepResult | { skipped: string }> {
  const [row] = await sql()`select to_regprocedure('lite.reserve_media_upload(text,text,text,bigint,int,int,int,bigint,int,bigint)') is not null as present`;
  if (!row?.present) return { skipped: "migration 18 isn't applied" };
  if (!uploadsCheckable()) return { skipped: "no media storage" };
  return await sweepUploads();
}
