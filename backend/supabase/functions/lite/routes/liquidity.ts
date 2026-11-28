// Launch liquidity (docs/DESIGN-launch-liquidity.md §4): a graduated launch's pool (a viewer route: no session needed,
// §6.0), and the plans that add to it and take the account's own liquidity back out, through Soroswap's router
// (session routes). DyorHQ takes no share of either.
import { amountArg, bad, clientIp, json, readJson, Router } from "../../_shared/http.ts";
import {
  launchLiquidity,
  LiquidityAddInput,
  liquidityAddPlan,
  liquidityPositions,
  liquidityQuote,
  LiquidityQuoteInput,
  liquidityRemovePlan,
  LiquidityRemoveInput,
} from "../../_shared/liquidity.ts";
import { liveCount } from "../../_shared/ratelimit.ts";
import { isContractId } from "../../_shared/stellar.ts";
import { accountViewer, user, viewer } from "./auth.ts";

/** A public view (no token) may be cached for 15 s (§6.0); the owner's view never is. */
const PUBLIC_VIEW = { "cache-control": "public, max-age=15" };

/** The JSON object a request carries; other JSON reads as an object with no fields, which the checks below refuse. */
async function body(req: Request): Promise<Record<string, unknown>> {
  const b = await readJson<unknown>(req);
  return (b !== null && typeof b === "object" && !Array.isArray(b) ? b : {}) as Record<string, unknown>;
}

function launchToken(v: unknown): string {
  if (typeof v !== "string" || !isContractId(v)) throw bad("bad_token", "token must be a launch's C… address.");
  return v;
}

function quoteInput(b: Record<string, unknown>): LiquidityQuoteInput {
  if (b.side !== "token" && b.side !== "quote") throw bad("bad_side", "side is token or quote.");
  return { token: launchToken(b.token), side: b.side, amount: amountArg(b.amount, "amount") };
}

/** An add as the phone priced it: both exact amounts. */
function addInput(b: Record<string, unknown>): LiquidityAddInput {
  return { token: launchToken(b.token), tokenAmount: amountArg(b.tokenAmount, "tokenAmount"), quoteAmount: amountArg(b.quoteAmount, "quoteAmount") };
}

/** A removal as the phone priced it: the exact LP and both minimums. */
function removeInput(b: Record<string, unknown>): LiquidityRemoveInput {
  return {
    token: launchToken(b.token),
    lp: amountArg(b.lp, "lp"),
    minToken: amountArg(b.minToken, "minToken"),
    minQuote: amountArg(b.minQuote, "minQuote"),
  };
}

export function register(router: Router): void {
  // The pool's depth (locked for ever, and added by users), its fee and an estimate of its yearly rate. It reads the
  // chain, so it counts once against the live-read ceiling of its side (ratelimit.ts liveCount).
  router.on("GET /v1/launches/:token/liquidity", async ({ req, params }) => {
    const v = await viewer(req);
    await liveCount(v.scope === "owner", clientIp(req))();
    const view = await launchLiquidity(launchToken(params.token));
    return v.scope === "public" ? json(view, 200, PUBLIC_VIEW) : json(view);
  });

  // The account's positions (the owner's, or ?address='s public view), with ?token= that pool's alone. Reads the chain
  // (each pool's reserves and the account's LP), so it counts once against the live-read ceiling of its side.
  router.on("GET /v1/liquidity/positions", async ({ req, url }) => {
    const v = await accountViewer(req);
    await liveCount(v.scope === "owner", clientIp(req))();
    const token = url.searchParams.get("token");
    const view = await liquidityPositions(v.address, token === null ? null : launchToken(token), { scope: v.scope });
    return v.scope === "public" ? json(view, 200, PUBLIC_VIEW) : json(view);
  });

  router.on("POST /v1/liquidity/quote", async ({ req }) => {
    const u = await user(req);
    return json(await liquidityQuote(u, quoteInput(await body(req))));
  });

  router.on("POST /v1/liquidity/add", async ({ req }) => {
    const u = await user(req);
    return json(await liquidityAddPlan(u, addInput(await body(req)), clientIp(req)));
  });

  router.on("POST /v1/liquidity/remove", async ({ req }) => {
    const u = await user(req);
    return json(await liquidityRemovePlan(u, removeInput(await body(req)), clientIp(req)));
  });
}
