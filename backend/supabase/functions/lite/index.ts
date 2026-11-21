// DyorHQ Lite API (Stellar). Deployed as the `lite` Edge Function with verify_jwt = false: the API checks the Lite JWT
// and the tester allowlist itself, here, before any route that needs a session runs. Routes live in routes/<area>.ts
// (docs/DESIGN-stellar-parity.md §6.1) and match in the order the modules register below; contracts v2's are wired
// here (below).
// Every plan step's builder registers itself when its module loads: load them all, whichever routes use them. Launchpad
// v2's builders are registered below, from the table launchpad_v2.ts exports.
import "../_shared/node_globals.ts";
import "../_shared/account.ts";
import "../_shared/swap.ts";
import "../_shared/earn.ts";
import "../_shared/launchpad.ts";
import "../_shared/disperse.ts";
import { sql } from "../_shared/db.ts";
import { checkEnv, env } from "../_shared/env.ts";
import { amountArg, ApiError, bad, clientIp, errorText, Handler, json, PUBLIC_CACHE, PUBLIC_VIEW_CACHE, readJson, Router } from "../_shared/http.ts";
import {
  buildLaunchV2,
  LAUNCH_V2_BUILDERS,
  LAUNCH_V2_STEPS,
  LaunchpadV2Economics,
  LaunchV2BuildInput,
  launchpadV2Economics,
  launchPreviewV2,
  launchStateV2,
  publicLaunchStateV2,
  quoteTradeV2,
  v2Refusal,
} from "../_shared/launchpad_v2.ts";
import { NetworkConfig } from "../_shared/networks.ts";
import { registerBuilder } from "../_shared/plans.ts";
import { bucketsFor, RateClass, takeRates } from "../_shared/ratelimit.ts";
import { isContractId, sv, view } from "../_shared/stellar.ts";
import * as account from "./routes/account.ts";
import * as activity from "./routes/activity.ts";
import * as assets from "./routes/assets.ts";
import * as auth from "./routes/auth.ts";
import * as config from "./routes/config.ts";
import * as disperse from "./routes/disperse.ts";
import * as earn from "./routes/earn.ts";
import * as fees from "./routes/fees.ts";
import * as holdings from "./routes/holdings.ts";
import * as launches from "./routes/launches.ts";
import * as markets from "./routes/markets.ts";
import * as media from "./routes/media.ts";
import * as plans from "./routes/plans.ts";
import * as portfolio from "./routes/portfolio.ts";
import * as swap from "./routes/swap.ts";

/** Routes anyone may call (§6.0): sign-in, the network's configuration, fees, market data, the launchpad's economics,
 *  Earn's markets and rate history, and the local stack's stand-in for public Storage, whose uploads carry their own
 *  signature. None reads an account's data. */
const PUBLIC = /^[A-Z]+ \/v1\/(auth\/|config$|fees$|markets(\/|$)|prices$|economics$|earn\/(markets|history)$|local-media\/)/;

/** Reads of on-chain facts, whose session is optional (§6.0, §6.18): with a token, the owner's view; with no
 *  Authorization header, the public view of ?address= (routes/auth.ts viewer()). A v2 launch's state is such a read. */
const VIEWER = /^GET \/v1\/(account|holdings|earn\/positions|launches(\/:token(\/state)?)?|assets)$/;

export function isPublic(route: string): boolean {
  return PUBLIC.test(route);
}

export function isViewer(route: string): boolean {
  return VIEWER.test(route);
}

/** The routes with limits of their own (_shared/ratelimit.ts RATE_CLASSES), counted on top of the request's base
 *  class: sign-in (challenge and verify share one count), renewal and sign-out per IP; every route that simulates on
 *  RPC or builds a transaction against its class's per-account limit and its ceiling over every caller (quotes and
 *  previews; plan builds, sends and trustlines); Disperse, submits, upload tickets, metadata and Friendbot's or the
 *  sponsor's claims against their own. One GET too: a v2 launch's live state (7 to 11 simulations a read, with
 *  or without a session) against `state`'s ceiling over every caller alone, beside its base class's per-IP or
 *  per-account limit. A POST route added without an entry here fails router.test.ts; a GET route has one only where a
 *  read costs a full set of RPC simulations (the owner's view of a launch's state is never kept, and the public view is
 *  kept only 15 s per launch and ?address=). These count requests, before any handler runs: a public view answered
 *  from what was kept, or a token that turns out not to be a launch, counts against `state`'s ceiling as a full read
 *  does, so callers spread over a handful of IPs, each within view's 120, can fill it, and every caller, signed in or
 *  not, then gets 429 on the route until the UTC minute ends (docs/DESIGN-stellar-parity.md §6.18). */
