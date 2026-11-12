# Gas — applied optimizations, measurements, and options

**Status: current.** Merged from the former `gas-golfing.md` + `gas-architecture.md`.
Design-level decisions live in [`design.md`](design.md); stake economics in [`stake.md`](stake.md).

## 1. Measurement method (use this, not aggregate medians)

`forge test --gas-report` aggregates **every** call, including early reverts and suites with
different setups (`StakeTest` leaves `defaultResolver = 0`; `ProquintTest` sets one). Aggregate
medians hid a real 22k win. Use a controlled A/B instead:

```shell
forge test --match-contract ProquintTest --match-test test_register -vv   # note [PASS] gas
git stash -q && forge test --match-contract ProquintTest --match-test test_register -vv   # baseline
git stash pop -q
```

## 2. Applied (measured)

| Change | Effect |
| --- | --- |
| Tier-1: `_idsByNode` written only on fresh mint; cached `_primary`/balance/expiry; transfer caches; `safeTransferAllETH`; `unchecked` refund; TokenURI/Resolver micros | register −2.5k; reclaim −5k; micros |
| Tier-2: `renew` guard on `exp` (no owner SLOAD); `_resolverOf` survives burns; bridge `Chain`/`l1ChainId` packing; Blockies `unchecked` | renew −2.1k; burns −2.3k; L2 −2.1k |
| Tier-3: packed `Token{owner,expiry}` and `Account{balance,primary,accepts}` slots; `_totalSupply(uint32)`+`_owner` slot | **register −60.6k** (198.1k → 137.6k pre-refactor median); transferFrom −6.5k; ownerOfId −1.9k |
| Lazy default resolver: fresh mints skip `_resolverOf`; `_resolve` falls back to `defaultResolver` on `0` (raw `resolver(uint256)` still reads stored) | `test_register` **240,191 → 218,066 (−22,125)** |
| Commitment digest reuse (`_commitmentOf`, no re-normalize) | −132 / register |
| Cross-check pass: `available` direct gate; `StakeVault.withdraw` early-exit on empty | −205; doomed txs skip the Lido call |
| Resolver store/erase/route inlined; L2 `_idsByNode` skip; renew ownership-first | L2 repeat updates −2.9k; outsider renewals skip the vault SLOAD |
| **Inline pass** (revert of the shared-tail refactor): register, burns, renew, transfer, Registry views, Resolver store/route, stake deposit/withdraw/draw | **register −2,356; transferFrom −2,272; rejectReserve −2,293; renew@grace −2,394**; stake deposit −92; resolver ~±0 |

Test coverage: `forge test` = 271 tests, incl. `StakeInvariant.t.sol` (64 runs × ~2.5k calls).

Post-pass medians (scoped): `register` **113,156** · `commit` 47,080 · `renew` ~30.7k per-call
(30,713 in the renew test) · `transferFrom` ~34.3k per-call · `available` 2,845 · `ownerOfId` 3,411.

## 3. Core vs add-on map

Core storage floor per name = **3 cold SSTOREs ≈ 66.3k** (`_token`, `_account`, `_idsByNode`).
Core never calls an add-on on a fresh mint; add-ons read the core through narrow interfaces.

| Layer | Location | Core tax |
| --- | --- | --- |
| Pricing, commit-reveal, premium, renew, burns | Registrar (same deployment, separable) | none when unused; `commit` is the largest add-on (47,080 + a separate tx) |
| Prepaid stake | `src/stake/` external helper | `stakeVault` SLOAD on owner renewal + claim on reclaim/burn only; zero on fresh mints |
| Metadata / Records / Bridge | `TokenURI` (view), `UniversalResolver`, `src/bridge/**` | none |

Per-op reference: `register` 115,430 (66.3k storage) · `commit` 47,080 · `renew` ~30.7k ·
`transferFrom` ~34.3k · burns 44.2k/27.1k · views ~3k (one cold SLOAD + dispatch) ·
stake `deposit` ~172.7k (Lido `submit` dominates) · `payRenewal` ~71.5k · `claim` ~72.6k.

## 4. Simplification options

**Adopted**
- Packed `Token`/`Account` slots; `_totalSupply(uint32)`+`_owner` slot.
- Lazy default resolver (semantic change: `setResolverForId(id, 0)` now means "use default"; no opt-out).
- `_resolverOf` survives burns (inert; overwritten on re-registration).
- `_idsByNode` written only on fresh mints.
- **Hot paths fully inline** (register/burn/renew/transfer/Registry views/Resolver store-route/stake
  deposit-withdraw-draw). Only context-free primitives stay shared: `_commitmentOf` (single source
  of the domain-separated digest), `_decodeInput`, `priceWei`, `_refundExcess`,
  `StakeVault._entitled` (entitlement rule must not diverge). `renewPriceWei` is a **public quote**
  (clients/fuzz tests call it; it is not a hidden one-off helper).
- `withdraw()` via `safeTransferAllETH(msg.sender)`; `unchecked` refund subtraction.
- `renewPriceWei` exposed as a public quote (no hidden one-off internal).

**Rejected (measured net-negative)**
- Packed `Token.isPrimary` bit: transfer −2.0k but `clearPrimary` +5.3k, `setPrimary` +~4k.
- Immutable `stakeVault` (saves ~2.1k/renew when disabled): incompatible with opt-in deployment
  and rotation. Mitigation: `renew` checks ownership before reading the vault, so outsider renewals
  skip the SLOAD.
- `SafeCastLib` on deliberately unchecked casts; `FixedPointMathLib` for the premium;
  `LibPRNG` in Blockies (changes artwork); packed bridge payload (~250 gas, wire churn).

**Open**
- Batched `register` reveals (keep `noBatching` on `commit`): saves ~21k intrinsic per extra
  name in a multicall. Needs a short security review before implementation.
- Blockies pre-sized buffer / allocation-free `_seedrand` (~1–4k per `tokenURI`, view-only;
  requires an SVG snapshot test to prove byte-identical output).
- `L2Registry.setOwner` repeat-write skip applied; `ownerOfNode` namehash re-derivation kept
  (deliberate integrity check).

## 5. Invariants

- No add-on runs on a fresh mint; a broken stake module cannot block naming (all hooks `try/catch`).
- `stakeVault == 0` restores no-module behavior.
- Storage layout: `Token` and `Account` one slot each; `_totalSupply`+`_owner` one slot.
