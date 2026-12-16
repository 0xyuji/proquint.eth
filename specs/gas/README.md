# Gas — applied optimizations, measurements, and options

**Status: current.** Merged from the former `gas-golfing.md` + `gas-architecture.md`.
Design-level decisions live in [`design.md`](../design.md); active boundaries in
[`scope.md`](../scope.md). Stake and bridge measurements are historical composition evidence.
The `gasgolf` branch baseline and burned typed-memory transfer experiment are in
[`gasgolf.md`](gasgolf.md).

## 1. Measurement method (use this, not aggregate medians)

`forge test --gas-report` aggregates **every** call, including early reverts and suites with
different setups, so aggregate medians can hide a real ~22k win. Use a controlled A/B on the same
test instead. Keep other work untouched: benchmark a clean detached worktree or reversible,
narrowly scoped edits; do not stash unrelated user work.

```shell
forge test --gas-report --match-contract RegistrationTest   # note register operation gas
# Run the identical command on the baseline revision with the same default profile.
```

The controlled marginal-renewal A/B and burned experiments are logged in
[`gas-review-2026-11-23.md`](2026-11-23.md). Avoid re-running burned
approaches without a new compiler or a specific, testable hypothesis.
The standalone `uint32`/`uint256` mapping-key microbenchmark is in
[`id-width-2026-12-01.md`](id-width-2026-12-01.md); its numbers are not core-path deltas.

### Burn quote reuse (2026-12-01)

On identical `LifecycleTest` calls before adding the quote-boundary regression,
`forge test --gas-report --match-contract LifecycleTest` reported
`burn` median **54,687 → 54,115 gas (−572)** after calculating the
refund from its already-loaded expiry instead of calling `refundQuote` (which
re-normalized the ID and reread ownership/expiry). The public quote is unchanged.
The added day-boundary test checks that a funded burn still pays that quote;
do not compare aggregate medians across runs with different test counts.

## 2. Applied (measured)

| Change | Effect |
| --- | --- |
| Tier-1: cached `_primary`/balance/expiry; transfer caches; `safeTransferAllETH`; `unchecked` refund; TokenURI/Resolver micros | register −2.5k; reclaim −5k; micros |
| Historical Tier-2: `renew` guard on `exp`; bridge `Chain`/`l1ChainId` packing; Blockies `unchecked` | renew −2.1k; L2 −2.1k at measurement time. **Current `renew` also reads owner** to exclude zero-owner burned records. |
| Historical Tier-3: packed `Token{owner,expiry}` and `Account{balance,primary,accepts}` slots; `_totalSupply(uint32)`+`_owner` slot | **register −60.6k** (198.1k → 137.6k pre-refactor median); transferFrom −6.5k; ownerOfId −1.9k. **Current `Account` has no `accepts`.** |
| Lazy default resolver: fresh mints skip `_resolverOf`; `_resolve` falls back to `defaultResolver` on `0` (raw `resolver(uint256)` still reads stored) | `test_register` **240,191 → 218,066 (−22,125)** |
| Commitment digest reuse (`_commitmentOf`, no re-normalize) | −132 / register |
| Cross-check pass: `available` direct gate | −205 |
| Resolver store/erase/route inlined; L2 `_idsByNode` skip | L2 repeat updates −2.9k |
| **Inline pass** (revert of the shared-tail refactor): register, burns, renew, transfer, Registry views, Resolver store/route | **register −2,356; transferFrom −2,272; burn −2,293; renew@grace −2,394**; resolver ~±0 |
| **Node-state removal**: dropped the core `_idsByNode` write/index and the node views; `NodeIndex` is an optional adapter caching `namehash4(id) -> id` | **register −22,843** (113,156 → 90,313); core floor drops to 2 cold slots |
| **Validator inlining**: `_inSet` (2 callers → via_ir kept the call) folded into `_validateQuint`/`_validateLabel` as inlined `and(1, shr(byte, mask))` chains | `decode` **1,604 → 1,011 (−593)**, `decode1` 683 → 529; encode paths unchanged. Off-chain/test-only: no `src/` caller uses `decode` (TokenURI uses `encode1` on normalized halves), so zero core-tax impact |
| **Historical raw-slot packing**: burns used `sstore(t.slot, 0)` and writes used `owner \| expiry<<160` | At the time: −256/burn, −457/fresh register, −420/transfer max. **Superseded by typed struct writes** for maintainability; the current code is slower. See [`2026-11-23.md`](2026-11-23.md). |
| **Marginal renewal quote factoring**: `(2^(floored + yrs) − 2^floored)` → `(2^yrs − 1) << floored` | `renew` median/max **−7 gas**, quote median/max **−7 gas**, deployed runtime **−2 bytes**; default profile A/B in [`gas-review-2026-11-23.md`](2026-11-23.md) |
| **2026-12-16 heavy-function pass**: single-slot `Token`/`Account` memory caches, inline commitment validation/pricing, static-difficulty fast paths, bounded unchecked math | `register` 90,551→90,294 (−257), `registerTo` 88,279→88,109 (−170), `renew` 36,782→36,639 (−143), `burn` 54,189→53,859 (−330), `commit` 49,642→49,613 (−29); `transferFrom`/`setPrimary` unchanged. Details: [`../rethink-2026-12-16.md`](../rethink-2026-12-16.md) |

