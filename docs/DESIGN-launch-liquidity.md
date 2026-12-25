# Launch liquidity: anyone can add to a graduated launch's pool

**Status:** built, 2026-11-28, on `native/launch-liquidity`, for build 35: L1–L6 (contracts' tests, backend,
verifiers, the app) and L7's testnet-qa journey and testnet fee cases (§7.7). Open: the simulator walk of §7.6, and
the mainnet gates of §6 (the ceilings re-measured with aged-state cases). Developer document.

A graduated launch trades in a Soroswap pair. Today only the launch's locked LP is in that pair. This design lets any
user add their own liquidity to it from the launch page, see the position, and take it out again, the way Monday
Trade's "Provide liquidity" works, with one difference: Soroswap pairs are full range, so there is no price range to
set and a position is never out of range.

**Owner decisions (2026-11-28):**

- **DyorHQ takes no cut** of outside liquidity. The transaction calls Soroswap's router directly; no DyorHQ contract
  sits in between, and the LP's whole share of the pool's fee goes to the LP.
- **No new contract.** The contracts stay as deployed; one test is added (§3).
- **Full range now.** Price ranges wait for a concentrated-liquidity venue that is out of beta (§9).

**Facts this design rests on** were read on 2026-11-28 from Soroswap's source (`soroswap/core`, branch `main`) and
this repository:

| Fact | Value |
|---|---|
| Soroswap pair | Constant product (x·y = k), **0.3% fee** on the input side, full range. The pair is its own LP token (SEP-41: `balance`, `transfer`, `total_supply`). The first deposit leaves `MINIMUM_LIQUIDITY` = 1,000 LP units in the pair forever |
| Router `add_liquidity` | `(token_a, token_b, amount_a_desired, amount_b_desired, amount_a_min, amount_b_min, to, deadline) → (amount_a, amount_b, liquidity)`. Uses all of one side and the matching amount of the other at the current reserves; refuses below either minimum |
| Router `remove_liquidity` | `(token_a, token_b, liquidity, amount_a_min, amount_b_min, to, deadline) → (amount_a, amount_b)` |
| Authorization | Both call `to.require_auth()`. Beneath `add_liquidity`: `token_a.transfer(to, pair, amount_a)` and `token_b.transfer(to, pair, amount_b)`, **amounts computed from the reserves at execution**. Beneath `remove_liquidity`: `pair.transfer(to, pair, liquidity)` |
| Pair address | Deterministic: the contract the factory deploys with salt `sha256(xdr(token_0) ‖ xdr(token_1))`, tokens sorted (`soroswap_library::pair_for`) |
| Soroswap protocol fee | A factory switch (`fees_enabled`, `fee_to`), **off on both networks** (`DESIGN-stellar-contracts-v2.md`, venue table). If Soroswap turned it on, one sixth of the fee growth would be minted to `fee_to` as LP at the next deposit or withdrawal, and LPs would keep 0.25% of the 0.3%. Soroswap's switch, not DyorHQ's |
| What an add can't absorb | The user signs the exact transfer amounts. If the pool trades between the build and the transaction's inclusion, the router computes other amounts, the signature no longer matches and the transaction fails: **an add goes through at exactly the reviewed amounts, or no tokens move** (the network fee is still paid). A removal signs only the LP it sends, so it goes through at any price above its minimums |
| One contract call per Soroban transaction | An add is one transaction; "swap half, then add" would be two |
| Launch token transfer lock | Until graduation only the launchpad and the launch's executors can move the token (`contracts/launch-token-v2/src/lock.rs`), so no pool can hold it before then |
| Graduation | `exec-soroswap` seeds a fresh pair and refuses one that already has LP (`PoolNotEmpty`); the LP goes to `lp-locker` forever; with holder sharing on, the pool is excluded from holder rewards in the same transaction (`DESIGN-stellar-contracts-v2.md` §5.5) |
| Locked LP fees | `lp-locker` harvests the locked position's fee growth, measured as its share of √k (`contracts/lp-locker/src/harvest.rs`), and pays it by the launch's pinned `protocol_share_bps` (5,000): half to the treasury, half to the holders (sharing on) or the creator-fee recipient |

---

## 1. What a user gets

