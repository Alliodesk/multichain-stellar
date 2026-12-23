// The service's HTTP side: POST /v1/sign, and GET /v1/health for the host's checks. A sign request is answered only
// after, in order: its token signature and moment (sponsor_protocol.ts), its shape (templates.ts readRequest,
// checkRequest), the API's records of it (records.ts), and today's count (ledger.ts), which is written before the
// signature leaves. Every refusal answers a short code and logs why; nothing logged or answered holds a secret.
import {
  HEALTH_PATH,
  MAX_BODY_BYTES,
  requestIsSigned,
  SIGN_PATH,
  SIGNATURE_HEADER,
  SignResponse,
  TIMESTAMP_HEADER,
} from "../supabase/functions/_shared/sponsor_protocol.ts";
import type { SignerConfig } from "./config.ts";
import type { Ledger } from "./ledger.ts";
import { checkRecords, type Records } from "./records.ts";
import { checkRequest, readRequest, Refusal, sign } from "./templates.ts";

export interface ServiceDeps {
  cfg: SignerConfig;
  ledger: Ledger;
  /** Null: no records to check (a testnet service without SIGNER_DB_URL). */
  records: Records | null;
  now?: () => number;
  log?: (line: string) => void;
}

const answer = (status: number, body: unknown) => Response.json(body, { status, headers: { "cache-control": "no-store" } });

/** The request's body as text, or null when it is longer than `maxBytes`: a declared length over the most is refused
 *  unread, and the body is read piece by piece and given up at the first piece that takes it over. Giving it up is not
 *  waited for. The service's own reader: its image holds sponsor_protocol.ts and node_globals.ts of _shared, not
 *  http.ts (Dockerfile), and Deno's own server answers a request whose body was left unread, so this one doesn't read
 *  it to its end as http.ts's readText has to. */
async function bodyWithin(req: Request, maxBytes: number): Promise<string | null> {
  if (Number(req.headers.get("content-length") ?? "0") > maxBytes) return null;
  if (!req.body) return "";
  const reader = req.body.getReader();
  const pieces: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) {
      reader.cancel().catch(() => {});
      return null;
    }
    pieces.push(value);
  }
  const all = new Uint8Array(size);
  let at = 0;
  for (const piece of pieces) {
    all.set(piece, at);
    at += piece.byteLength;
  }
  return new TextDecoder().decode(all);
}

export function createHandler(deps: ServiceDeps): (req: Request) => Promise<Response> {
  const now = deps.now ?? Date.now;
  const log = deps.log ?? ((line: string) => console.log(line));
  return async (req) => {
    const url = new URL(req.url);
    if (url.pathname === HEALTH_PATH && req.method === "GET") {
      return answer(200, { ok: true, network: deps.cfg.network, sponsor: deps.cfg.key.publicKey() });
    }
    if (url.pathname !== SIGN_PATH) return answer(404, { error: "not_found", message: "Not found." });
    if (req.method !== "POST") return answer(405, { error: "method_not_allowed", message: "POST only." });
    // Nothing over MAX_BODY_BYTES is held: the caller is not known yet.
    const body = await bodyWithin(req, MAX_BODY_BYTES);
    if (body === null) return answer(413, { error: "too_large", message: "The request is too large." });
    const nowMs = now();
    if (!(await requestIsSigned(deps.cfg.token, req.headers.get(TIMESTAMP_HEADER), req.headers.get(SIGNATURE_HEADER), body, Math.floor(nowMs / 1000)))) {
      log("sign: refused unauthenticated");
      return answer(401, { error: "unauthenticated", message: "The request isn't signed, or is too old." });
    }
    try {
      const request = readRequest(body);
      const checked = checkRequest(request, deps.cfg, Math.floor(nowMs / 1000));
      if (deps.records) {
        await checkRecords(deps.records, {
          kind: checked.kind,
          user: checked.user,
          planId: request.planId,
          stepId: request.stepId,
          stepHash: checked.stepHash,
          sponsorship: request.sponsorship,
          fee: checked.fee,
        });
      }
      await deps.ledger.commit({ kind: checked.kind, stepHash: checked.stepHash, fee: checked.fee, reserves: checked.reserves }, nowMs);
      const envelope = sign(checked, deps.cfg);
      log(`sign: ${checked.kind} for ${checked.user} step ${checked.stepHash} fee ${checked.fee} reserves ${checked.reserves}`);
      return answer(200, { envelope } satisfies SignResponse);
    } catch (err) {
      if (err instanceof Refusal) {
        log(`sign: refused ${err.code}: ${err.message}`);
        return answer(err.status, { error: err.code, message: "Refused." });
      }
      log(`sign: failed: ${err instanceof Error ? err.message.slice(0, 200) : "error"}`);
      return answer(500, { error: "internal", message: "Something went wrong." });
    }
  };
}