export const ROUTE_RATES: Record<string, RateClass[]> = {
  "POST /v1/auth/challenge": ["auth"],
  "POST /v1/auth/verify": ["auth"],
  "POST /v1/auth/refresh": ["refresh"],
  "POST /v1/auth/signout": ["signout"],
  "POST /v1/swap/quote": ["quote"],
  "POST /v1/launches/:token/quote": ["quote"],
  "POST /v1/launches/preview": ["quote"],
  "POST /v1/plans/:plan/steps/:step/build": ["build"],
  "POST /v1/swap/build": ["build"],
  "POST /v1/launches/build": ["build"],
  "POST /v1/earn/build": ["build"],
  "POST /v1/send": ["build"],
  "POST /v1/account/trust": ["build"],
  "POST /v1/disperse": ["disperse", "build"],
  "POST /v1/disperse/check": ["disperse_check", "quote"],
  "POST /v1/tx/submit": ["submit"],
  "POST /v1/media/upload-url": ["upload"],
  "POST /v1/launches/metadata": ["metadata"],
  "POST /v1/account/activate": ["activate"],
  "POST /v1/account/faucet": ["faucet"],
  "GET /v1/launches/:token/state": ["state"],
};

/** The classes a request for `route` counts in: its base class (public for public routes, view for a viewer route
 *  asked without an Authorization header, session for everything else), then its route's own (ROUTE_RATES). */
export function rateClassesOf(route: string, hasToken: boolean): RateClass[] {
  const base: RateClass = isPublic(route) ? "public" : isViewer(route) && !hasToken ? "view" : "session";
  return [base, ...(ROUTE_RATES[route] ?? [])];
}

/** Runs before every route's handler. Public routes, and viewer routes asked without an Authorization header, pass
 *  without a session; everything else needs a valid one (401, or 403 for a revoked tester), viewer routes that carry a
 *  token included, and that check comes first. Then the request is counted in every class it belongs to
 *  (rateClassesOf), per IP, per account and against the class's ceiling, in one statement (_shared/ratelimit.ts):
 *  429 rate_limited over any of them. A ceiling's setting is read as the request is counted (takeRates), so one that
 *  can't be read is a 429 (or, for a request with no failClosed class, a count without it), never a 500. */
export async function guard(req: Request, route: string): Promise<void> {
  const classes = rateClassesOf(route, auth.hasToken(req));
  const address = classes[0] === "session" ? await auth.user(req) : null;
  await takeRates(bucketsFor(classes, { ip: clientIp(req), address }));
}

// ------------------------------------------------------------------------------------------------ contracts v2

// Contracts v2 (docs/DESIGN-stellar-contracts-v2.md §20; the phone's LiteClient LaunchpadV2.swift).
// - v2's own routes: a launch's preview (the terms it would bind, its 10 XLM fee and Max) and a launch's live state.
// - The routes both generations share (the economics, a launch's quote and plans) keep their route module's handler
//   for v1, wrapped here: v2's requests are answered by the v2 module, every other request as before. v1 is retired
//   but not gone: its launches keep trading and claiming (deployments/index.ts GENERATIONS).
// - Where the network has no v2 deployment (deploymentV2 null), each shared route is v1's alone and v2's own routes
//   answer 503 not_deployed.

for (const [kind, builder] of Object.entries(LAUNCH_V2_BUILDERS)) registerBuilder(kind, builder);

/** The launch actions v1 has too (launchpad.ts buildLaunch); every other v2 action is v2's alone. */
const LAUNCH_V1_ACTIONS = new Set(["create", "buy", "sell", "graduate", "claim"]);

