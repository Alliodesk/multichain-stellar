// The functions' environment (docs/DESIGN-stellar-parity.md §6.14). Numeric defaults come in pairs, testnet / mainnet.
import { NetworkConfig, networkByName, withDeployment } from "./networks.ts";

function read(name: string): string | undefined {
  const v = Deno.env.get(name);
  return v && v.trim() !== "" ? v.trim() : undefined;
}

function required(name: string): string {
  const v = read(name);
  if (!v) throw new Error(`${name} is not set`);
  return v;
}

/** This machine's names: 127.0.0.1, localhost and [::1], in any case. */
const LOOPBACK = new Set(["127.0.0.1", "localhost", "[::1]"]);

/** True when `hostname` (a URL's, as `new URL` gives it) is this machine: a local stack's Postgres or RPC, a test's
 *  stand-in. Any other name, an empty one included, is off this machine. */
export function isLoopbackHost(hostname: string): boolean {
  return LOOPBACK.has(hostname.toLowerCase());
}

/** True when the database URL `value` (`url`, as `new URL` parsed it) is on this machine: its hostname is
 *  (isLoopbackHost), and postgres.js dials that host and no other. postgres.js (3.4.7, src/index.js parseUrl) reads
 *  its hosts from the text after `://` up to the first `/` or `?`: what follows the first `@`, decoded, split on commas
 *  into the hosts it tries in turn. `new URL` reads its hostname after the last `@` and stops at a `#` too, so the two
 *  agree only when that host text holds no comma, `@` or `#`. Any of those, or a host text that doesn't decode, counts
 *  as off this machine. Used by both the LITE_DB_URL check (env.dbUrl) and the pool's TLS (db.ts tlsOption). */
export function databaseOnThisMachine(value: string, url: URL): boolean {
  if (!isLoopbackHost(url.hostname)) return false;
  const authority = value.slice(value.indexOf("://") + 3).split(/[?/]/)[0];
  let hosts: string;
  try {
    hosts = decodeURIComponent(authority.slice(authority.indexOf("@") + 1));
  } catch {
    return false;
  }
  return !/[,@#]/.test(hosts);
}

/** The sslmode and ssl values that let a connection go without TLS: postgres.js reads `sslmode` as `ssl` and
 *  connects in plain text on disable or false, and on prefer whenever the server declines TLS; allow is refused too,
 *  since libpq tools (psql) try plain text first with it. */
const NO_TLS = new Set(["disable", "allow", "prefer", "false"]);

/** LITE_DB_URL checked: a postgres URL, and one that leaves TLS on unless it is this machine's. No message includes
 *  the URL, which holds the role's password. */
function databaseUrl(): string {
  const value = required("LITE_DB_URL");
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new Error("LITE_DB_URL is not a postgres URL");
  }
  if (url.protocol !== "postgres:" && url.protocol !== "postgresql:") throw new Error("LITE_DB_URL is not a postgres URL");
  if (databaseOnThisMachine(value, url)) return value;
  const modes = [...url.searchParams.getAll("sslmode"), ...url.searchParams.getAll("ssl")];
  if (modes.some((m) => NO_TLS.has(m.trim().toLowerCase()))) {
    throw new Error("LITE_DB_URL: a database off this machine is reached over TLS only (sslmode require or verify-full, or none)");
  }
  return value;
}

function networkName(): string {
  return read("LITE_NETWORK") ?? "testnet";
}

/** STELLAR_RPC_URL checked, or undefined when it is unset: the API's own RPC in place of the network's, often a
 *  provider's, whose key can sit in its path or as a user name and password. It must parse as a URL and be https, since
 *  every request to it (and any key in it) would otherwise cross the network in the clear: plain http only for a
 *  testnet RPC on this machine (isLoopbackHost: a local stack's, a test's stand-in). Off testnet it carries no user
 *  name or password. No message includes the value, which can hold the provider's key. It is the API's alone:
 *  /v1/config answers the network's keyless public RPC (phoneRpcUrl), never this one. */
