# Core gas golfing & simplification — reviewed backlog

**Status: Tier-1 items applied (marked ✅ below); Tier-2/3 remain proposals.** Sources: full read
of `src/Config.sol`, `Registrar.sol`, `Registry.sol`, `ERC721.sol`, `Proquint.sol`,
`LibProquint.sol`, `TokenURI.sol`, plus `Resolver.sol`/bridge skim. Baselines (median,
`forge test --gas-report`): register ≈200.6k, registerPremium ≈27.2k, renew ≈31.3k,
transferFrom ≈32.8k, cleanReserve ≈29.0k, ownerOfId ≈5.3k, tokenURI ≈118k.

Assumptions: cold SLOAD 2,100 / warm 100; SSTORE 0→nonzero 20,000, nonzero→nonzero 2,900, clear
2,900 with 4,800 refund; refund cap gasUsed/5. Estimates exclude intrinsic gas.

**Constraints honored:** no shared reclaim/register helpers, no hooks/virtuals, no `_burn`, keep
approval clearing on burn/reclaim, keep the `noBatching` placement, keep commit-reveal order.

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

## Tier 2 — decide, then apply (documented invariants or semantics change)

| # | Site | Change | ~Saved | Trade-off |
| --- | --- | --- | --- | --- |
| 10 | `Registrar.sol:237-240` | `renew`: replace `require(_ownerOf[tokenId] != 0, NotMinted())` with `require(exp != 0 && exp != type(uint64).max, NotMinted())` using the already-loaded `exp`. | ~2,100 / renew (~7%) | Relies on owner↔expiry pairing; update `AGENTS.md`/`registrar.md` wording. Tombs still revert `NotMinted`. |
| 11 | `Registrar.sol:267,291` | Stop clearing `_resolverOf` in `rejectReserve`/`cleanReserve`. | ~2.3k/burn + ~17k on next re-register (nonzero→nonzero) | Raw `resolver(uint256)` would return stale data for burned tokens (`resolverOfId` unaffected); needs explicit decision + spec change. |
| 12 | `BridgeManager.sol:35-39` | Pack `Chain.extra` as `uint96/uint128` next to `adapter` (2 slots instead of 3). | ~2,100 / bridge+quote | Public struct getter ABI changes. |
| 13 | `L2Bridge.sol:34-38` | Pack `l1ChainId` next to `l1Sender`. | ~2,100 / L2 message | Getter ABI `uint256 → uint64`. |
| 14 | `Blockies.sol:129-142` | `unchecked` row increment; consider a pre-sized buffer instead of per-row `string.concat` (output must stay byte-identical). | ~24 / row, ~1–3k / tokenURI | Medium effort; verify artwork unchanged. |
| 15 | `Blockies.sol:118-120` | Generate the 40 address hex chars without allocating a string. | ~500–1,500 / tokenURI | Must preserve the exact PRNG sequence. |

## Tier 3 — big refactors (not for alpha)

| # | Change | ~Saved | Notes |
| --- | --- | --- | --- |
| 16 | Merge `_expiryOf` + `_ownerOf` into one `Token{address owner; uint64 expiry}` slot | ~22k first mint; ~2.9k/reclaim; ~2.1k/read; ~2–3k/transfer | Cleanest packing available (always written/read together); full test+spec rewrite. |
| 17 | Merge `_balanceOf` + `_primary` + `_acceptsReserves` into one `Account{uint16,uint32,bool}` slot | ~22–24k first register; up to ~19k on `setPrimary`/`setAcceptsReserves` | Loses clean-clear refunds on some paths; getter casts; high touch count. |
| 18 | `_totalSupply` + `_owner` share a slot | ~20k deploy only | Incidental if Config is edited. |

## Explicitly rejected (do not re-propose)

- Merging reclaim blocks / `rejectReserve`/`cleanReserve` into helpers — rejected by `AGENTS.md`.
- Removing `delete _approvals` on burn/reclaim — stale approval onto a re-mint (security).
- Removing `_expiryOf`/`_ownerOf` clears — breaks availability/existence.
- Replacing the transient `noBatching` or reordering commit-reveal.
- Collapsing burn+mint `Transfer` events into one — indexer-visible behavior change.
- `SafeCastLib` on deliberately unchecked casts; `FixedPointMathLib` for the premium;
  `LibPRNG` in Blockies (changes artwork); packed bridge payload (~250–300 gas, wire-format churn).

## Stake-hook gas shape (for when the module lands)

- One `address stakeVault`, zero = off; no separate bool.
- Reclaim paths: hook **inside** the existing `if (prev_ != 0)` block → a fresh mint pays **zero**
  (not even the SLOAD).
- `renew` is inherently per-call: a *mutable* vault costs ~2,100 SLOAD on every renewal even when
  disabled; an *immutable/constant* vault costs ~6–10 gas and no SLOAD, at the price of a redeploy
  to swap. Decision pending (see `stake.md` §8).
- `cleanReserve`: no hook (helper `claim` survives the burn). `transferFrom`: no hook.
- Pass the cached `vault` and already-read `prev_`/`id` straight into the one external call; do not
  wrap in a per-site helper or re-read `stakeVault`.