/** The generation of the launch `token`. The indexer's row says; a launch it hasn't indexed yet is asked of launchpad-v2,
 *  and one that launchpad-v2 doesn't know is v1's (whose routes answer 404 for a token that is no launch). */
export async function launchGeneration(net: NetworkConfig, token: string): Promise<1 | 2> {
  if (!net.contracts.launchpadV2 || !isContractId(token)) return 1;
  const [row] = await sql()`select generation from lite.launches where token = ${token}`;
  if (row) return Number(row.generation) === 2 ? 2 : 1;
  try {
    await view(net.contracts.launchpadV2, "get_launch", [sv.addr(token)]);
    return 2;
  } catch (err) {
    const refusal = v2Refusal(err);
    if (refusal instanceof ApiError && refusal.status === 404) return 1;
    throw refusal;
  }
}

/** Whether a POST /v1/launches/build body is v2's (LaunchRequestV2): create (new launches are v2's), an action only v2
 *  has, or a shared action on a v2 launch. Anything else, an unknown action included, is v1's to answer.
 *  `generationOf` is launchGeneration's answer for a token (tests answer it themselves). */
export async function isLaunchV2Request(
  net: NetworkConfig,
  b: Record<string, unknown>,
  generationOf: (token: string) => Promise<1 | 2> = (token) => launchGeneration(net, token),
): Promise<boolean> {
  const action = b.action;
  if (typeof action !== "string" || action === "harvest" || !Object.hasOwn(LAUNCH_V2_STEPS, action)) return false;
  if (action === "create" || !LAUNCH_V1_ACTIONS.has(action)) return true;
  // v1's claim without a token claims every launch the creator made; v2's names its launch.
  return typeof b.token === "string" && (await generationOf(b.token)) === 2;
}

/** The last graduation failure the indexer recorded for a stuck v2 launch, which the status read names as
 *  recorded. Null when there is none, and when the database can't say: the read then
 *  simulates the failure instead. */
async function recordedFailure(read: () => Promise<Record<string, unknown>[]>): Promise<{ origin: number; code: number } | null> {
  try {
    const [row] = await read();
    return row && row.fail_origin !== null && row.fail_code !== null ? { origin: Number(row.fail_origin), code: Number(row.fail_code) } : null;
  } catch (err) {
    console.warn("recorded graduation failure unavailable:", errorText(err, 200));
    return null;
  }
}

function launchFailure(net: NetworkConfig, token: string) {
  if (!net.deploymentV2 || !isContractId(token)) return Promise.resolve(null);
  return recordedFailure(() => sql()`select fail_origin, fail_code from lite.launches where token = ${token} and generation = 2 and stuck_since is not null`);
}

/** GET /v1/economics' body where v2 is deployed (§20.2): v2's launchpad block, with generation 2. The phone's v2 model
 *  reads it (StellarEconomicsV2); its v1 model still decodes it, because the block holds every field of v1's. */
export function economicsBodyV2(launchpad: LaunchpadV2Economics | null) {
  return { launchpad };
}

/** v2's block, read live and kept 5 minutes. */
async function economicsV2(net: NetworkConfig) {
  return economicsBodyV2(await launchpadV2Economics(net));
}

/** The routes both generations share, each wrapped around its route module's own (v1) handler. */
export const SHARED_ROUTES: Record<string, (v1: Handler) => Handler> = {
  "GET /v1/economics": (v1) => async (ctx) => {
    const net = env.network;
    return net.deploymentV2 ? json(await economicsV2(net), 200, PUBLIC_CACHE) : await v1(ctx);
  },

  // Buy, sell and, on a rescued launch, refund (at its fixed rate, no fees). The request is checked before the launch's
  // generation is looked up, so a bad body is 400 on launches of either generation, and never waits on the RPC.
  "POST /v1/launches/:token/quote": (v1) => async (ctx) => {
    const net = env.network;
    if (!net.deploymentV2) return await v1(ctx);
    const b = await readJson(ctx.req.clone());
    if (b.side !== "buy" && b.side !== "sell" && b.side !== "refund") throw bad("bad_side", "side is buy, sell or refund.");
    const amount = amountArg(b.amount, "amount");
    if ((await launchGeneration(net, ctx.params.token)) === 1) return await v1(ctx);
    return json(await quoteTradeV2(await auth.user(ctx.req), ctx.params.token, b.side, amount));
  },

  // Every v2 launch action; a recipient change answers its harvest backlog beside the plan (V7).
  "POST /v1/launches/build": (v1) => async (ctx) => {
    const net = env.network;
    if (!net.deploymentV2) return await v1(ctx);
    const b = await readJson(ctx.req.clone());
    if (!(await isLaunchV2Request(net, b))) return await v1(ctx);
    return json(await buildLaunchV2(await auth.user(ctx.req), b as Partial<LaunchV2BuildInput>));
  },
};