function rpcOverride(): string | undefined {
  const value = read("STELLAR_RPC_URL");
  if (value === undefined) return undefined;
  let url: URL;
  try {
    url = new URL(value);
  } catch {
    throw new Error("STELLAR_RPC_URL is not a URL");
  }
  const testnet = networkName() === "testnet";
  const localHttp = url.protocol === "http:" && testnet && isLoopbackHost(url.hostname);
  if (url.protocol !== "https:" && !localHttp) throw new Error("STELLAR_RPC_URL must be https (http only for a testnet RPC on this machine)");
  if (!testnet && (url.username !== "" || url.password !== "")) throw new Error("STELLAR_RPC_URL must carry no user name or password off testnet");
  return value;
}

/** A whole number from `name`, or the network's default. */
function count(name: string, testnet: number, mainnet: number): number {
  const v = read(name);
  if (v === undefined) return networkName() === "mainnet" ? mainnet : testnet;
  const n = Number(v);
  if (!Number.isSafeInteger(n) || n < 0) throw new Error(`${name} must be a whole number`);
  return n;
}

/** The largest value a Postgres int holds. */
export const PG_INT_MAX = 2_147_483_647;

/** count() for a setting that reaches Postgres as an int (a rate ceiling sent as `::int[]` to lite.take_rates, the
 *  daily ticket budget sent as `::int` to lite.reserve_media_upload): above PG_INT_MAX it throws too, naming the
 *  variable and the bound but never the value, so checkEnv refuses it at start. Otherwise Postgres would refuse every
 *  statement that carries it (22003 integer out of range): a ceiling's class would answer 429 rate_limited on every
 *  request for as long as the setting stays, and every upload ticket 500. */
function intCount(name: string, testnet: number, mainnet: number): number {
  const n = count(name, testnet, mainnet);
  if (n > PG_INT_MAX) throw new Error(`${name} must be a whole number, at most ${PG_INT_MAX}`);
  return n;
}

function activation(): "friendbot" | "sponsored" {
  const net = networkName();
  const v = read("LITE_ACTIVATION") ?? "sponsored";
  if (v !== "friendbot" && v !== "sponsored") throw new Error("LITE_ACTIVATION is friendbot or sponsored");
  if (net === "mainnet" && v !== "sponsored") throw new Error("LITE_ACTIVATION: mainnet accounts are always sponsored");
  return v;
}

/** Off testnet, settings meant for the local stack are refused. */
function localOnly(name: string): string | undefined {
  const v = read(name);
  if (v !== undefined && networkName() !== "testnet") throw new Error(`${name} is for the local testnet stack only`);
  return v;
}

let keeperWarned = false;
let keeperSharedWarned = false;
const ignoredWarned = new Set<string>();

/** A QA override, which only testnet takes: off testnet it is ignored, with one warning per variable. */
function testnetOverride(name: string): string | undefined {
  const v = read(name);
  if (v === undefined || networkName() === "testnet") return v;
  if (!ignoredWarned.has(name)) {
    ignoredWarned.add(name);
    console.warn(`${name} is set but ignored: it applies on testnet only.`);
  }
  return undefined;
}

/** A session lifetime in seconds: `fallback`, or on testnet `name` when set, which must be at least `min`. */
function lifetime(name: string, fallback: number, min: number): number {
  const v = testnetOverride(name);
  if (v === undefined) return fallback;
  const n = Number(v);
  if (!Number.isSafeInteger(n) || n < min) throw new Error(`${name} must be a whole number of seconds, at least ${min}`);
  return n;
}

