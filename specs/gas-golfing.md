# Core gas golfing & simplification — reviewed backlog

**Status: Tier-1 items applied (marked ✅ below); Tier-2/3 remain proposals.** Sources: full read
of `src/Config.sol`, `Registrar.sol`, `Registry.sol`, `ERC721.sol`, `Proquint.sol`,
`LibProquint.sol`, `TokenURI.sol`, plus `Resolver.sol`/bridge skim. Baselines (median,
`forge test --gas-report`): register ≈200.6k, registerPremium ≈27.2k, renew ≈31.3k,
transferFrom ≈32.8k, cleanReserve ≈29.0k, ownerOfId ≈5.3k, tokenURI ≈118k.

Assumptions: cold SLOAD 2,100 / warm 100; SSTORE 0→nonzero 20,000, nonzero→nonzero 2,900, clear
2,900 with 4,800 refund; refund cap gasUsed/5. Estimates exclude intrinsic gas.

**Constraints honored:** keep approval clearing on burn/reclaim, keep the `noBatching` placement,
keep commit-reveal order. (The earlier "no shared helpers" rule was deliberately relaxed for
single-purpose tails; see the readability section at the bottom.)

---

## Tier 1 — applied

| # | Site | Change | ~Saved |
| --- | --- | --- | --- |
| 1 ✅ | `Registrar.sol` register/registerReserve | Write `_idsByNode[hash]` only in the **fresh** (`prev_ == 0`) branch; on reclaim the key already maps to `tokenId` (never deleted; `namehash4` is deterministic). Regression tests: `test_rejectReserve_thenReregister_keepsNodeIndex`, `test_reclaim_keepsNodeIndex`. | **5,000 / reclaim** |
| 2 ✅ | `Registrar.sol` register | Cache `p = _primary[msg.sender]`; guard `if (p != 0 && …)`; require the cached value. Avoids a cold `_expiryOf[0]` tombstone read and a re-read. | 2,200 / register |
| 3 ✅ | `Registrar.sol` registerPremium | Same shape (`p` cached, `p != 0` guard, reuse `p` in the require). | 2,200 / premium |
| 4 ✅ | `ERC721.sol` transferFrom | Cache `exp = _expiryOf[tokenId]` and `count = _balanceOf[to] + 1`; reuse for the fee and the write. | ~200 / transfer |
| 5 ✅ | `Registrar.sol` register paths | Cache balance before `require(bal < MAX_IDS); _balanceOf[x] = bal + 1`. | ~100 each |
| 6 ✅ | `Registrar.sol` withdraw | `SafeTransferLib.safeTransferAllETH(msg.sender)`: drops `_owner` SLOAD, uses `SELFBALANCE`. | ~195 / withdraw |
| 7 ✅ | `Registrar.sol` `_refundExcess` | `unchecked` subtraction — callers already require `paid >= required`. | ~30 / paid call |
| 8 ✅ | `TokenURI.sol` | `LibString.toHexString(uint256(uint32(ID)), 4)` instead of `toHexString(abi.encodePacked(ID))`. | ~100–200 / tokenURI |
| 9 ✅ | `Resolver.sol` `_batchRead` | Move `EfficientHashLib.hash(c)` into the non-delegate `else`. | ~40–100 / delegated batch entry |

Acceptance met: full suite green (240 tests incl. the 2 new regression tests), no ABI/event changes,
spec wording for "write once each" retained (the write still happens exactly once per ID: fresh mint).

## Tier 2 — applied

| # | Site | Change | ~Saved |
| --- | --- | --- | --- |
| 10 ✅ | `Registrar.renew` | Guard `exp != 0 && exp != type(uint64).max` instead of the owner SLOAD. | ~2.1k / renew |
| 11 ✅ | `rejectReserve` / `cleanReserve` | Stop clearing `_resolverOf`; the pointer survives burns and is overwritten on re-registration. Raw `resolver(uint256)` may return stale data for burned IDs; normalized views return 0 (non-live). | ~2.3k/burn + ~17k on re-register |
| 12 ✅ | `BridgeManager.Chain` | `address adapter; uint96 extra; address target` → 2 slots; `ExtraOverflow` guard on `setChain`. Public getter ABI changed (extra is `uint96`). | ~2.1k / bridge+quote |
| 13 ✅ | `L2Bridge.l1ChainId` | `uint64`, packed after `l1Sender`; constructor/setter keep `uint256` input with `ChainIdOverflow` guard. Getter ABI changed. | ~2.1k / L2 message |
| 14 ✅ | `Blockies` | `unchecked` row increment. | ~24 / row |
| 15 ❌ deferred | `Blockies._seedrand` allocation-free hex | Not applied: preserving the exact PRNG sequence is byte-sensitive and the win is small; revisit with an SVG snapshot test. |

## Tier 3 — applied (storage packing)

| # | Change | Measured |
| --- | --- | --- |
| 16 ✅ | `_expiryOf` + `_ownerOf` → `mapping(uint256 => Token{address owner; uint64 expiry})` `_token` | — |
| 17 ✅ | `_balanceOf` + `_primary` + `_acceptsReserves` → `mapping(address => Account{uint16 balance; uint32 primary; bool accepts})` `_account` | — |
| 18 ✅ | `_totalSupply` (`uint32`) + `_owner`, one slot | — |

