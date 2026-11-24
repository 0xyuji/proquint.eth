# Proquint Name System — Review (historical)

**Status: historical / superseded.** This was the living design-and-security review. Current design:
[`specs/design.md`](specs/design.md); evidence, open questions and gates:
[`specs/design-review.md`](specs/design-review.md). Earlier iterations and their reviews:
[`research/`](research/README.md). Not an audit or a proof of security.

The snapshot below is preserved because the *constraints* and the *reasoning* still hold; the code
details do not. At review time the core still stored a node index and had a (disabled) stake vault;
both have since been removed — node lookups live in the optional `src/NodeIndex.sol` adapter, stake
is the external `src/stake/ReputationStake.sol` sidecar, and the core is bytes4-only with no hooks.
References to `_idsByNode`, `ownerOfNode`/`setResolverForNode` on the core, or `Config.stakeVault`
describe the reviewed tree, not current code.

## 1. Design constraints (still current)

- **Hard, immutable core — one deployment.** `Proquint is Registry, Registrar, ERC721` over a shared
  `Config`: no upgradeability, no module wiring, no cross-contract calls between components. The
  Registrar is baked in, so there is no `setRegistrar` to attack.
- `defaultResolver` and `TokenURI` stay replaceable by the shared owner; admin authority is the
  shared ERC-173 `owner()`, deliberately outside the ERC-721 token namespace.
- `NULL_ID` (`0x00000000`) and `CONTROL_ID` (`0xffffffff`) are max-expiry tombstones installed
  structurally: never tokens, never registerable — no per-transaction admin branch.
- No virtuals/overrides; no transfer hooks; each function defined exactly once.

## 2. Model snapshot (as reviewed)

- **ID space.** A `bytes4` ID is two `bytes2` halves normalized smaller-half-first; canonical count
  `C(65536,2) + 65536 = 2,147,516,416` (twins carry the ×5 multiplier).
- **Lifecycle.** One stored deadline, `expiry`: ACTIVE → GRACE (300d, owner renews) → PREMIUM (65d,
  anyone re-registers with a surcharge decaying 65 ETH → 0) → FREE. Availability is `expiry == 0`;
  each `register*` inlines the single `now >= expiry + PREMIUM_END` gate and clears a lapsed record
  in place.
- **Economics.** Commit-reveal (25 s–25 min, non-refundable 1 szabo, `noBatching` only on
  commit/register); rent `(2^years − 1) × 0.000365 ETH` (1 szabo/day), ×5 twins, `MAX_YEARS = 12`;
  renewals marginal and anchored to `expiry`. No premium split; `withdraw()` to the owner.
  Per-call `register` now **90,313** gas at a 2-cold-slot floor (≈44.2k) — see `specs/gas/README.md`.
- **Reserve.** Owned-but-not-primary (derived; no reserve clock). Primary is a transfer lock. A
  movement charges a receiver-side time fee off `expiry` — flat 7d below 12 owned IDs, then 1 day per
  ID, saturating at 255d under `MAX_IDS`, so ≥45d of grace always remains.

## 3. Key findings and resolutions

- **Reserve lifecycle unified (done).** The old design had two independent deadlines and two decay
  rules (`reserveExpiry`, count-based windows, `ANYONE_PERIOD`, refund rates), so reserve and name
  phases could disagree. Replaced with the single deadline + receiver-side time fee; `cleanReserve`
  survives re-scoped as the permissionless burn of a fully-free reserve.
- **Unsolicited-mint griefing closed (done).** Both mint-to-others paths — `registerReserve` **and**
  `registerPremium`, the latter also writing `to`'s primary — now require the recipient's opt-in
  (`setAcceptsReserves`, default off, `UnsolicitedReserve`), and `cleanReserve` makes the `MAX_IDS`
  cap self-healing. Unsolicited ERC-721 transfers remain (standard) but cost the sender the token.
- **Overload-free lookups (done).** `ownerOfId` vs `ownerOfNode`, `resolverOfId` vs `resolverOfNode`,
  `setResolverForId` vs `setResolverForNode` replace the `bytes4`/`bytes32` overloads that made viem
  calls order-sensitive. `expiry(bytes4)`/`expiry(uint256)` stays overloaded and unambiguous.
- **Security follow-ups (done).** Delegates scoped to the setter and served only while current owner;
  bridge adapters gated on an immutable manager; OP Stack payload framed with the L1 selector;
  `readBatch` delegate decode guarded; `makeCommitment` binds `address(this)` + `block.chainid`;
  half-open premium window; malformed compressed resolver payloads fall back to raw bytes.
- **Behavioural clarifications.** Renewal anchors to the old `expiry` (ENS semantics); `registerPremium`
  omits the redundant deterministic node write; a fully-free reserve is burnable by its holder or
  anyone, but `rejectReserve` is blocked in grace/premium so the premium window cannot be skipped.
- **Bridge.** One-way L1 → L2 ownership mirror; L1 is authoritative and `BridgeManager` binds both
  `l1ChainId` and `l1Sender`. L2 is resolution-only.

## 4. Future extensions (unchanged, brief)

Stealth delivery (ERC-5564/ERC-4337 — unlinkable recipients, though `Transfer` still exposes the
ID); Proquint-format addresses (ten quints, explicit prefix + checksum); ENSv2 lessons (keep
ownership/resolver/phase explicit; no hierarchy for a flat 32-bit namespace).
Reference: ERC-5564, ERC-6538, ERC-1271, ERC-6492, ERC-4337, ERC-4494, ERC-721, ENSv2.