Historical sidecar gas snapshot:
`forge snapshot --snap snapshots/stake.gas-snapshot --match-contract ReputationStakeTest`
(13 tests). It is not a core optimization target.

Test coverage: `forge test` = 365 tests (355 unit incl. 6 `NodeIndex` tests, 6 `CoreInvariant`
invariants, and 13 `ReputationStake` tests; 10 fork tests skip without RPC).

Absolute aggregate medians are intentionally omitted: they vary with compiler and test-call mix.
Use the controlled A/B method above and record both commands/profiles for future passes.

## 3. Core vs add-on map

Core storage floor per name = **2 cold SSTOREs ≈ 44.2k** (`_token` + `_account`). The core state is
normalized-bytes4-keyed and stores no namehash index; node caching is the optional `NodeIndex`
adapter's own storage. Core never calls an add-on on a fresh mint; add-ons read the core through
narrow interfaces.

| Layer | Location | Core tax |
| --- | --- | --- |
| Pricing, commit-reveal, premium, renew, burns | Registrar (same deployment, separable) | none when unused; `commit` is the largest add-on (47,080 + a separate tx) |
| Prepaid stake | `src/stake/ReputationStake.sol` sidecar | none — fully external; zero core tax |
| Metadata / Records / Bridge | `TokenURI` (view), `UniversalResolver`, `src/bridge/**` | none |

Sidecar operation costs are out of core scope (see [`stake.md`](../deferred/stake.md)).

## 4. Simplification options

**Adopted**
- Packed `Token`/`Account` slots; `_totalSupply(uint32)`+`_owner` slot. Typed `Token` assignments
  replace the historical raw-slot micro-optimization; the tradeoff is measured in the dated ledger.
- Lazy default resolver (semantic change: `setResolverForId(id, 0)` now means "use default"; no opt-out).
- `_resolverOf` is deleted on reclaim and holder burn; a fresh mint writes nothing, so `0` always
  falls back to the live `defaultResolver`.
- Namehash index removed from the core (`_idsByNode` drop); node lookups are the optional
  `NodeIndex` adapter, and `Registry.getNode` stays pure. This is the 113,156 → 90,313 register win.
- **Hot paths fully inline** (register/burn/renew/transfer/Registry views/Resolver store-route).
  Only context-free primitives stay shared: `_commitmentOf` (single source of the
  domain-separated digest), `_decodeInput`, `priceWei`, `_refundExcess`. `priceWei` and
  `renewPriceWei` are both **public quotes** (clients/fuzz tests call them; no hidden one-off
  internals).
- `withdraw()` via `safeTransferAllETH(msg.sender)`; `unchecked` refund subtraction.

**Burned (measured net-negative)**
- Packed `Token.isPrimary` bit: transfer −2.0k but `clearPrimary` +5.3k, `setPrimary` +~4k.
- `SafeCastLib` on deliberately unchecked casts; `FixedPointMathLib` for the premium;
  `LibPRNG` in Blockies (changes artwork); packed bridge payload (~250 gas, wire churn).

**Burned — protocol constraint**
- Batched `register` reveals would save intrinsic gas, but violate the chosen one-registration-call-
  per-transaction friction rule. This is not actor-level Sybil resistance: many addresses and
  transactions remain possible. `noBatching` stays on `commit` and `register*`.
- Blockies pre-sized buffer / allocation-free `_seedrand` (~1–4k per `tokenURI`, view-only;
  requires an SVG snapshot test to prove byte-identical output).
- `L2Registry.setOwner` repeat-write skip applied; `ownerOfNode` namehash re-derivation kept
  (deliberate integrity check).

## 5. Invariants

- No add-on runs on a fresh mint. The core has zero add-on coupling; the external stake sidecar
  calls only the permissionless `registerTo`/`renew`, so a broken sidecar cannot block naming.
- Storage layout: `Token` and `Account` one slot each; `_totalSupply`+`_owner` one slot; no
  namehash mapping in the core (2 cold slots per fresh name).
