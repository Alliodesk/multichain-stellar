# Verification

Test results for commit `deabce02`, 25 December 2026, from GitHub Actions. The page this replaces, from October, is in git
history.

| Suite | Command | Result |
|---|---|---|
| Contracts | `(cd contracts && cargo test)` | [468 passed](https://github.com/Alliodesk/multichain-stellar/actions/runs/51785848878), including the retired contracts' tests |
| Backend | `deno test -A --frozen --config backend/supabase/functions/deno.json backend/tests/unit/` | [974 passed, 1 ignored](https://github.com/Alliodesk/multichain-stellar/actions/runs/51785848848) |
| StellarKit | `(cd ios/Packages/StellarKit && swift test)` | [211 run, no failures](https://github.com/Alliodesk/multichain-stellar/actions/runs/51785848948), 1 skipped on macOS |
| DyorLite | `xcodebuild -scheme DyorLite test` on an iPhone simulator | [256 run, no failures](https://github.com/Alliodesk/multichain-stellar/actions/runs/51785848948), 2 skipped |

## The phone and the server agree

`backend/tests/vectors/gen-vectors.ts` writes 400 test transactions. The verifiers in Swift and TypeScript judge the same
file. Both must accept 124 and refuse 276.

## On testnet

Transactions from the hackathon period are in the [README](../README.md#built-during-stellar-hacks-full-orbit).

## Not verified

- Mainnet: no contract of ours is deployed there.
- The contracts have had no external audit.
- A Linux build doesn't yet reproduce every reviewed contract WASM. A macOS build does.