/** v2's own routes. */
const contractsV2 = {
  register(router: Router): void {
    // The terms a launch would bind now, its fee, the Create screen's Max and any XLM shortfall (§20.3, F18, V12).
    router.on("POST /v1/launches/preview", async ({ req }) => json(await launchPreviewV2(await auth.user(req), await readJson(req))));

    // Status, recipient, takeover, creator fees, holder rewards and the viewer's owed fees: `you` is the session's
    // account or ?address='s, null with neither. The public view is kept 15 s per launch and ?address= in this isolate
    // (publicLaunchStateV2), its recorded failure read only when the view is read anew; the owner's view is read every
    // time. Each request has already counted against LITE_RATE_STATE_GLOBAL, over every caller (ROUTE_RATES), whether
    // it is answered from what was kept or read anew.
    router.on("GET /v1/launches/:token/state", async ({ req, params }) => {
      const v = await auth.viewer(req);
      const failure = () => launchFailure(env.network, params.token);
      if (v.scope === "public") return json(await publicLaunchStateV2(params.token, v.address, failure), 200, PUBLIC_VIEW_CACHE);
      return json(await launchStateV2(params.token, v.address, { failure: await failure() }));
    });
  },
};

/** A router whose shared routes answer both generations: each is registered as its module gives it, behind its v2
 *  wrapper (SHARED_ROUTES). */
export class LiteRouter extends Router {
  override on(spec: string, handler: Handler): this {
    return super.on(spec, Object.hasOwn(SHARED_ROUTES, spec) ? SHARED_ROUTES[spec](handler) : handler);
  }
}

// ------------------------------------------------------------------------------------------------ the API

const MODULES = [auth, config, fees, account, disperse, plans, swap, markets, assets, launches, earn, media, contractsV2, holdings, portfolio, activity];

export const router = new LiteRouter().before(guard);
for (const m of MODULES) m.register(router);
for (const spec of Object.keys(SHARED_ROUTES)) {
  if (!router.specs.includes(spec)) throw new Error(`${spec}: a shared route no module registers`);
}

/** The API's request handler. Running this file serves it; tests import it. The router answers every request itself,
 *  a refusal included; anything that still escapes it is answered 500 here and logged as one line, its stack with the
 *  URLs stripped (errorText), never as the error object, whose own fields can hold a statement's parameters or a
 *  request's URL. */
export function handle(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return Promise.resolve(new Response(null, { status: 204 }));
  return router.handle(req).catch((err) => {
    if (err instanceof ApiError) return json({ error: { code: err.code, message: err.message } }, err.status);
    console.error("unhandled", errorText(err, 500, true));
    return json({ error: { code: "internal", message: "Something went wrong on our side." } }, 500);
  });
}

if (import.meta.main) {
  // Refuses to start on a missing or unsafe setting (env.ts checkEnv): without the lite_api role's connection, rather
  // than reaching the database another way, or with one that turns TLS off for a database off this machine; with an
  // unknown network, or a STELLAR_RPC_URL that isn't https (plain http only for a testnet RPC on this machine) or, off
  // testnet, carries a user name or password; with a LITE_MIN_BUILD that isn't a whole build number; or with a rate
  // ceiling (LITE_RATE_*_GLOBAL) or a daily media budget (LITE_MEDIA_*_PER_DAY) that isn't a whole number.
  checkEnv();
  Deno.serve(handle);
}