/** Lazy, so importing a module never needs secrets that its code path doesn't use (tests, scripts). */
export const env = {
  /** LITE_NETWORK (default testnet; any other name throws), with LITE_DEPLOYMENT's contracts, LITE_ACTIVATION and
   *  STELLAR_RPC_URL applied. A STELLAR_RPC_URL that isn't a URL, isn't https (plain http is taken only for a testnet
   *  RPC on this machine) or, off testnet, carries a user name or password throws, naming the variable but never its
   *  value (rpcOverride), so the functions refuse to start (checkEnv). */
  get network(): NetworkConfig {
    const base = networkByName(networkName());
    const net = { ...withDeployment(base, this.deployment), activation: activation() };
    // On testnet a local stack can lower the starter's cap (local-stack.sh --starter-fallback), so its Soroswap route's
    // fee-bump doesn't fit and the build takes its SDEX route, as a surge would on mainnet.
    const starterCap = testnetOverride("LITE_STARTER_INNER_FEE_MAX");
    if (starterCap !== undefined) {
      if (!/^[1-9][0-9]{0,8}$/.test(starterCap)) throw new Error("LITE_STARTER_INNER_FEE_MAX must be a whole number of stroops");
      net.feePolicy = { ...net.feePolicy, starterInnerFeeMax: BigInt(starterCap) };
    }
    // Testnet has no user fee ceilings; a test can hold user-paid steps to mainnet's (LITE_FEE_CEILINGS=mainnet), to
    // exercise that path before mainnet. local-stack.sh doesn't pass it, so a local stack can't yet.
    const ceilings = testnetOverride("LITE_FEE_CEILINGS");
    if (ceilings !== undefined) {
      if (ceilings !== "mainnet") throw new Error("LITE_FEE_CEILINGS must be mainnet");
      const mainnet = networkByName("mainnet").feePolicy;
      net.feePolicy = { ...net.feePolicy, userCaps: mainnet.userCaps, planMaxFee: mainnet.planMaxFee };
    }
    const rpc = rpcOverride();
    return rpc ? { ...net, rpcUrl: rpc } : net;
  },
  /** The contracts' deployment (deployments/index.ts): the network's own, or testnet-qa. */
  get deployment(): string {
    return read("LITE_DEPLOYMENT") ?? networkName();
  },
  /** sponsored (the default on every network): DyorHQ sets an account up with 0 XLM, its reserves and USDC's paid once;
   *  or on testnet friendbot: Friendbot funds a new account instead. */
  get activation(): "friendbot" | "sponsored" {
    return activation();
  },
  /** Whether DyorHQ offers a mainnet account its one starter swap into XLM (DESIGN-stellar-native §2.4): always on
   *  mainnet; on testnet only where a local stack rehearses it (LITE_STARTER_SWAP=1), since testnet has Friendbot. */
  get starterSwap(): boolean {
    if (this.network.name === "mainnet") return true;
    return read("LITE_STARTER_SWAP") === "1";
  },
  get jwtSecret(): string {
    return required("LITE_JWT_SECRET");
  },
  /** The access token's lifetime: an hour (§5.9). LITE_JWT_TTL_S shortens it on testnet, for QA of renewal
   *  (local-stack.sh --short-sessions): at least 60 s. */
  get jwtTtlS(): number {
    return lifetime("LITE_JWT_TTL_S", 3600, 60);
  },
  /** A refresh token's lifetime: 30 days from issue, a refresh's successor 30 days of its own (§5.9).
   *  LITE_REFRESH_TTL_S shortens it on testnet: at least 120 s. */
  get refreshTtlS(): number {
    return lifetime("LITE_REFRESH_TTL_S", 30 * 86_400, 120);
  },
  /** Whether a first sign-in needs an invite code: never on testnet (owner decision 2026-10-14), always on mainnet.
   *  LITE_INVITE_REQUIRED (1 or 0) sets it on testnet, for QA of either mode. */
  get inviteRequired(): boolean {
    const v = testnetOverride("LITE_INVITE_REQUIRED");
    if (v === undefined) return networkName() !== "testnet";
    if (v === "1" || v === "true") return true;
    if (v === "0" || v === "false") return false;
    throw new Error("LITE_INVITE_REQUIRED is 1 or 0");
  },
  /** LITE_KEEPER (on, the default, or off): off, the indexer skips every job that signs with the keeper's or the
   *  sponsor's key, so a package's local stack never races the shared keys (§6.17). */
  get keeperEnabled(): boolean {
    const v = read("LITE_KEEPER") ?? "on";
    if (v !== "on" && v !== "off") throw new Error("LITE_KEEPER is on or off");
    return v === "on";
  },
  get sponsorSecret(): string {
    return required("SPONSOR_SECRET");
  },
  /** Pays protocol upkeep: graduation and TTL (§4.7). Set, it is always the keeper's key: never the
   *  sponsor's in its place, and on testnet a KEEPER_SECRET equal to SPONSOR_SECRET is warned about (keeper sends and
   *  sponsored activations would share one sequence number). Unset, testnet falls back to the sponsor with one warning;
   *  mainnet needs its own key. */
  get keeperSecret(): string {
    const keeper = read("KEEPER_SECRET");
    if (networkName() === "mainnet") {
      if (!keeper) throw new Error("KEEPER_SECRET is not set (mainnet needs a keeper key of its own)");
      if (keeper === read("SPONSOR_SECRET")) throw new Error("KEEPER_SECRET must differ from SPONSOR_SECRET on mainnet");
      return keeper;
    }
    if (keeper) {
      if (!keeperSharedWarned && keeper === read("SPONSOR_SECRET")) {
        keeperSharedWarned = true;
        console.warn("KEEPER_SECRET is the sponsor's key: keeper sends and sponsored activations share one sequence number (testnet only).");
      }
      return keeper;
    }
    if (!keeperWarned) {
      keeperWarned = true;
      console.warn("KEEPER_SECRET is not set: the sponsor pays protocol upkeep (testnet only). Set a keeper key of its own.");
    }
    return this.sponsorSecret;
  },
  /** The lite_api role's connection (migration 20261013000004), and nothing else: never the project's full-access
   *  SUPABASE_DB_URL, which bypasses RLS and reaches every schema. A database off this machine is reached over TLS
   *  only: a URL whose sslmode (or ssl) is disable, allow, prefer or false is refused there, and the pool asks for TLS
   *  whatever the URL says (db.ts tlsOption). This machine's database (a local stack's) is reached as its URL says.
   *  Missing, not a postgres URL, or turning TLS off, the functions refuse to start (checkEnv). */
  get dbUrl(): string {
    return databaseUrl();
  },
  get supabaseUrl(): string | undefined {
    return read("SUPABASE_URL");
  },
  get serviceRoleKey(): string | undefined {
    return read("SUPABASE_SERVICE_ROLE_KEY");
  },
  /** The key the cron job and the local stack's loop sign their calls to lite-indexer with, and the indexer checks them
   *  with (_shared/cron.ts): the same value as the Vault secret lite_cron_secret. It is never sent in a request.
   *  Unset, the indexer refuses every call. */
  get cronSecret(): string | undefined {
    return read("LITE_CRON_SECRET");
  },
  /** Whether accounts that sign in with Privy (Apple, Google, an email code, a Privy passkey) may use Stellar: their
   *  phone makes and signs with a Privy wallet of their own, talking to Privy itself; this API only says whether
   *  (`/v1/config` `privyWallets`). LITE_PRIVY_WALLETS on or off, the owner's switch: on by default on testnet, off on
   *  mainnet until the owner turns it on. Any other value reads as off, with one warning, so a typo never opens it. */
  get privyWallets(): boolean {
    const v = read("LITE_PRIVY_WALLETS");
    if (v === undefined) return networkName() !== "mainnet";
    if (v === "on" || v === "off") return v === "on";
    if (!ignoredWarned.has("LITE_PRIVY_WALLETS")) {
      ignoredWarned.add("LITE_PRIVY_WALLETS");
      console.warn("LITE_PRIVY_WALLETS is on or off: read as off.");
    }
    return false;
  },
  /** Sponsored activations per UTC day. */
  get sponsorActivationsPerDay(): number {
    return count("LITE_SPONSOR_ACTIVATIONS_PER_DAY", 1000, 200);
  },
  /** Sponsored starter swaps per UTC day. */
  get sponsorStartersPerDay(): number {
    return count("LITE_SPONSOR_STARTERS_PER_DAY", 1000, 200);
  },
  /** Sponsorships per hashed IP per UTC day. */
  get sponsorPerIpPerDay(): number {
    return count("LITE_SPONSOR_PER_IP_PER_DAY", 5, 3);
  },
  /** The sponsor's fees per kind per UTC day, in stroops. */
  get sponsorDailyFeeCap(): bigint {
    return BigInt(count("LITE_SPONSOR_DAILY_FEE_CAP", 1_000_000_000, 200_000_000));
  },
  /** Everything the sponsor account pays per UTC day (setups and starter swaps), any address, in stroops: 5,000 XLM on
   *  testnet, 500 on mainnet. Above it, nothing more is sponsored until tomorrow. */
  get sponsorDailyCeiling(): bigint {
    return BigInt(count("LITE_SPONSOR_DAILY_CEILING", 50_000_000_000, 5_000_000_000));
  },
  /** Attempts per address and kind. */
  get sponsorMaxAttempts(): number {
    return count("LITE_SPONSOR_MAX_ATTEMPTS", 3, 3);
  },
  /** The ops job warns below these balances, in XLM. */
  get sponsorMinXlm(): number {
    return count("LITE_SPONSOR_MIN_XLM", 100, 100);
  },
  get keeperMinXlm(): number {
    return count("LITE_KEEPER_MIN_XLM", 100, 100);
  },
  /** Ceilings per UTC minute over every caller and every instance together (ratelimit.ts RATE_CLASSES), on top of each
   *  caller's own limit: sign-in's challenges and verifies, quotes (and previews), plan builds, upload tickets, and the
   *  reads of a v2 launch's live state that simulate (signed in, and not). 0 closes that class of route until it is
   *  raised again (each answers 429 rate_limited; a launch's state, that side of the route). A value that isn't a whole
   *  number, or is above a Postgres int (PG_INT_MAX: each is sent to lite.take_rates as an int), refuses to start
   *  (checkEnv), naming the variable but never the value. */
  get rateAuthGlobal(): number {
    return intCount("LITE_RATE_AUTH_GLOBAL", 600, 300);
  },
  get rateQuoteGlobal(): number {
    return intCount("LITE_RATE_QUOTE_GLOBAL", 600, 600);
  },
  get rateBuildGlobal(): number {
    return intCount("LITE_RATE_BUILD_GLOBAL", 600, 600);
  },
  get rateUploadGlobal(): number {
    return intCount("LITE_RATE_UPLOAD_GLOBAL", 120, 60);
  },
  /** GET /v1/launches/:token/state's requests with a session that simulate, over every caller: every one of them, since
   *  each has a viewer (the session's account), whose own reads run every time (launchpad_v2.ts launchStateV2). A
   *  counted request runs 3 simulations when the launch's launch-wide reads are kept (15 s per launch, shared by every
   *  caller) and up to 11 when they are read anew (7 or 8, and the viewer's 3), so a full minute runs at most 11 times
   *  the ceiling. 1,200 a minute on both networks: at most about 13,200 simulations a minute (220 a second) from this
   *  class, far fewer when people watch the same launches. Each simulation can reach the RPC twice: one that hasn't
   *  answered within 2 s is sent again (stellar.ts hedged), so when the RPC is slow the worst case in RPC calls is up
   *  to twice those figures, about 26,400 a minute (440 a second). Size the ceiling against that, within what the
   *  API's RPC allows: a throttled RPC fails every quote and build too.
   *
   *  What the phone asks for: it sends its session whenever it holds one, so nearly every read it makes counts here. A
   *  coin's page reads it every 20 s while the page is open and the app active (StellarLaunchDetailView's refresh), 3 a
   *  minute, and once more for a pull to refresh or after an action; My Launchpad, each time it opens or is pulled
   *  down, reads one per v2 coin held or created, within seconds (StellarLaunchpadProfileView's readStates, 4 at a
   *  time; launchpad/me lists up to 200 of each); an account's own 120 a minute (the session class) keeps one account
   *  below 120. So 1,200 covers about 40 people active at once who each open My Launchpad once a minute with 25 v2
   *  coins and keep a coin's page open (28 a minute each), or 10 accounts at their own 120: well above an invited
   *  beta's use, on testnet and at mainnet's invited start. 600 covered half that, and 5 accounts with 120 v2 coins
   *  each pulling My Launchpad down filled it.
   *
   *  A request is counted before anything is read, so one over the ceiling costs nothing; when it is full, every
   *  signed-in read answers 429 rate_limited until the UTC minute ends. 0 closes the route to requests with a session,
   *  before anything is read. Requests without a session count against LITE_RATE_STATE_PUBLIC_GLOBAL instead, so they
   *  can't fill this one. Raise it as use grows, within the RPC's allowance. */
  get rateStateGlobal(): number {
    return intCount("LITE_RATE_STATE_GLOBAL", 1_200, 1_200);
  },
  /** GET /v1/launches/:token/state's requests without a session that simulate, over every caller: those with ?address=
   *  (the viewer's own reads run every time), and those without one whose launch's launch-wide reads aren't kept (15 s
   *  per launch in each isolate, shared by every caller, the owner's reads included) or being read. One without
   *  ?address= answered from what was kept counts nothing. The same simulations per counted request as
   *  LITE_RATE_STATE_GLOBAL (3, or up to 11 when the launch-wide reads are read anew), so 600 a minute on both networks
   *  runs at most about 6,600 simulations a minute (110 a second), on top of that class's; each can reach the RPC twice
   *  when it holds past 2 s (stellar.ts hedged), so up to about 13,200 RPC calls a minute (220 a second) when the RPC
   *  is slow. Size it against that, as the signed-in one.
   *
   *  Who reads without a session: the phone sends one whenever it holds one, so these are phones signed out (with
   *  ?address= when they had signed in on that phone: counted on every read, 3 a minute for an open coin's page) and
   *  anyone reading the API directly. 600 covers about 200 signed-out phones each keeping a coin's page open, or, for
   *  views without ?address=, about 150 launches watched at once by one isolate: a launch's reads are read anew at most
   *  4 times a minute in each isolate, however many watch it there, so with N isolates serving the API up to 4 × N
   *  times a minute, and the launches covered divide by N.
   *
   *  Its own ceiling, apart from the signed-in one, so anonymous traffic can't use up signed-in users' share: when it is
   *  full, the public reads that simulate answer 429 rate_limited until the UTC minute ends, while signed-in requests
   *  and public views answered from what was kept go on answering. 0 closes the public view: every request without a
   *  session answers 429 rate_limited before anything is read, one that would be answered from what was kept included
   *  (ratelimit.ts refuseIfClosed); so does a value that can't be read when a request comes (one changed after start). */
  get rateStatePublicGlobal(): number {
    return intCount("LITE_RATE_STATE_PUBLIC_GLOBAL", 600, 600);
  },
  /** lite-media's upload tickets per UTC day over every address together, on top of each address's own 50 and its 10
   *  open at once (media.ts). Each ticket of the day counts once it is issued, except one that ended missing (its URL
   *  expired with nothing stored), which gives its place back. Past it, POST /v1/media/upload-url answers 429
   *  upload_budget with detail.reason 'bucket' until a place comes back or the next UTC day. Sent to
   *  lite.reserve_media_upload as an int, so above PG_INT_MAX it refuses to start (checkEnv). */
  get mediaUploadsPerDay(): number {
    return intCount("LITE_MEDIA_UPLOADS_PER_DAY", 1000, 1000);
  },
  /** The bytes those tickets may hold per UTC day over every address together: 2 GiB. Each ticket counts what it holds
   *  or may still hold: one still issued, or rejected, what it declared or what was stored, whichever is more; one
   *  verified, the bytes stored; one that ended missing, nothing. (Each address's own 200 MB counts every ticket of its
   *  day at what it declared or stored, whatever became of it.) Past it, 429 upload_budget with detail.reason 'bucket'.
   *  A BigInt, sent as a bigint, since 2 GiB is past a Postgres int: any whole number up to 2^53 is taken. */
  get mediaBytesPerDay(): bigint {
    return BigInt(count("LITE_MEDIA_BYTES_PER_DAY", 2_147_483_648, 2_147_483_648));
  },
  /** Lets the indexer clear its tables off testnet when the contracts change (lite-indexer/jobs/reset.ts). */
  get indexerAllowReset(): boolean {
    return read("LITE_INDEXER_ALLOW_RESET") === "1";
  },
  /** The local stack's stand-in for Storage: where uploads are kept, and the public base they are served from. */
  get localStorageDir(): string | undefined {
    return localOnly("LITE_LOCAL_STORAGE_DIR");
  },
  get publicBase(): string | undefined {
    return localOnly("LITE_PUBLIC_BASE");
  },
  get mediaBucket(): string {
    return read("LITE_MEDIA_BUCKET") ?? "lite-media";
  },
  /** The oldest app build /v1/config lets in (`minBuild`; older builds are asked to update): LITE_MIN_BUILD, a build
   *  number written as plain digits (1 to 999999999, no sign, decimal point, exponent, leading zero or other text),
   *  or 1 when unset. Anything else throws, naming the variable, so a typo refuses to start (checkEnv) instead of
   *  reading as no minimum: the general count() would take "1e3" or "0x22", and Number() reads "abc" as NaN. */
  get minBuild(): number {
    const v = read("LITE_MIN_BUILD");
    if (v === undefined) return 1;
    if (!/^[1-9][0-9]{0,8}$/.test(v)) throw new Error("LITE_MIN_BUILD must be a whole number (a build number, at least 1)");
    return Number(v);
  },
};