| | Monday Trade | DyorHQ (this design) |
|---|---|---|
| Where | A pool's Liquidity panel | The pool's page, opened by Provide Liquidity on the launch page, and Home's Earn holdings |
| Price range | Min and max | Full range: nothing to set |
| In or out of range | Shown; out of range earns nothing | Always earning while the pool trades |
| Deposit | Both tokens in range, one token out of range | Both tokens, at the pool's ratio; enter one, the other follows |
| Fees | Collected with Claim Fee | Added to the position as they are earned; paid out with any removal |
| Add to a position | Add, same range | Add |
| Remove | 25 / 50 / 70 / 100% or custom | 25 / 50 / 75 / 100% |
| Impermanent loss | Explained on a docs page | Explained before the first deposit, with the table of §2.3 |

Liquidity is offered only for a launch that has **graduated to Soroswap**. On the curve the card reads "Liquidity
opens when SYM graduates"; a launch that graduated to another venue, or was refunded, has no card.

## 2. Economics

### 2.1 What an LP earns

The LP's share of the pool is `lp / total_supply`. Every swap leaves 0.3% of its input in the reserves, so each LP
unit is worth a little more after every trade; an LP's fees are that growth on their units. If Soroswap turned its
protocol fee on, the LP would keep 0.25%. Nothing goes to DyorHQ.

The app shows an estimate, labelled as one: **fee APR (last 24 h) = fee rate × 24 h volume × 365 / pool value**.

### 2.2 What it changes for the locked LP

The locked LP earns fees on its share of the pool. Outside liquidity lowers that share: with outside liquidity equal
to the locked liquidity, the treasury and the holders (or creator) receive half as much per trade. In exchange the
pool is twice as deep, so a trade of the same size moves the price half as much, and fewer buys reach the swap
protection's warnings and block (the owner's thresholds of 2026-11-22, being built on `native/swap-tab`). The owner
accepted this trade-off on 2026-11-28. Soroswap pairs are open to anyone, so outside liquidity could arrive through
Soroswap's own site anyway; this design makes it easy in the app.

### 2.3 What the LP gives up

- **Holder rewards.** Launch tokens in the pool belong to the pool, which never earns holder rewards. The add sheet
  says so when the launch shares fees with holders.
- **Impermanent loss.** A full-range position, compared with holding the same two amounts, is worth
  `2·√r / (1 + r)` of the holding when the token's price has changed by a factor `r`:

| Token price | ×0.1 | ×0.25 | ×0.5 | ×1 | ×2 | ×4 | ×10 |
|---|---|---|---|---|---|---|---|
| Position vs holding, before fees | −42.5% | −20.0% | −5.7% | 0 | −5.7% | −20.0% | −42.5% |

  Launch tokens move a lot; the explainer shows this table and says that fees may or may not make up for it.

## 3. Contracts: unchanged

No contract changes and no redeploy. The router, the pairs and the locker already allow outside liquidity, and the
locker stays correct with it:

- A deposit mints `min(a·T/r_a, b·T/r_b)` LP, rounded down, and a withdrawal pays `lp·r/T`, rounded down. Neither
  lowers √k per LP unit, so outside deposits and withdrawals never lower the locked position's value, and never
  look like fee growth.
- The part of an unbalanced deposit above the pool's ratio stays in the reserves for every LP. The locker counts it
  as growth, as it counts any donation, and pays it out like fees.
- With Soroswap's protocol fee on, a deposit or withdrawal first mints the protocol's sixth of the fee growth since the
  previous one. It takes only fee growth, and it happens whether or not anyone else adds liquidity.
- Rounding leaves less than one unit of each token behind, for the LPs who stay. In √k units one unit of a token is
  worth √k / (2 × its reserve), so for a launch pool that is about 100 units: dust, never principal.

**Two new tests** in `contracts/lp-locker/src/test.rs`:

- `outside_liquidity_only_shares_the_fees_and_never_counts_as_growth`, with the protocol fee off and on: an outside
  account doubles a launch's pool through the router, removes half of its LP and then the rest, while the pool trades
  exactly as a twin pool nobody joins and the keeper harvests both after each step. Each outside deposit or
  withdrawal leaves the locked position's value whole and its growth within the rounding dust (and, with the fee off,
  its principal covered); the locker never harvests more from the shared pool than from the twin, on either side.
- `an_unbalanced_outside_deposit_is_a_donation_the_locker_shares`: a deposit with excess quote straight into the pair.
  The locker harvests no more than its share of the excess, valued at the price the outside LP deposited at.

## 4. Backend

Paths are under `backend/supabase/functions/` unless they say otherwise.

### 4.1 Classes, pins and the pair id

