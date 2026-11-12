# Tasks — Proquint Name System

Living task list. Detailed rationale lives in `specs/` (index in `specs/README.md`, design map in
`specs/design.md`); audit artifacts in `x-ray/`.

**Status snapshot:** v0.1 alpha. One immutable deployment (`Proquint is Registry, Registrar,
ERC721` over shared `Config`) with **zero external calls and zero add-on coupling**, plus an
optional external sidecar `src/stake/ReputationStake.sol` (plain-ETH credit per ID). 249 tests green
(240 unit incl. a core state-machine invariant suite + 8 sidecar tests; 9 fork tests that skip
without `L1_RPC_URL`/`L2_RPC_URL`). Design is **pre-research**: see
[`specs/design-review.md`](specs/design-review.md) for what is proven vs assumed and the gates
before freezing. Full design map: `specs/design.md`.

---

## Done (summary)

### Architecture
- [x] One deployment over shared `Config`; no cross-contract calls between core components; no
      upgradeability; no virtuals/overrides. Split: `ERC721` / `Registry` / `Registrar` / `Proquint`.
- [x] Shared ERC-173 owner on `Config`; `defaultResolver` and `TokenURI` replaceable.
- [x] Hand-written minimal EIP-721/165 layer (no Solady ERC721).

### Lifecycle / registry
- [x] Single `expiry` deadline drives ACTIVE/GRACE/PREMIUM/FREE; primary = transfer lock;
      reserve = owned-but-not-primary; permissionless `cleanReserve`.
- [x] Consent gate (`setAcceptsReserves`) on all mint-to-others paths; no inbox machinery.
- [x] Overload-free API (`ownerOfId`/`ownerOfNode`, …); `NULL_ID`/`CONTROL_ID` tombstones;
      `_idsByNode` written only on fresh mints; commitment bound to deployment + chain.

### Registrar / pricing
- [x] Commit-reveal (25s–25min, 1 szabo fee); exponential `(2^yrs − 1) × 365 szabo`, 5× twins;
      premium decays 65 ETH → 0 over 65d (no split); `noBatching` on commit/register only.
- [x] Public, pure quotes `priceWei` / `renewPriceWei` (clients and the sidecar never replicate
      pricing).

### Token / fee
- [x] Receiver-side transfer fee (7d, then 1d/ID, cap 255d < grace); `MAX_IDS = 255`;
      self-transfer short-circuit.

### Bridge / Resolver
- [x] One-way L1→L2 mirror; adapter gated to the manager; OP Stack framing; `id != 0` guard.
- [x] Resolver: stale-delegate fix, batch decode guard, decompress fallback, `phase`/`available`.

### Gas (details in `specs/gas.md`)
- [x] Packed `Token`/`Account` slots; lazy default resolver (−22.1k/register); Tier-1/2 micros.
      **Hot paths fully inline** (register/burn/renew/transfer/views/resolver): register −2,356,
      transferFrom −2,272, renew −2,394, burns −2,293 vs shared tails. Per-call `register` now
      **113,156**.

### Stake sidecar (details in `specs/stake.md`)
- [x] Extracted the stake layer out of the core: deleted `StakeVault`/`IStakeVault`, `Config.stakeVault`,
      `setStakeVault`, the five claim/draw hook sites, `pendingPayee` entitlement, and the four
      stETH test suites. Core now has no pointer, no hook, no disabled-feature gas.
- [x] `src/stake/ReputationStake.sol`: plain-ETH credit per ID, depositor-bound `creditOwner`,
      `deposit`/`withdraw`, `registerWithStake` (requires `setAcceptsReserves(true)`), permissionless
      `renewWithStake` that stops once the name is sold, `weightOf` = credit.
- [x] `test/ReputationStake.t.sol` — 8 tests (ownership, consent, insufficient credit, keeper
      autopay, sale guard, unregistered, fuzz round-trip).
- [x] Core invariant suite retained: `test/CoreInvariant.t.sol` (6 invariants, 64×2,560 calls).

---

## To do

### Research (gates before freeze — `specs/design-review.md`)
- [ ] **Q1 pricing/demand simulation** — curve, premium decay, hoarding/secondary market.
- [ ] **Q2 yield-variant justification** — does a stETH/rETH/Aave stake ever beat plain-ETH credit?
      Decides whether the archived yield design is revived.
- [ ] **Q3 commit-reveal MEV simulation** — is the 25s–25min window sufficient?
- [ ] **Q4 migration rehearsal** — record copy over 1k/5k names.
- [ ] **Q7 bridge lifecycle fork test** — lapse/reclaim/burn while relaying.
- [ ] **G5** extend core invariants to re-registration/premium/multi-actor paths.
- [ ] **Admin surface** — timelock vs renounce for `setDefaultResolver` / `withdraw`.
- [ ] **Sidecar pilot data** — `Deposited`/`StakedRenew` sampling, entitlement research after sales.

### Core (next redeploy — `specs/core-boundary.md`)
- [ ] **Drop node APIs from core** — remove `_idsByNode`, `ownerOfNode`, `resolverOfNode`,
      `setResolverForNode`; keep bytes4-only surface. Saves ~22.1k/register (est. ~91k per call).
- [ ] **NodeIndex sidecar** — permissionless `index(id)` cache + `IRegistry` adapter for
      `UniversalResolver`; read-equivalence tests.

### Core
- [ ] **Resolver `records`** — decide whether records clear on re-registration.
- [ ] **Payout policy** — who receives revenue, timing, rejected-ETH behavior + events.
- [ ] **Fuzzing** — full state-machine invariants and fee/premium boundary fuzz.
- [ ] **Batched register reveals** — allow multicall `register` (keep `noBatching` on `commit`);
      saves ~21k intrinsic per extra name. Needs a short security review (`specs/gas.md` §4).
- [ ] **Resolver `approval` hygiene** (optional) — clear stale approval storage on transfer.

### Sidecar (optional follow-ups, `specs/stake.md` §8)
- [ ] **Fork integration test** — commit → `registerWithStake` → keeper `renewWithStake` → sale.
- [ ] **Multi-funder deposit test** — second funder cannot withdraw; first depositor can.
- [ ] **Dapp reads** — `weightOf`/credit views and event-derived credit history.
- [ ] **Yield variant** — deferred, gated on Q2; requires an ETH exit path (Lido queue or swap).

---

## Open decisions
- **Scope** — settled: core = minimal (A), stake = external plain-ETH sidecar (B/P4, zero core
  hooks); yield variant deferred. See [`specs/scope-options.md`](specs/scope-options.md).
- **Registrar extraction** — v0.1 alpha stays monolithic (Option 1; reprice = redeploy + record
  copy, ~20–25k gas/name). Option 2 (delegatecall facet) only if pricing iterates within a
  release cycle. Measured coupling: Registrar → 10 `Config` vars, 75 refs (Registry 20, ERC721 20).
- **Stake entitlement** — depositor-bound is implemented; name-bound (credit rides the token) would
  need core hooks and is rejected unless user research says otherwise.
- **Bridge trust anchor / renewal floor / resolver liveness** — resolved (see Done).

---

## Verification
```shell
forge build
forge test          # 249 tests (9 fork tests skip without L1_RPC_URL / L2_RPC_URL)
forge test --gas-report   # medians are noisy across suites; use per-test A/B (specs/gas.md §1)
```
