# Tasks — Proquint Name System

Living task list. Detailed rationale lives in `specs/` (index in `specs/README.md`, design map in
`specs/design.md`); audit artifacts in `x-ray/`.

**Status snapshot:** v0.1 alpha. One immutable deployment (`Proquint is Registry, Registrar,
ERC721` over shared `Config`) + optional `src/stake/StakeVault` module. 272 tests green
(incl. mainnet-fork suites, a core state-machine invariant suite and a stake
invariant suite). Design is **pre-research**: see [`specs/design-review.md`](specs/design-review.md)
for what is proven vs assumed and the gates before freezing.. Full design map: `specs/design.md`.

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

### Token / fee
- [x] Receiver-side transfer fee (7d, then 1d/ID, cap 255d < grace); `MAX_IDS = 255`;
      self-transfer short-circuit.

### Bridge / Resolver
- [x] One-way L1→L2 mirror; adapter gated to the manager; OP Stack framing; `id != 0` guard.
- [x] Resolver: stale-delegate fix, batch decode guard, decompress fallback, `phase`/`available`.

### Gas (details in `specs/gas.md`)
- [x] Packed `Token`/`Account` slots; lazy default resolver (−22.1k/register); Tier-1/2 micros.
      **Hot paths fully inline** (register/burn/renew/transfer/views/resolver/stake): register
      −2,356, transferFrom −2,272, renew −2,394, burns −2,293 vs shared tails. Per-call `register`
      now **113,156**. `renewPriceWei` is a public quote, not a one-off internal.

### Stake module (details in `specs/stake.md`)
- [x] `StakeVault`: shared stETH, per-ID shares, owner-only renewal draws, sticky `pendingPayee`
      entitlement, rotation guards, opt-in hooks, fuzz + real-Lido fork tests (R1/R2 closed).

---

## To do

### Research (gates before freeze — `specs/design-review.md`)
- [ ] **Q1 pricing/demand simulation** — curve, premium decay, hoarding/secondary market.
- [ ] **Q2 stake longevity Monte Carlo** — APY/slashing paths, depletion vs top-ups.
- [ ] **Q3 commit-reveal MEV simulation** — is the 25s–25min window sufficient?
- [ ] **Q4 migration rehearsal** — record copy over 1k/5k names.
- [ ] **Q7 bridge lifecycle fork test** — lapse/reclaim/burn while relaying.
- [ ] **G5** extend core invariants to re-registration/premium/multi-actor paths.
- [ ] **Admin surface** — timelock vs renounce for resolver/vault/withdraw.

### Core (next redeploy — `specs/core-boundary.md`)
- [ ] **Drop node APIs from core** — remove `_idsByNode`, `ownerOfNode`, `resolverOfNode`,
      `setResolverForNode`; keep bytes4-only surface. Saves ~22.1k/register (est. ~91k per call).
- [ ] **NodeIndex sidecar** — permissionless `index(id)` cache + `IRegistry` adapter for
      `UniversalResolver`; read-equivalence tests.
- [ ] **Credit sidecar** — external ETH credit + permissionless `autoRenew` (reputation per id,
      no core hooks).
- [ ] **Remove core stake hooks** (`stakeVault` slot + 5 sites) once the sidecar is chosen.

### Core
- [ ] **Resolver `records`** — decide whether records clear on re-registration.
- [ ] **Payout policy** — who receives revenue, timing, rejected-ETH behavior + events.
- [ ] **Fuzzing** — full state-machine invariants and fee/premium boundary fuzz.
- [ ] **Batched register reveals** — allow multicall `register` (keep `noBatching` on `commit`);
      saves ~21k intrinsic per extra name. Needs a short security review (`specs/gas.md` §4).
- [ ] **Resolver `approval` hygiene** (optional) — clear stale approval storage on transfer.

### Stake module
- [x] **Core state-machine invariants** — `test/CoreInvariant.t.sol` (6 invariants, 64×2,560 calls).
- [x] **Edges + fuzz** — `StakeEdges.t.sol` (7 boundary tests: exact price, −1 wei, multi-year,
      rounding overshoot, exit) and `StakeInvariant.t.sol` (stateful suite: share conservation,
      vault backing, entitlement). Coverage maths/edges documented in `specs/stake.md` §9.
- [ ] **R4–R8 data** — Lido risk series, Aave treasury-parking trial, rETH exit study, migration
      rehearsal, dapp read batching (`specs/stake-research.md` §B).
- [ ] **Dapp** — pending-payee claim UX, batched stake reads, `tsc`/`vite` build verification.
- [ ] **Open decisions** — premium compensation (deferred), `autoRenew` (dropped for v1), first
      vault choice (`aWETH` fallback), registrar extraction if pricing must iterate.

---

## Open decisions
- **Scope** — core = minimal (A); stake optional (B). Decision pending: keep attached P1 hooks vs
  move to a fully external plain-ETH credit wrapper (P4, zero core hooks) per
  [`specs/scope-options.md`](specs/scope-options.md).
- **Registrar extraction** — v0.1 alpha stays monolithic (Option 1; reprice = redeploy + record
  copy, ~20–25k gas/name). Option 2 (delegatecall facet) only if pricing iterates within a
  release cycle. Measured coupling: Registrar → 10 `Config` vars, 75 refs (Registry 20, ERC721 20).
- **Stake module** — settled per `specs/stake.md`; open items listed under To do.
- **Bridge trust anchor / renewal floor / resolver liveness** — resolved (see Done).

---

## Verification
```shell
forge build
forge test          # 272 tests (fork suites skip without L1_RPC_URL / L2_RPC_URL)
forge test --gas-report   # medians are noisy across suites; use per-test A/B (specs/gas.md §1)
```