- **Fee classes** `lpAdd` and `lpRemove` (`_shared/networks.ts` `FeeClass`/`FEE_CLASSES`; StellarCore `FeeClass`).
  `CALL_CLASSES.soroswapRouter` gains `add_liquidity: "lpAdd"` and `remove_liquidity: "lpRemove"`; step kinds
  `lp_add` and `lp_remove` map to them (`STEP_KIND_CLASSES`, `FeeClass.stepKinds`).
- **A new pinned role `soroswapFactory`**, from `contracts.soroswapFactory` in `networks.ts` through
  `contractAllowlist()` and `backend/scripts/gen-pinned.ts`. It has no functions in the call table: the phone needs it
  only to derive pair ids. `/v1/config` already serves it; LiteClient's config model gains the field.
- **The pair id is derived, never taken from the server**, the same way on both sides (`soroswapPair(factory, a,
  b)`): sort the two contract ids as Soroban orders addresses; salt = `sha256(xdr(ScAddress token_0) ‖ xdr(ScAddress
  token_1))`; id = `sha256(HashIdPreimage::ContractId {networkID, FromAddress {factory, salt}})`. StellarCore already
  derives asset contract ids this way (`TxVerifier.swift`, the `FromAsset` preimage).

### 4.2 Reads

- `GET /v1/launches/:token/state`: `status.actions.addLiquidity`, true when the launch has graduated, its graduated
  venue is Soroswap and its pair is known (`LaunchStatusV2`, `_shared/launchpad_v2.ts`).