Combined effect (`forge test --gas-report`, median): **register 198,140 → 137,580 (−60.6k)**,
registerPremium 27,202 → 25,064, renew 26,659 → 24,547, transferFrom 50,069 → 43,571,
cleanReserve 29,032 → 27,049, rejectReserve 41,081 → 34,179, ownerOfId 5.3k → 3.4k.
All 240 tests green; specs/AGENTS updated to the packed layout.

## Explicitly rejected (do not re-propose)

- Merging reclaim blocks / `rejectReserve`/`cleanReserve` into helpers — rejected by `AGENTS.md`.
- Removing `delete _approvals` on burn/reclaim — stale approval onto a re-mint (security).
- Removing `_expiryOf`/`_ownerOf` clears — breaks availability/existence.
- Replacing the transient `noBatching` or reordering commit-reveal.
- Collapsing burn+mint `Transfer` events into one — indexer-visible behavior change.
- `SafeCastLib` on deliberately unchecked casts; `FixedPointMathLib` for the premium;
  `LibPRNG` in Blockies (changes artwork); packed bridge payload (~250–300 gas, wire-format churn).

## Cross-check pass (final)

- `available` view restored to the direct gate (not `_phaseOf == Free`): **3,068 → 2,863**. The
  ~240-gas ladder walk was pure view overhead; `phase` keeps the shared `_phaseOf`.
- `StakeVault.withdraw` reverts `NothingStaked` before the Lido external call when the position
  is empty (doomed-tx path no longer pays ~2.1k for a doomed external call).
- Accepted residual costs (measured): reclaim/burn paths pay one `stakeVault` SLOAD even when the
  module is disabled (~2.1k, only on reclaim/burn — fresh mints pay zero); outsider renewals pay
  zero (ownership-first reorder); `available` +33 vs the pre-helper inline form.

## Measurement caveat (important)

`forge test --gas-report` aggregates **every** call, including early-revert calls and calls from
suites with different setups (e.g. `StakeTest` leaves `defaultResolver = 0`, `ProquintTest` sets
it). The resulting medians are not comparable across runs and hid a real 22k win. Use controlled
A/B on one deterministic test (`git stash` → same test → compare its `[PASS] … (gas: N)`), or a
dedicated gas benchmark.

Controlled A/B for the lazy-resolver write (`test_register`, ProquintTest):
**240,191 → 218,066 gas (−22,125)** — the cold `_resolverOf` SSTORE is gone on a fresh mint.

## Gas pass: lazy default resolver (applied)

`_writeRecord` no longer stores `defaultResolver` on a fresh mint; `Registry._resolve` falls back
to the current `defaultResolver` when the stored pointer is `0` (raw `resolver(uint256)` still
returns the stored `0`). Reclaims only reset a custom pointer. This trades a documented semantic
change (no "opt out" of the default via `setResolverForId(id, 0)`) for ~22k gas per fresh
registration.

## Gas experiments rejected (measured)

- **Packed `Token.isPrimary` bit** (replace the cold `_account[from].primary` read in
  `transferFrom`): `transferFrom` median −2,007, but `clearPrimary` +5,288 and `setPrimary`
  +~4k, because the bit must be cleared on the old token (a cold write) while transfers only
  save one warm read. Net-negative for the common "clear primary → sell" flow and it adds a
  derived flag; reverted.
- **Immutable `stakeVault`** (avoid ~2.1k SLOAD on every `renew` when disabled): incompatible
  with opt-in deployment (vault needs the Proquint address) and rotation; mutable retained.
  Mitigation kept: `_stakeRebate` checks ownership first, so outsider renewals skip the SLOAD.

## Readability refactors (behaviour-preserving)

Branch helpers extracted: `_stakeRebate` / `_premiumFor` / `_clearPrimaryFor` / `_clearDeadPrimary`
(Registrar), `_transferFee` (ERC721), `_sharesToWithdraw` / `_quoteDraw` (StakeVault),
`_requireVaultRotatable` (Registry). A second pass unified the three register tails
(`_clearRecord`/`_addOwned`/`_writeRecord`), the two burns (`_burnRecord`), Registry lifecycle
views (`_tokenIdOf`/`_rawExpiry`/`_phaseOf`), Resolver routing (`_route`) and Resolver batch
reads/writes (`_tryDelegateRead`, `_store`, `_erase`). Measured deltas are
within noise: register +97 gas, registerReserve +100, registerPremium +9, burns +200,
`available` +238 (view-only); resolver `deleteBatch` −46, `readBatch` +79, `write` +9; bytecode
shrinks by ~150 lines. Full suite green (263).

## Stake-hook gas shape (for when the module lands)

- One `address stakeVault`, zero = off; no separate bool.
- Reclaim paths: hook **inside** the existing `if (prev_ != 0)` block → a fresh mint pays **zero**
  (not even the SLOAD).
- `renew` is inherently per-call: a *mutable* vault costs ~2,100 SLOAD on every renewal even when
  disabled; an *immutable/constant* vault costs ~6–10 gas and no SLOAD, at the price of a redeploy
  to swap. **Decided: mutable**, because `setStakeVault` now guards rotation (new vault bound to
  this deployment; old vault must hold zero shares), so swapping cannot strand stake. The SLOAD is
  the accepted cost of the optional module.
- `cleanReserve`: no hook (helper `claim` survives the burn). `transferFrom`: no hook.
- Pass the cached `vault` and already-read `prev_`/`id` straight into the one external call; do not
  wrap in a per-site helper or re-read `stakeVault`.
