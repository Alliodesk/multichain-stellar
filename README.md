# Alliodesk on Stellar

[![contracts](https://github.com/Alliodesk/multichain-stellar/actions/workflows/contracts.yml/badge.svg)](https://github.com/Alliodesk/multichain-stellar/actions/workflows/contracts.yml)
[![backend](https://github.com/Alliodesk/multichain-stellar/actions/workflows/backend.yml/badge.svg)](https://github.com/Alliodesk/multichain-stellar/actions/workflows/backend.yml)
[![ios](https://github.com/Alliodesk/multichain-stellar/actions/workflows/ios.yml/badge.svg)](https://github.com/Alliodesk/multichain-stellar/actions/workflows/ios.yml)
[![leak-guard](https://github.com/Alliodesk/multichain-stellar/actions/workflows/leak-guard.yml/badge.svg)](https://github.com/Alliodesk/multichain-stellar/actions/workflows/leak-guard.yml)

**Your all-in-one crypto app.** Alliodesk (formerly DyorHQ) is self-custodial crypto on Stellar. From one account on
an iPhone you swap across Stellar venues, earn interest, launch coins and pay many addresses at once. An account takes seconds to create, with no KYC wall, no
seed phrase to write down and no XLM to buy first.

> **Status: live on Stellar testnet.** Test assets have no value. Mainnet and the App Store release are next on the
> [roadmap](#roadmap).

[How to run](#how-to-run) · [Website](https://alliodesk.com) · [Docs](https://alliodesk.gitbook.io/docs) · [X](https://x.com/alliodesk) ·
[Contracts on StellarExpert](#deployed-contracts-testnet)

## Try it

Alliodesk is in beta on TestFlight, for iPhone: **[testflight.apple.com/join/24dvKxKu](https://testflight.apple.com/join/24dvKxKu)**

1. Open the link above on your iPhone.
2. Download TestFlight if you don't have it. It is Apple's app for testing apps in beta before they reach the App Store.
3. Install Alliodesk and get started. The setup screen gives you free test XLM, so you can swap, earn, launch and
   disperse straight away.
4. Share your feedback on the app, through TestFlight or at [team@alliodesk.com](mailto:team@alliodesk.com).

## How to run

None of this needs an environment variable, a key or an account with us. Clone the repository first:

```bash
git clone https://github.com/Alliodesk/multichain-stellar.git && cd multichain-stellar
```

**The app, in the iPhone simulator.** One command builds it and opens it on our hosted testnet backend. It needs a Mac
with Xcode 26 or later, an iPhone simulator on iOS 18 or later, and XcodeGen (`brew install xcodegen`). The first build
takes several minutes.

```bash
scripts/run-app.sh
```

This build has no Apple, Google, email or passkey sign-in, because those need credentials that aren't in the repository.
Tap **Choose how to continue**, then pick one:

- **Recovery phrase or secret key** lets you use everything. Make a testnet keypair in
  [Stellar Lab](https://lab.stellar.org/account/create) and paste its secret key. Never paste a real wallet's key.
- **Watch an address** lets you look around without a key. Our test account is
  `GAWRXEWU25ASWYR6JNN7ZYXC6MCOVWXTIJA5VSXCQAW5EFR7RXBB3DN2`.

**The live backend.** It answers without signing in, for example with the coins launched so far:

```bash
curl https://fmnjqrguvopusfufmirs.supabase.co/functions/v1/lite/v1/launches
```

**The tests.** [Build and test](#build-and-test) has the commands for the contracts, the backend and the on-device
verifier.

---

## The problem

Crypto is fragmented and hard to enter. A newcomer signs up on an exchange, waits on KYC, learns P2P to buy a first
coin with local currency, then needs a different app to swap, another to earn and another to launch or pay people.
Self-custody adds a seed phrase to protect and a fee token to hold before anything works. Most people stop at the first
step.

## What Alliodesk does

Alliodesk brings the main things people do with crypto into one self-custodial app, for newcomers, active crypto users
and businesses alike.

| Product | What you do | Runs on |
|---|---|---|
| **Swap** | Swap any Stellar token. Each swap asks three venues at once and goes through the best answer, with price-impact protection. | Soroswap, Aquarius, Stellar DEX |
| **Limit orders** | Name your price instead. The order waits on Stellar's own order book, your funds stay in your account until it fills, and you can cancel it at any time. | Stellar DEX |
| **Earn** | Lend XLM or USDC and earn interest. Withdraw whenever the pool has liquidity. | Blend |
| **Launch** | Fair-launch a coin on a bonding curve, paired with XLM or USDC. At graduation its liquidity moves to a Soroswap pool and is locked forever. | Alliodesk Launchpad contracts |
| **Launch liquidity** | Add your own liquidity to a graduated coin's pool, earn its trading fees, and take it out whenever you want. | Soroswap |
| **Disperse** | Pay up to 100 addresses in one confirmation: type them, paste a list or import a CSV. | Alliodesk Disperse contract |

Around these sit the parts every wallet needs: a Home overview, a Portfolio with volume and fees paid, send and
receive, a public profile with an @handle, and notifications. The app ships in English, Spanish, French, Simplified
Chinese and Korean.

### Onboarding in seconds

- **Sign in with Apple, Google, an email code or a passkey.** Existing wallets can be imported, and any address can be
  watched without a key.
- **No XLM needed to start.** Alliodesk sponsors the account's reserves and its USDC trustline and pays the setup fee, so
  a new account is created with 0 XLM from a single signature.
- **No seed phrase by default.** A passkey account derives its key from the passkey each time it signs; a 24-word
  backup can be exported at any time and opens the same wallet in any SEP-5 Stellar wallet.

## Built during Stellar Hacks: Full Orbit

The submission period opened on 14 December 2026 at 16:00 UTC. This is what was written after that, and what was already
there.

**New in this period**

- **Limit orders, switched on and reworked** ([PR 31](https://github.com/Alliodesk/multichain-stellar/pull/31)). Swap has an
  Instant | Limit switch and a new order form. It says whether an order fills now, fills partly or waits, shows recent
  fills, and stops you from trading against your own open order. The server side and a first form were written on
  5 December and had been left switched off.
- **Candlestick charts** ([PR 31](https://github.com/Alliodesk/multichain-stellar/pull/31)). XLM's page draws live candles
  from Stellar's mainnet exchange.
- **Launch liquidity, finished and shipped** ([PR 32](https://github.com/Alliodesk/multichain-stellar/pull/32)). It moved
  onto the current app, with its own pool page and review fixes. Most of its code (the design, the server, the
  on-device checks and the first screens) was written on 28 November, on a branch that hadn't been merged.
- **Steadier fees** ([PR 32](https://github.com/Alliodesk/multichain-stellar/pull/32)). A Soroban transaction leaves room for
  the network's rent price to rise before it lands. What isn't used is refunded.
- **A new sign-in screen** ([PR 30](https://github.com/Alliodesk/multichain-stellar/pull/30)) with a film behind it, and
  outside links that can change without a new build.

No contract was written or deployed in this period.

**What was already there.** The contracts (deployed on 15 October and 18 November), sponsored onboarding, Swap, Earn,
Launch, Disperse, Portfolio, profiles, and the backend and indexer behind them. The app was called DyorHQ until the
morning of 14 December.

**On testnet.** Each of these is a real transaction from this period, made with our own test accounts:

| What | Transaction |
|---|---|
| Limit order: placed, then cancelled | [`6af0cbf8…`](https://stellar.expert/explorer/testnet/tx/6af0cbf89db91f0c95c940480a1d8912920d817354f2b4e47ca3126b316c069a) · [`8e85f2e2…`](https://stellar.expert/explorer/testnet/tx/8e85f2e2d0b4cbd3728489f4d3ca8eb2d6a241c6ed5bd8c603151f3ebca231c9) |
| Launch liquidity: added, then removed | [`cbf78628…`](https://stellar.expert/explorer/testnet/tx/cbf786282edf2d4cef325aa861675b697f1030cfec4968905918e0803de00bc3) · [`5fd7be6b…`](https://stellar.expert/explorer/testnet/tx/5fd7be6bbfe4b5c12784a1e8b3e317f7a313bed06cba72ba867e0c03d4fa6df4) |
| Account and USDC trustline created with 0 XLM, sponsored | [`53df5459…`](https://stellar.expert/explorer/testnet/tx/53df54597bb495ed2dde8ce9069a4c61e8778bb7f82dc566759af1a0b32f18f4) |
| Swap through the Stellar DEX, and through Soroswap | [`ae7d8bae…`](https://stellar.expert/explorer/testnet/tx/ae7d8baeadb2814bec94ea5ba2a0773b07e7d009a0bfb9625e83f10ba395ba09) · [`ffaa4aa8…`](https://stellar.expert/explorer/testnet/tx/ffaa4aa864812082354ed10699737da60e3dcb69c6947c5d6afd65595812f96c) |
| USDC lent on Blend | [`6aba3251…`](https://stellar.expert/explorer/testnet/tx/6aba3251ab180813c1e74c288042df88e1e8b232d3f1740e9d5531a44b870472) |
| Coin launched | [`d04fea5c…`](https://stellar.expert/explorer/testnet/tx/d04fea5ce5a08653dcf4c3e9b44074dfb7df94a75a170d28e37dd1171a6d9a2d) |
| 100 addresses paid, in two transactions of 50 | [`2b12edfc…`](https://stellar.expert/explorer/testnet/tx/2b12edfc145dbd89f9901b31c1f953d9aeb74706e0b8403fe7ddace038e3883b) · [`5f736944…`](https://stellar.expert/explorer/testnet/tx/5f7369442a966f1e5d859c343d53bf696b669c2304f5c8a2f3dc3120f02e779a) |

The latest coin to graduate did so before the period, on 3 December: [`7bf2d95a…`](https://stellar.expert/explorer/testnet/tx/7bf2d95a65587ebb6bed7c8603f88a1e32acd56f01dd1988474ea19acf69f6e2).

## What is limited today

- **Testnet only.** Nothing here has real value. Test assets have no market, so XLM and USDC are shown at mainnet prices.
- **Earn's USDC** is the test USDC of Blend's own testnet pool, which you get by swapping in the app.
- **Limit orders** cover the listed classic assets, which on testnet means XLM and USDC. The testnet order book is thin,
  so an order can wait a long time.
- **Aquarius** often has no testnet route the app can use. The other two venues then quote alone.
- **Notifications** come from the app itself, after your own actions. Nothing is pushed when an order fills while the
  app is closed.
- **Accounts from Apple, Google or email** can't export their key yet. Passkey and imported accounts can.
- **No external audit yet.** One is planned before mainnet.

## How it uses Stellar

| Stellar feature | How Alliodesk uses it |
|---|---|
| **Soroban smart contracts** | The Launchpad, launch token, LP Locker, Soroswap graduation executor and Disperse are Alliodesk's own contracts, in Rust (`soroban-sdk` 26, OpenZeppelin `stellar-tokens`). |
| **Sponsored reserves** (CAP-33) | A new account and its USDC trustline are created inside a sponsoring sandwich, so the user starts with 0 XLM. |
| **Fee-bump transactions** (CAP-15) | Alliodesk's sponsor pays the fee for account setup only. Every later transaction is paid by the user at the normal network fee. |
| **Classic accounts and SEP-5** | Every account is a normal G-account, which exchanges and anchors can pay. Passkey and recovery-phrase accounts derive their ed25519 key on the phone (`m/44'/148'/0'`), so they open in any SEP-5 wallet. |
| **SEP-41 tokens and Stellar Asset Contracts** | Launched coins are SEP-41 tokens with optional holder rewards. XLM and USDC are used through their asset contracts. |
| **Stellar DEX and path payments** | The built-in exchange is one of the three swap venues, and limit orders are its native offers. |
| **Stellar RPC** | The primary data plane for simulation, submission, ledger reads and the indexer. |
| **Ecosystem protocols** | Soroswap and Aquarius for swaps, Soroswap for graduated coins' liquidity, Blend for lending. |

## Architecture

The server builds transactions, but it cannot make a user sign anything they did not approve. The phone decodes every
transaction, checks it against the review the user confirmed and against contracts pinned in the app, and only then
signs.

```mermaid
flowchart LR
  subgraph Phone["iPhone app (SwiftUI)"]
    UI["Review screen"]
    V["On-device verifier"]
    K["Key: passkey, Privy or Keychain"]
  end
  subgraph Backend["Backend (Supabase)"]
    API["API: builds unsigned transactions"]
    IDX["Indexer"]
    DB[("Postgres")]
  end
  subgraph Stellar["Stellar testnet"]
    C["Alliodesk Soroban contracts"]
    P["Soroswap · Aquarius · Stellar DEX · Blend"]
  end
  UI -->|"1. request"| API
  API -->|"2. unsigned XDR"| V
  V -->|"3. matches the review"| K
  K -->|"4. signed XDR"| API
  API -->|"5. submit"| C
  C --- P
  C -->|"events"| IDX
  IDX --> DB
```

- **Self-custodial.** No user's key reaches an Alliodesk server. A passkey account's key is derived when it signs, and an
  imported wallet's key stays in the iPhone's Keychain. Apple, Google and email sign-ins use a wallet that Privy holds and
  only the user can sign with.
- **You sign what you see.** The same verification rules run on the phone (Swift) and on the server (TypeScript), and
  both are tested against one shared set of vectors.
- **Pinned contracts.** The app signs calls only to the contracts built into it, and only the calls each action needs.
  It never signs a token `approve`, so no contract is left with an allowance over a user's tokens.
- **One approval per action.** Face ID, the passcode or the passkey is asked once per action, at Confirm.
- **Backend only where needed.** The database holds profiles, indexed history and market data behind row-level
  security. It holds no private key and no signing secret for any user.

The full design is in [docs/DESIGN-stellar-native.md](docs/DESIGN-stellar-native.md) (accounts, onboarding, fees and
Disperse) and [docs/DESIGN-stellar-contracts-v2.md](docs/DESIGN-stellar-contracts-v2.md) (the contracts).

## Deployed contracts (testnet)

| Contract | Address | What it does |
|---|---|---|
| Launchpad | [`CAEEBNR6DDXCRCHBDUGPG5AWND5L2PHHEK4A77PDPHR4MTS5XVFRTMPS`](https://stellar.expert/explorer/testnet/contract/CAEEBNR6DDXCRCHBDUGPG5AWND5L2PHHEK4A77PDPHR4MTS5XVFRTMPS) | Launches coins, runs their bonding curves, books fees, graduates and refunds. |
| LP Locker | [`CDIZ4NTKKCEETUL6RUPHCI35IRHAB7RKB5EOZFGHN7ZFPBXPCNCCWDMP`](https://stellar.expert/explorer/testnet/contract/CDIZ4NTKKCEETUL6RUPHCI35IRHAB7RKB5EOZFGHN7ZFPBXPCNCCWDMP) | Holds graduated coins' liquidity, locked forever, and collects its pool fees. |
| Graduation executor (Soroswap) | [`CA7RDHGNXATQNQSIPA5P7U36NY33OPMLWICI4FFWXPYXZIWTAEBHV5BF`](https://stellar.expert/explorer/testnet/contract/CA7RDHGNXATQNQSIPA5P7U36NY33OPMLWICI4FFWXPYXZIWTAEBHV5BF) | Seeds a graduating coin's Soroswap pool. |
| Disperse | [`CCCAZGM7QF64LMQFDMRQRVWFIYE4HALQONMS7MX72SA6CNS4YPSCWSXG`](https://stellar.expert/explorer/testnet/contract/CCCAZGM7QF64LMQFDMRQRVWFIYE4HALQONMS7MX72SA6CNS4YPSCWSXG) | Pays many recipients in one call. No admin, no fee, no storage, and it never holds a balance. |

Each launched coin is its own token contract, deployed by the Launchpad. The full deployment record, with WASM hashes,
roles and timelocks, is in
[`backend/supabase/functions/_shared/deployments/testnet-v2.json`](backend/supabase/functions/_shared/deployments/testnet-v2.json).
Stellar resets its testnet from time to time; after a reset the contracts are redeployed and this table is updated.

### Launchpad at a glance

| Parameter | Value |
|---|---|
| Supply per coin | 1,000,000,000 |
| Launch fee | 10 XLM |
| Curve fee | 1%, split 50% Alliodesk / 50% creator (or holders, with fee sharing on) |
| Creator tax | 0% to 10%, set at launch, on curve trades only |
| Early-buy tax | 98% → 25% → 3% → 0.3% in 5-second steps after launch, then 0 |
| Graduation | At about 10× the launch price. Liquidity moves to Soroswap and is locked forever; leftover supply is burned. |
| If graduation fails | Retries, then fee-free pro-rata refunds for every holder. The contract can also try a fallback venue; testnet has only Soroswap. |

## Repository

| Path | What it is |
|---|---|
| [`contracts/`](contracts/) | The Soroban contracts (Rust): `launchpad-v2`, `launch-token-v2`, `lp-locker`, `exec-soroswap`, `disperse`, the shared `common` crate and an `integration-tests` suite. Earlier contract sources are kept as the record of what was deployed. |
| [`backend/`](backend/) | The Supabase backend (TypeScript on Deno): the API and indexer Edge Functions, database migrations, deploy and measurement scripts, and tests. |
| [`ios/Packages/`](ios/Packages/) | `StellarKit` (keys, transaction building and the on-device verifier, pure Swift) and `DyorLite` (the app's Stellar store and session). |
| [`app/`](app/) | The Alliodesk iPhone app (SwiftUI), brought in with git subtree. The Stellar screens are in `app/ios/DyorHQ/Lite/`. The rest is mostly legacy: `app/contracts/`, much of `app/ios/DyorKit/` and the screens outside `Lite/` come from the app's earlier version on another chain, Monad. |
| [`docs/`](docs/) | Design, API, development and verification documents. |
| [`scripts/`](scripts/), [`.github/workflows/`](.github/workflows/) | Verification scripts, the leak guard and CI. |

## Build and test

The tests need only the language they are written in, and no settings.

StellarKit, the on-device verifier and transaction code, on macOS or Linux with Swift 6:

```bash
(cd ios/Packages/StellarKit && swift test)
```

The backend's unit tests, with Deno 2:

```bash
deno test -A --frozen --config backend/supabase/functions/deno.json backend/tests/unit/
```

The contracts' tests, with Rust 1.91 or later (CI uses 1.99.0):

```bash
(cd contracts && cargo test)
```

Two scripts go further and need exact tools:

- `contracts/build.sh` rebuilds the WASMs byte for byte, to compare with the reviewed hashes in `contracts/review/`. It
  asks for the exact `rustc` and binaryen versions it names, with the `wasm32v1-none` target.
- `scripts/agent/verify-backend.sh "$PWD" 01` runs all of CI's backend checks: types, unit tests, API fixtures, and SQL
  tests on a throwaway Postgres. It expects an Apple silicon Mac with Homebrew's `postgresql@16`.

The app's project is generated with XcodeGen from `app/ios/`; its setup is in
[app/ios/Internal/README.md](app/ios/Internal/README.md).

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) covers the local backend stack and the app's checks in full, and
[docs/API-lite.md](docs/API-lite.md) documents every API route.

## Quality and security

- **Tests.** Over 250 contract tests, including property tests and an integration suite that graduates a launch
  against the real Soroswap WASM; about 1,000 backend tests; over 400 Swift tests.
- **CI.** A change to the contracts, the backend, or the iOS packages and app runs that part's checks. Dependency audits
  (`cargo audit`, `deno audit`) run too, and a leak guard on every push refuses secrets and internal documents. The app's
  own hosted tests are compiled in CI and run on our Macs.
- **Reproducible contract builds.** `build.sh` pins the compiler, and deployed WASM hashes are checked against the
  reviewed ones.
- **Audits.** The contracts have been through internal review rounds. An external audit is planned for mainnet.

Report a vulnerability privately through this repository's **Security** tab. See [SECURITY.md](SECURITY.md).

## Roadmap

| Stage | What ships |
|---|---|
| **Now** | Swap, limit orders, Earn, Launch, launch liquidity and Disperse live on Stellar testnet, with sponsored onboarding. |
| **Next** | Stellar mainnet, external audit of the contracts, and the App Store release. |
| **Then** | On-ramp and off-ramp through Stellar anchors, starting in Ghana, so a first purchase with local currency happens inside the app. |
| **Later** | Real-world assets (US stocks, ETFs and commodities, with dividends) and Alliodesk AI, a personalised asset manager. |

## Team

| | |
|---|---|
| **Jeremiah Dzagah**, Co-Founder & CEO | Web3 growth and ecosystem builder with over seven years across community, product, developer relations and go-to-market. Binance Angel in Ghana. |
| **Sherif Inusah**, Co-Founder & CMO | Web3 and financial analyst with over nine years in blockchain research, crypto markets and ecosystem development. |

## Links

- Website: [alliodesk.com](https://alliodesk.com)
- Docs: [alliodesk.gitbook.io/docs](https://alliodesk.gitbook.io/docs)
- X: [@alliodesk](https://x.com/alliodesk)
- Contact: [team@alliodesk.com](mailto:team@alliodesk.com)

## License

Alliodesk is open source under the [MIT License](LICENSE). Files made by others keep their own licenses, listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

© 2026 Alliodesk