- **New** `GET /v1/launches/:token/liquidity` (a viewer route, counted against the live-read ceiling): `{open, token,
  pair, quote, pool: {tokenReserve, quoteReserve, totalLp, lockedLp, usersLp, feeBps: 30, volume24hQuote,
  feeApr24hBps, holderSharing}}`, closed (`open` false) until the launch graduates to Soroswap. Reserves and supply are
  read live from the pair; `lockedLp` is the locker's position (`lockedPositionOf`); `usersLp = totalLp − lockedLp −
  1,000`; the volume is `lite.pool_swaps`' last 24 h; the APR is `feeBps × volume × 365 / (2 × quoteReserve)`. Amounts
  are base units: the app values them with the launch page's prices.
- **New** `GET /v1/liquidity/positions[?token=]` (a viewer route about an account): `{positions: [{token, symbol, quote,
  pair, lp, shareBps, tokenAmount, quoteAmount, feesEarned: {token, quote} | null, vsHoldQuote | null, basisKnown,
  pending, valueUsd, reserves}]}`, the 50 most recently changed. For the owner the LP is read live (`pair.balance`);
  the cost basis comes from §4.6; `pending` while the live LP isn't yet what the indexer recorded; `valueUsd` what it
  would withdraw now, the coin at the pool's price (about twice its quote side), in the quote's USD; `reserves` the
  pool it was valued with, which the phone prices a removal from. Positions are read at most 8 at once. The public view
  (a watched account) reads no balance: its indexed LP, each pool at most a minute old (shared by every caller), and
  no cost basis (`feesEarned` and `vsHoldQuote` null), as holdings' public view leaves DyorHQ's history out. With `?token=` it answers that pool alone, live, even before the indexer
  has seen it.
- **`GET /v1/holdings`** gains `liquidity` (the same rows, the account's indexed positions) as part of Earn: read with
  Blend's positions, failed with them, and counted in `totals.earn`, so Home's figures need nothing new. A position's
  24-hour change is worked out from its two coins': valued at the pool's price it moves as √(coin's USD price × quote's
  USD price), so 1 + c = √((1 + c_coin)(1 + c_quote)) (fees aside). Without either change it is left out of
  `change24h`'s figures, as an unpriced holding is.

### 4.3 Adding

- `POST /v1/liquidity/quote {token, side: "token" | "quote", amount}` → `{tokenAmount, quoteAmount, lpEstimate,
  shareAfterBps, reserves}`. The other side is the router's own figure, `floor(amount · r_other / r_side)`. Nothing is
  stored. The app prices adds itself (below); the quote stays for other clients.
- **The phone prices the add.** When the review opens, the phone reads the pool (`GET /v1/launches/:token/liquidity`)
  and works out the exact pair itself (`LiquidityMath`: the amount typed and the router's figure for the other side,
  or Max: the side that runs out first against both balances). It sends both amounts.
- `POST /v1/liquidity/add {token, tokenAmount, quoteAmount}` → a plan of one step `lp_add`, built only when the two
  amounts still fit the pool (`checkAddFits`: the router's quote for `tokenAmount` is `quoteAmount`), else 409
  `pool_moved` (`detail.action` "add"). Also refused with 422 `liquidity_closed` unless `actions.addLiquidity`,
  `amount_too_small` when either side is 0, 409 `not_enough_balance` for the launch token or a quote other than XLM,
  and by the plan's affordability check for XLM. So the plan can't differ from what the phone binds because the pool
  traded between the phone's read and the build: it is refused with words, and trying again prices it afresh.
- **Builder:** `invoke(router, "add_liquidity", [token, quote, a, b, a, b, user, now + 600])`, so **desired =
  minimum**. The step is built when the review opens, and signed as built when the user confirms. A pool that moves
  during the build makes the simulation fail with the router's `InsufficientAAmount`/`InsufficientBAmount` (also
  `pool_moved`). One that moves after it, while the review is open or before inclusion, makes the add fail on chain
  (`function_trapped`): nothing is added, the network fee is paid, and the app says so (§5.2).
- **Intent:** `kind: "lp_add"`, `spend {token: a, quote: b}`, `calls [{contract: router, fn: "add_liquidity"}]`,
  `liquidity {pair, token, quote, tokenAmount: a, quoteAmount: b}`, and display fields (symbol, quote code, venue).

### 4.4 Removing

- **The phone prices the removal.** When the review opens, the phone reads the position and its pool live
  (`GET /v1/liquidity/positions?token=`, whose rows carry the `reserves` they were valued with) and works out the LP
  (`bps = 10000` the whole balance, otherwise `floor(balance · bps / 10000)`), each side's estimate `floor(lp · r /
  T)` and its minimum `estimate · (10000 − slippageBps) / 10000`, as swaps compute `minOut`, with the swap's saved
  slippage. It sends the LP and both minimums.
- `POST /v1/liquidity/remove {token, lp, minToken, minQuote}` → a plan of one step `lp_remove` of exactly those,
  built only while they still hold (`checkRemoval`): 422 `nothing_to_remove` with no LP, 409 `position_changed` when
  the account holds less LP than that now, 422 `amount_too_small` when a side would pay nothing, 409 `pool_moved`
  (`detail.action` "remove") when the pool now pays less than a minimum. The display's share removed is worked out
  from the LP held. A 100% removal takes the balance the phone read; LP that arrives between the read and the build
  stays.
- **Builder:** `invoke(router, "remove_liquidity", [token, quote, lp, minToken, minQuote, user, now + 600])`.
- **Intent:** `kind: "lp_remove"`, `spend {pair: lp}`, `receive {token: minToken, quote: minQuote}`, `calls
  [{contract: router, fn: "remove_liquidity"}]`, `liquidity {pair, token, quote}`, display fields (share removed,
  estimates).

### 4.5 The verifier rules

In `_shared/verify.ts` `CALL_RULES` and `TxVerifier`'s router cases, with the same rules and reasons:

| | `add_liquidity` (8 arguments) | `remove_liquidity` (7 arguments) |
|---|---|---|
| Recipient | `to` (argument 6) is the user | `to` (argument 5) is the user |
| Tokens | Arguments 0 and 1 are the intent's `liquidity.token` and `liquidity.quote`: the token is a launch-token-v2 contract (its runtime WASM hash, as launch trades check), the quote a pinned token | The same |
| Amounts | Desired equals minimum on both sides (2 = 4, 3 = 5), each equal to the intent's amount for that token | `liquidity` equals `intent.spend[pair]` and is positive; both minimums are at least `intent.receive` |
| Pool | `soroswapPair(pinned factory, token, quote)` equals `intent.liquidity.pair` | The same |
| Authorization beneath the call | Exactly two nodes without children: `token.transfer(user, pair, a)` and `quote.transfer(user, pair, b)` | Exactly one node without children: `pair.transfer(user, pair, lp)` |

- The existing walk (every node a spend of the user's own tokens, outflow within `spend`) still runs; the new rules
  add the destination (the derived pair) and the exact node count.
- The router's `deadline` isn't checked, as for swaps: the transaction's own time bound (at most 30 minutes) limits
  it.
- The server's allowlist learns the launch token from the intent's `liquidity.token`, as `launchTokensIn`
  (`_shared/plans.ts`) learns it from `calls` today.
- Archived pair entries are restored inside the call by the network (automatic restore since protocol 23);
  `restorable()` stays limited to listed contracts.
- The vector "function without a rule" (`backend/tests/vectors/gen-vectors.ts`) calls `add_liquidity`; it moves to a
  router function that still has no rule, `swap_tokens_for_exact_tokens`. The cases that name `add_liquidity` in an
  intent whose transaction swaps ("function not in intent", and its test in `verify.test.ts`) still hold.

### 4.6 Positions and fees earned

Soroswap keeps no per-LP fee record, so the indexer keeps each position's cost basis.

- `lite-indexer/jobs/watch.ts` already decodes the pair's `deposit`, `withdraw`, `swap` and `sync` for reserves and
  trades (`decodePairEvent`). It now also keeps a deposit's `to`, `liquidity`, amounts and reserves, a withdrawal's
  shares, amounts and reserves, and the pair token's `transfer` events, which it ignores today.
- **Migration 24** (`20261222000024_lite_lp_positions.sql`):
  - `lite.lp_events (event_id, token, pair, account, kind, lp, amount_token, amount_quote, reserve_token,
    reserve_quote, tx_hash, ledger, ts)`, kind one of `deposit`, `withdraw`, `transfer_in`, `transfer_out`;
  - `lite.lp_positions (pair, account, token, lp, principal_root, deposited_token, deposited_quote, basis_known,
    updated_ledger)`;
  - `lite.record_lp_event(…)`, which records an event once and applies it to its position in one statement;
  - both tables in `jobs/reset.ts` `INDEXED_TABLES` (the pairs' events are read by the same watcher as their swaps),
    with lite_api's TRUNCATE and DELETE on them, RLS and its policy.
- **Rules:** a deposit to an account adds its `liquidity`, adds its √k value to `principal_root` and adds the deposited
  amounts. Its √k value is `liquidity · isqrt(r_t · r_q) / (T + liquidity)`, with the supply before it worked out from
  the deposit itself: the pair minted `min_i(a_i · T / r_i)` rounded down, so `T` is the largest `ceil(liquidity · r_i
  / a_i)`, within a unit of the deposit's LP (no table of the supply needed, and an account's deposit reads right even
  when the indexer saw none of the pool's history before it). LP leaving the account (any transfer out, including the one into
  the pair before a withdrawal) lowers `lp`, `principal_root` and the deposited amounts pro rata. LP arriving by
  transfer adds to `lp` and sets `basis_known = false`. The locker and the pair are never positions.
- **Fees earned**, at read time with live reserves and supply: `value = lp · isqrt(r_t · r_q) / T`; `growth = max(0,
  value − principal_root)`; in each token `growth · r_i / isqrt(r_t · r_q)`. This is the locker's own measure
  (`contracts/lp-locker/src/harvest.rs`; `harvestRound` in `_shared/launchpad_v2.ts`), moved into one helper both use.
- **Compared with holding:** the position's value now (both sides at the pool price, in the quote) against
  `deposited_token · price + deposited_quote`, fees included. Shown only when `basis_known`.
- **Networks without a v1 launchpad** (testnet-qa, mainnet): v2 hands each launch token (at its launch) and each
  graduated Soroswap pair to `jobs/watch.ts`, which reads them there too and skips only the v1 take-up (nothing to read
  until something is handed over).

### 4.7 Fees, limits and plumbing

- **Fees:** user-paid, like every step after setup (`payerOf`). `DEFAULT_ESTIMATES` (`_shared/fees.ts`) and DyorLite's
  `StellarFees.swift` have `lp_add` and `lp_remove`. `measure-fees.ts` classes `add_liquidity` and `remove_liquidity`
  only into a launch pool with a pinned quote, and both classes are `TOKEN_TOUCHING`. `fee-simulations.testnet.json`
  holds the journey's recorded first add (853,597) and half removal (84,778). `MAINNET_USER_CAPS`: lpAdd 1,710,000 /
  1,720,000 (2 × the first add); lpRemove keeps the swap class's 1,230,000 / 1,240,000, above 2 × its measure, as an
  exception until an aged-state removal is recorded (a mainnet gate, §6). Testnet's ceilings stay off.
- **`_shared/plans.ts`:** `STEP_KINDS`; `specXlmSpend` counts an `lp_add`'s XLM side; `outcomeOf` reads the router's
  tuples (`(a, b, liquidity)` and `(a, b)`); `sectionOf` puts `lp_add` and `lp_remove` in `earn`.
- **Routes:** `lite/routes/liquidity.ts`, registered in `lite/index.ts` (`MODULES`, and `ROUTE_RATES` for the three
  POST routes; `router.test.ts` requires a rate for each). Types in `_shared/contract.ts` (`StepKind`, requests,
  responses, `Routes`); titles in `_shared/activity.ts`; `docs/API-lite.md`.
- **Phone caps:** an add caps the launch token (`.token(contract:code:decimals: 7)`) and the quote (`pinnedLimit`); a
  removal caps the LP (`.token(contract: pair, code: "SYM/XLM LP", decimals: 7)`).

## 5. The app

All new Swift lives under `app/ios/DyorHQ/Lite/`; the rules (amounts, shares, minimums, fees earned) live in DyorLite
and are tested without UI.

### 5.1 The launch page

`Lite/Launch/StellarLaunchDetailView.swift`, `graduationSection`, case `.graduated`: under "Swap SYM on Soroswap" sits
**Provide Liquidity**, shown when the launch state's `actions.addLiquidity` is true (§4.2), which the server sets only
for a launch graduated to Soroswap. With it, when the account holds LP, a **Your liquidity** row (what it would withdraw
now, in both tokens). The button opens the pool's page (`Lite/Launch/StellarLiquidityPoolView.swift`):

- **Header:** the pair, its venue and fee, the pool's own price ("1 SYM = 0.0125 XLM", the quote reserve over the
  coin's), the day's volume and the pool's total liquidity (twice its quote side), both in the quote asset.
- **Price:** the coin page's chart.
- **Foot:** **Swap** and **Add liquidity**.
- Every position covers the whole price range: the pool is Soroswap's, which has no ranges. The add sheet says so
  (Full range, Current price, Min price 0, Max price ∞) above its two amounts.

The page's **Liquidity** section:

- **Pool:** fee 0.3%; est. fee APR (last 24 h); depth as **Locked forever** (the locker's share) and **Added by
  users** (the rest), each in both tokens.
- **Your liquidity**, when the account holds LP: your share ("<0.01%" for a sliver), what it would withdraw now in
  both tokens, and fees earned ("Updating…" while the indexer hasn't read the latest add or removal, "Not known" for LP
  that came from another account, "—" for a watched account, whose public view has no cost basis). **Remove
  liquidity**, for an account that can sign.
- The section's footer: "Anyone can add liquidity to this pool and earn a share of its fee. Alliodesk takes no share of
  what your liquidity earns." (The coin page's graduated footer keeps the locked liquidity's fee split, Alliodesk's
  share included.)
- On the curve, the ticket's footer gets one line: "Liquidity opens when SYM graduates."
- **Reads:** the coin page reads the pool and the viewer's position (`StellarLiquidityReads`) with its own parts, and
  the pool's page reads them itself while it is open (a page under another stops its reads): at once, then every 20 s
  while the app is active, and on Retry, a pull to refresh or a settled action. The viewer is any
  account in view: the owner's position live, a watched account's indexed one.
- **Sheets:** the pool page's List presents the explainer, the add and the removal (`StellarLiquiditySheet`); a Section's
  rows come and go as it scrolls, so none of them hosts one. Each review is the existing `StellarConfirmationSheet`.
  `StellarReviewConfirmTests` lists the new file with 2 sheets; the launch page's count stays 11.

### 5.2 Add liquidity (`Lite/Launch/StellarLaunchLiquidityView.swift`)

- **First time only:** an explainer sheet: how fees are earned, the table of §2.3, holder rewards (when the launch
  shares fees with holders), and that the position can be removed at any time. "Got it" is remembered per account.
- **Two linked amount fields** (`StellarAmountField`), SYM and the quote, each with Max, and what the account can add
  under them ("Available: …": for XLM, what is left once the fee and the minimum balance are kept back,
  `store.maxAmount(asset:stepKind: "lp_add")`). Typing one fills the other at the pool's ratio. Max fills both with
  the side that runs out first, and the review prices Max again against both balances, so a price move since can't
  take more than either; with nothing of one side, Max fills the pressed field and the shortfall says what is missing.
  Not enough of the coin: "Get SYM" opens Swap to buy it; not enough of a quote other than XLM: "Get USDC", as the
  curve ticket offers it. Not enough XLM reads "Not enough XLM (the network fee and minimum balance stay)."
- **Rows:** pool share after; est. fee APR; "SYM in the pool doesn't earn holder rewards" when sharing is on.
- **No slippage setting.** An add goes through at exactly the reviewed amounts or not at all (facts table), so the
  sheet says "The review prices your add again and shows the exact amounts you add. If the price moves before they
  land, nothing is added, only the network fee is paid, and you can try again."
- **Review** rows: Pool (SYM/XLM · Soroswap), then the shared rows: what you pay (both tokens, exact, as the review
  priced them) and the network fee. The share after is the sheet's estimate; the review doesn't repeat it, since it
  prices the add again.
- **While the sheet is open** it follows the page's reads of the pool (every 20 s), so its linked amounts, shortfall
  and share use the pool as last read.
- **Pool moved:** before anything is signed (the build), "The pool's price moved before your liquidity was added.
  Nothing was sent. Try again for the new price."; closing the review and tapping Review again prices it afresh. After
  the signature (`function_trapped` on chain), "…Only the network fee was paid. Try again for the new price."

### 5.3 The position and removing

- **The position** is the pool page's Liquidity section (§5.1); the launch page shows it under Provide Liquidity, and Home's Earn holdings open that page.
- **Remove:** a segmented 25 / 50 / 75 / 100%; you receive (estimated, fees included) both tokens; the slippage, which
  is the swap's saved per-account setting, range and `SlippageSheet` (`StellarSwapModel`, default 1%). The review
  prices it again from the position and pool read then (§4.4) and shows Pool, then the shared rows: what you pay (the
  LP, "SYM/XLM LP"), the minimum of each token (the coin by its ticker) and the network fee. A pool that moved past the
  minimums, or a position that changed, is refused before anything is signed, with words, and closing the review and
  tapping Review again prices it afresh (Review stays off for a removal that would pay nothing on a side); a move after the signature fails it on chain ("…Only the network fee was paid. Review again for a new
  price.").

### 5.4 Holdings, Activity, notifications

- **Home:** a Liquidity row per position (holdings' `liquidity`, §4.2) in My Holdings' Earn tab, after the Blend
  loans: the pool, the account's share and its value, counted in Earn's total by the server; it opens the coin's Launch
  page, which shows the position under Provide Liquidity, the way to the pool's page. Portfolio's My Holdings lists tokens only (Blend positions aren't
  in it either), so it gains no row. Adds and removals are in section `earn`: they show in Activity under Earn, and
  Portfolio's Earn network fees include theirs, while its Earn trades, volume and P&L stay Blend's (`portfolio.ts`
  counts `earn_deposit` and `earn_withdraw` only; counting liquidity there is §9's).
- **Activity** is the server's (`/v1/activity`, titles in §4.7); DyorLite's `StellarActivityPresenter` words the two
  new kinds ("Added 1,000 XLM and 52,400 SYM to SYM/XLM", "Removed 50% of SYM/XLM: 512 XLM and 26,900 SYM"). Section
  `earn`, so `StellarActivityRecorder` and its exhaustive switch need no new case. Settled adds and removals notify
  like other settled actions and open `stellar:launch/<C…>`.

### 5.5 Strings

New keys in `StellarLaunch`, `StellarHome` and DyorLite's `Localizable` (titles, activity, errors), in all five
languages (en, es, fr, zh-Hans, ko), with the catalogs' own terms (fr "slippage", "gradué"; ko "홀더 보상"). Chips and stats are `[tight]`; Soroswap, XLM, USDC and the coin's symbol are
never translated. `check-lite-strings.py` and `scripts/dev/check-strings.py --enforce` must pass.

## 6. Security

What the design holds to, and where:

- **No DyorHQ contract in the path, and no cut.** The user calls Soroswap's pinned router. Tokens move only between
  the user and the pair; LP is minted only to the user (§4.5).
- **The pool is the real one.** Both verifiers derive the pair from the pinned factory and the two tokens; the
  server's word for it is checked, never trusted (§4.1).
- **The pool is the launch's own.** Which pinned quote the step names is the server's word, so before signing a
  liquidity step the phone reads the launch's own quote from launchpad v2's record on the pinned RPC
  (`LaunchRecordV2`, `PlanRunner`) and refuses any other ("the pool isn't the launch's own"). With the factory's pair
  for the token and that quote, the step can only go into the pool the launch graduated into.
- **Only launch pools.** One side must be a launch-token-v2 contract (by its runtime WASM hash), the other a pinned
  quote.
- **The phone signs nothing it didn't review.** An add's authorization holds exactly the two reviewed transfers into
  the derived pair; a removal's exactly the reviewed LP. Any other node, destination or amount is refused before
  signing.
- **An add can't be sandwiched.** A trade that moves the pool before inclusion makes the add fail, and no tokens move (only the network fee is paid)
  (facts table). A removal is held to its minimums.
- **Before graduation nothing can happen.** The server refuses, and if it didn't, the token's transfer lock would make
  the transaction fail.
- **The locked liquidity stays whole.** §3's argument and test.
- **Spend caps** on the phone cover both sides of an add and the LP of a removal (§4.7).

**Mainnet gates:** `soroswapFactory` in the mainnet pins, and the `lpAdd` and `lpRemove` ceilings re-measured on
mainnet **with aged-state cases**: an add and a removal with the account's LP balance archived, and one with its coin
balance archived too, simulated under protocol 30 as the other classes' aged-state cases were and recorded in the
simulations file, so the ceilings cover an inline restore. A removal measured fresh (84,778) would set lpRemove at
170,000, too low to remove a position held past its entry's life; never paste a ceiling below the aged-state case.

## 7. Verification

1. **Contracts:** the lp-locker test of §3, with Soroswap's protocol fee off and on.
2. **Backend:** unit tests for the rules, the builders, the routes' rates and errors, `watch.ts`' new decoding and
   the cost-basis rules; SQL tests for the three tables; API fixtures; `measure-fees.ts` classifying both calls.
3. **Parity:** the shared vectors equal on both sides (StellarCoreTests and `verify.test.ts`): one accepted add and
   removal, and one refusal per rule of §4.5. Pair-derivation vectors: every testnet launch pool's id, derived, equals
   `lite.launches.pair`.
4. **DyorLite:** `LiquidityMath` (the other side's amount, Max against both balances, a removal's LP, estimates and
   minimums, impermanent loss) against figures the backend's helpers give for the same pool. Fees earned and the
   comparison with holding are the server's (§4.6).
5. **App:** `StellarReviewConfirmTests` with the new screen; both string checks. DyorLite's `LiteStoreTests` check that
   an add (typed and Max) and a removal are priced from a fresh read and send exactly the figures they bind.
6. **Journey** on a fresh local stack and the simulator: create and graduate a QA launch; account B adds liquidity;
   account C swaps back and forth; B's position shows fees earned; B removes 50%, then 100%; the launch page, Home's
   Earn holdings and Activity show each step. Pool moved: a swap lands between B's sheet and the review's build (the
   review says nothing was sent, and reviewing again succeeds), and one lands between the build and the confirmation
   (the add fails on chain with only the fee paid).
7. **testnet-qa:** the same journey on a graduated QA launch, with the fees of both classes measured. Testnet resets
   on 2026-12-16, which wipes every pool: a journey after that date needs a new graduated launch.

## 8. Work packages

| Package | What | Needs |
|---|---|---|
| **L1** | The lp-locker test (§3). Contracts only, no contract code changes | — |
| **L2** | Classes, the `soroswapFactory` pin, pair derivation and both verifiers' rules (§4.1, §4.5): `networks.ts`, `verify.ts`, `Network.swift`, `TxVerifier.swift`, `gen-pinned.ts`, `gen-vectors.ts` and its vectors, `measure-fees.ts` classification | — |
| **L3** | Reads, quote and builders (§4.2 except holdings, §4.3, §4.4, §4.7): `_shared/liquidity.ts`, the routes, `plans.ts`, `contract.ts`, `fees.ts`, `activity.ts`, `launchpad_v2.ts`, `API-lite.md` | L2 |
| **L4** | Positions (§4.6) and their route: `watch.ts`, migration 24, `reset.ts`, `liquidity.ts`' positions read, the SQL and unit tests | — |
| **L5** | Packages: DyorLite's plans, `LiquidityMath`, caps, fee estimates and Activity wording; LiteClient's models | L2, L3 |
| **L6** | The app (§5): the launch page block, the add and remove sheets, the position view, holdings rows, strings, tests | L4, L5 |
| **L7** | The journeys and fee measurement (§7.6, §7.7) | All |

L1, L2 and L4 can run side by side: they touch different files.

## 9. Later

- **One-asset deposit.** Swap half, then add: two transactions under one confirmation, the second built after the
  first confirms.
- **Adds that fail often.** If testnet shows busy pools failing adds often, the runner could rebuild a moved add
  once and sign it under the same confirmation when the new amounts stay close to the reviewed ones. Accepting a
  range of amounts on chain would need a helper contract, which is the owner's decision.
- **Price ranges.** Aquarius advertises concentrated-liquidity pools; its SDK still calls them beta, with the
  contracts under outside audit (read 2026-11-28). A range position there would be a second pool beside the locked
  Soroswap pair, which the swap router already routes across.
- **Earn lists pools.** The Earn tab could list graduated pools by fee APR beside Blend.
- **More on the position.** Its value in dollars, "compared with holding" (the server already sends `vsHoldQuote`) and
  depth in dollars.
- **Portfolio counts liquidity.** Portfolio's Earn volume and P&L could count adds, removals and fees earned beside
  Blend's deposits and withdrawals.