/** The settings the functions check before serving (lite and lite-indexer, when run): a missing, unsafe or malformed
 *  one throws here, naming the variable, so the function refuses to start instead of failing request by request. The
 *  database URL: the lite_api role's, a postgres URL, over TLS off this machine (env.dbUrl); the network and its RPC: a
 *  known LITE_NETWORK and deployment, and a STELLAR_RPC_URL that is https, plain http only for a testnet RPC on this
 *  machine, with no user name or password off testnet (env.network); the minimum app build, a whole number
 *  (env.minBuild); and every ceiling, each a whole number when set: the rate ceilings over every caller
 *  (LITE_RATE_AUTH_GLOBAL, _QUOTE_GLOBAL, _BUILD_GLOBAL, _UPLOAD_GLOBAL, _STATE_GLOBAL and _STATE_PUBLIC_GLOBAL), read
 *  when a request is counted, and lite-media's daily budgets over every user (LITE_MEDIA_UPLOADS_PER_DAY and
 *  _BYTES_PER_DAY), read when an upload ticket is issued. Those sent to Postgres as an int (the rate ceilings and
 *  LITE_MEDIA_UPLOADS_PER_DAY) are also at most PG_INT_MAX. A value such as "600/min", "60.5", "600 x" or
 *  "3000000000" would otherwise pass here and make every request on those routes fail. A rate ceiling that still
 *  can't be read when a request is counted (one changed after start) is handled there, as a counter that can't answer
 *  is (ratelimit.ts takeRates); the state ceilings are also read at the start of their route's handler
 *  (ratelimit.ts refuseIfClosed), where one that can't be read, or 0, closes its side of the route. */
export function checkEnv(): void {
  env.dbUrl;
  env.network;
  env.minBuild;
  env.rateAuthGlobal;
  env.rateQuoteGlobal;
  env.rateBuildGlobal;
  env.rateUploadGlobal;
  env.rateStateGlobal;
  env.rateStatePublicGlobal;
  env.mediaUploadsPerDay;
  env.mediaBytesPerDay;
}
