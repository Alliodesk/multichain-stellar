# Third-party notices

Alliodesk's own code is under the [MIT License](LICENSE). The files below are in this repository but were made by
others. They keep their own licenses, and the MIT License does not cover them.

## Code and files

| What | Where | License |
|---|---|---|
| TradingView Lightweight Charts 4.2.3, © TradingView, Inc. | `app/ios/DyorHQ/Resources/Web/lightweight-charts.standalone.production.js` | [Apache-2.0](https://www.apache.org/licenses/LICENSE-2.0); its license header is kept in the file. |
| Google Sans Medium, subset to one label | `app/ios/DyorHQ/Resources/Fonts/GoogleSans-Medium.ttf` | SIL Open Font License 1.1, in `GoogleSans-OFL.txt` beside it. |
| Mera 0.2.0 by Category Labs, ported to Swift | `app/ios/DyorKit/Sources/DyorKit/Services/Mera/` | MIT, used from `MIT OR Apache-2.0`. The full notice is in [app/THIRD_PARTY_NOTICES.md](app/THIRD_PARTY_NOTICES.md). |
| Soroswap factory, pair and router, compiled | `contracts/testdata/soroswap_*.wasm` | [Apache-2.0](https://github.com/soroswap/core). Used by the tests only. |
| Aquarius router, pool and share token, compiled | `contracts/testdata/aquarius_*.wasm` | Aquarius's own work, copied from its public testnet contracts (`contracts/testdata/fixtures.json` names each one). Used by the tests only; no license is granted here. |
| forge-std and Uniswap v4-core | `app/contracts/lib/` (git submodules, used only by the older Monad contracts) | Their own licenses. Parts of v4-core are under the Business Source License 1.1. |

Package dependencies (Cargo, Deno and npm, Swift packages) are downloaded at build time and carry their own licenses.

## Pictures, video and marks

- **Sign-in film 2** (`app/ios/Internal/Resources/Onboarding/*-2.*`) is edited from footage on Pexels (Stephan Leuzinger,
  Oskar Gross, Raghu_Ranavaya, Hakan Ö., DAIMON) and Pixabay (AdisResic), under the
  [Pexels License](https://www.pexels.com/license/) and the
  [Pixabay Content License](https://pixabay.com/service/license-summary/), with launch footage courtesy of NASA. NASA
  does not endorse Alliodesk. The film is in the app's files but is not the one shown.
- **Token, network and company logos** (`app/ios/DyorHQ/Resources/TokenLogos/`, `logo-XLM.png`, Google's "G") belong to
  their owners and are used only to name the asset or service they stand for.
- **The Alliodesk and DyorHQ names and logos.** The MIT License covers code; it grants no right to use them as a trade
  mark.
