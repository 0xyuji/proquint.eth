# Proquint Name System

R&D prototype for human-readable, pronounceable `bytes4` identifiers as ERC-721 names on
Ethereum. Not deployed; contracts, economics, and format are still under research.

- **One ID = one NFT.** Normalized `bytes4` IDs come from 11-char labels (`babab-dabab`);
  halves sort smaller-first. Twin IDs (`P1 == P2`) are unregisterable, leaving
  `2,147,450,880 = 2^31 − 2^15` registerable canonical IDs (`MAX_SUPPLY`).
- **Paid renewal as attendance.** Anyone may pay the real renewal quote. Multi-year registration
  is exponentially priced `(2^N − 1) × 0.000365 ETH`; yearly renewals pay marginal year crossings.
- **Immutable monolithic core.** `Proquint is Registry, Registrar, ERC721`, sharing `Config`
  storage and constants. No upgrade path and no privileged hooks.
- **Optional external layers.** Resolver/node adapter, stake credit, and bridge mirror are
  standalone contracts calling the core's permissionless functions.

## Contracts

```
src/Proquint.sol      deployment: ERC-721 + registry + registrar + metadata pointer
src/Config.sol        constants, errors, events, shared state, owner, difficulty admin
src/ERC721.sol        transfers, approvals, receiver-side expiry fee, primary lock
src/Registry.sol      primary pointer, resolver pointers, lifecycle views
src/Registrar.sol     commit-reveal, register/registerTo/registerPremium, renew, burn
src/NodeIndex.sol     optional namehash-format adapter (bytes32 node -> bytes4 id)
src/Resolver.sol      UniversalResolver for any namehash-based system
src/stake/            optional plain-ETH credit/auto-renew sidecar experiment
src/bridge/           optional one-way L1 -> L2 ownership mirror experiment
src/utils/            LibProquint, TokenURI, Blockies
```

Core state is keyed by canonical `bytes4` ID; ERC-721 uses `uint256 tokenId = uint256(uint32(ID))`
with a strict range guard. `NULL_ID`/`CONTROL_ID` are twin tombstones.

## Flow

1. `commit(makeCommitment(id, secret, recipient))` — nonpayable commit with configured leading-zero
   PoW difficulty (0–32 bits; optional persisted dynamic difficulty). Wait 25s–25min.
2. `register(input)` — reveal and mint as caller primary.
3. `registerTo(input, to)` — reveal and mint a reserve to `to` (no primary set, no consent gate).
4. `registerPremium(input)` — re-register a lapsed name in its 65-day premium window (self-only).
5. `renew(input)` — anyone pays marginal price; ownership unchanged.
6. `burn(id)` — holder burns an active/free reserve for a best-effort 30-day-floor refund quote,
   then a 15-day wait + 65-day premium window.

Packed inputs: register `bytes32 = bytes1(yrs) ++ bytes4(id) ++ bytes27(secret)`; renew
`bytes5 = bytes1(yrs) ++ bytes4(id)`.

Lifecycle: `Active → Grace (300d) → Premium (65d) → Free`. Grace renews; premium re-registers;
free re-registers at base price. Primary names are transfer-locked; transfers charge the
receiver time off `expiry` (7d flat under 12 IDs, then 1d per resulting ID, max 255d).
`MAX_IDS = 255` per address.

## Build / run

```shell
forge build
forge test -v                 # unit + optional fork tests
forge fmt --check
./script/anvil.sh             # local anvil + deploy; prints contract address
cd dapp && npm run lint && npm test && npm run build
```

Local dapp: `http://127.0.0.1:5173`, configure via **Settings (⚙)** with the deployed address.
Docs: [`specs/`](specs/) (design/scope/specs), [`docs/ERC.md`](docs/ERC.md) format draft.

## License

WTFPL.ETH / MIT
