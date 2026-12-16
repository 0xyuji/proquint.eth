# Tasks — Proquint Name System

Living task list. Detailed rationale lives in `specs/` (index in `specs/README.md`, design map in
`specs/design.md`); audit artifacts in `x-ray/`.

**Status snapshot:** core research alpha. One immutable deployment (`Proquint is Registry,
Registrar, ERC721` over shared `Config`) with **no privileged add-on hook**, plus the
optional `NodeIndex` namehash-format adapter. Standard ERC-721 receiver callbacks, ETH
refunds/withdrawal, and metadata generation remain external-call surfaces. The stake sidecar and
bridge are retained composition experiments, not active scope or deployment requirements. The core is
bytes4-only (no node state). 365 tests green (355 unit incl. a core state-machine invariant suite,
6 `NodeIndex` tests and 13 sidecar tests; 10 fork tests that skip without
`L1_RPC_URL`/`L2_RPC_URL`). Design is **pre-research**: see
[`specs/design-review.md`](specs/design-review.md) for what is proven vs assumed and the gates
before freezing. Full design map: `specs/design.md`.

## Current focus — core design, pricing, and economic abuse

Research alpha, not a migration or product rollout. The thing under study is one `bytes4` ID as
one ERC-721 token: commit/reveal registration, expiry/renewal/reclaim, primary and reserve ownership,
transfer rules, and the minimal resolver pointer. Preserve one registration-side call per
transaction. Next work must be a core invariant, pricing/economic-abuse experiment, failure case,
simplification, or controlled gas measurement. Per-address limits and transaction friction are not
proof of unique humans; research must model address splitting and multi-transaction actors. Do not
expand the stake/permanent-buy sidecar, bridge, governance, migration operations, or
speculative add-ons in this pass. The dapp is reviewed only as an existing integration surface;
it does not change core scope. Existing optional modules remain in the tree as evidence only.
The authoritative boundary and research order are in [`specs/scope.md`](specs/scope.md).

**Attendance is paid renewal by anyone**, not annual owner authentication. The base price makes
it costly to sustain names; multi-year registration is exponentially priced. The exact 1-/2-year
and remaining-time boundaries, including the 1-second price cliff at whole years, are checked in
[`specs/economics/attendance.md`](specs/economics/attendance.md). External batch renewal needs only public
`renew`/`renewPriceWei`; no special stake/bridge access. The immutable core is research-stage and
pre-audit; old inbox and attached stake designs are footnotes, not a roadmap.
Format-only ERC research: [`docs/ERC.md`](docs/ERC.md) (local draft, no ERC number).
**Open format mismatch:** the original proquint bit order used by the draft differs from
`LibProquint`'s low-bit-first implementation; see [`docs/format-compat.md`](docs/format-compat.md).
No core encoding change is authorized until its label/node/metadata impact is decided.
Privacy/stealth/ZK are scoped as external experiments in [`docs/privacy.md`](docs/privacy.md);
they cannot hide the public ID or current ERC-721 owner.

---

## Done (summary)

### Architecture
- [x] One deployment over shared `Config`; no cross-contract calls between core components; no
      upgradeability; no core virtuals/overrides (`NodeIndex` overrides `INodeSource`). Split:
      `ERC721` / `Registry` / `Registrar` / `Proquint`.
- [x] Shared ERC-173 owner on `Config`; `defaultResolver` and `TokenURI` replaceable.
- [x] Hand-written minimal EIP-721/165 layer (no Solady ERC721).

### Lifecycle / registry
- [x] Single `expiry` deadline drives ACTIVE/GRACE/PREMIUM/FREE; primary = transfer lock;
      reserve = owned-but-not-primary; holder-only `burn` (no cleanup call).
- [x] Remove reserve opt-in flag; paid `registerTo` can mint to others without
      setting primary, while premium registration is self-only. No inbox machinery.
- [x] No non-standard overloads (standard `safeTransferFrom` 3/4-arg and unambiguous `expiry`
      remain); `NULL_ID`/`CONTROL_ID` tombstones; commitment bound to deployment + chain.
- [x] **Bytes4-only core/state**: internal `_token`/`_approvals`/`_resolverOf`/`_account.primary` keyed by normalized `bytes4`; ERC-721 `uint256` boundary guarded; `MAX_SUPPLY` exposed;  `_idsByNode`/`ownerOfNode`/`resolverOfNode`/`setResolverForNode` removed;
      `getNode` kept as a pure convenience. Node reads via the adapter; writes via `setResolverForId`
       (ABI break documented in `specs/core/registry.md`).

### Registrar / pricing
- [x] Commit-reveal (25s–25min, nonpayable PoW); exponential `(2^yrs − 1) × 365 szabo`; twin IDs unregisterable, `MAX_SUPPLY = 2^31 − 2^15`;
      premium decays 65 ETH → 0 over 65d (no split); `noBatching` on commit/register only.
- [x] Public, pure quotes `priceWei(uint8)` / `renewPriceWei(uint8,uint256)` (clients and the sidecar never replicate pricing).

### Token / fee
- [x] Receiver-side transfer fee (7d, then 1d/ID, cap 255d < grace); `MAX_IDS = 255`;
      self-transfers revert `TransferToSelf` (intentional non-standard ERC-721 restriction).
- [x] 2026-12-16 heavy-function pass: single-slot token/account caches, inline commitment/pricing,
      static-difficulty fast paths, bounded unchecked math, `renewPriceWei` overflow guard;
      measured A/B in [`specs/rethink-2026-12-16.md`](specs/rethink-2026-12-16.md).

### Deferred bridge artifact / active resolver compatibility
- [x] One-way L1→L2 mirror; adapter gated to the manager; OP Stack framing; `L2Registry.setOwner`
      rejects both reserved tombstones (`0` and `0xffffffff`). OP adapter rejects nonzero `msg.value`
      (`NonZeroValue`) because the L2 entry point is non-payable; generic messenger still forwards a
      documented transport fee. Test: `test_bridge_ownerPushesSetOwner`.
- [x] Resolver: stale-delegate fix, EOA/self-delegate burn (`InvalidDelegate`), batch decode
      guard, decompress fallback, node-0 multicall cache; `phase`/`available` are `Registry` views,
      not resolver methods.
- [x] Resolver pointer hygiene: `_resolverOf` is cleared on reclaim and holder burn, fresh mints
      write nothing, and `resolverOfId` falls back to the live `defaultResolver`. Tests:
      `test_resolver_clearedOnBurn_andReregister`, `test_resolver_clearedOnReclaim`,
      `test_resolver_reclaimFollowsCurrentDefault`.

### Gas (details in `specs/gas/README.md`)
- [x] Packed `Token`/`Account` slots; lazy default resolver; **2 cold slots per name** (node mapping
      removed). Tier-1/2 micros.
      **Hot paths fully inline** (register/burn/renew/transfer/views/resolver): register −2,356,
      transferFrom −2,272, renew −2,394, burns −2,293 vs shared tails. Per-call `register` now
      **90,209** with typed `Token` writes (raw-slot variant: 89,866); storage floor ≈ 44.2k.
      Typed writes are a readability choice, not a gas win.

### Node adapter (details in `specs/compat/namehash.md`)
- [x] `src/NodeIndex.sol`: permissionless `index`/`indexBatch` cache `namehash4(id) → id`;
      `ownerOfNode`/`resolverOfNode`/`isApprovedForAll` for `UniversalResolver`; `getNode` pure.
      One-time ~22k index write, opt-in; core pays nothing.
- [x] `script/Deploy.s.sol` wires `Proquint → NodeIndex → UniversalResolver` +
      `setDefaultResolver`.
- [x] `test/NodeIndex.t.sol` — 6 tests (permissionless index grants nothing, lifecycle-tracked node
      views, unindexed reads zero, empty/nonempty batch + approvals); `CoreInvariant` node check via the adapter
      (`invariant_nodeIndexConsistent`).

### Deferred stake composition artifact (details in `specs/deferred/stake.md`)
- [x] Extracted the stake layer out of the core: deleted `StakeVault`/`IStakeVault`, `Config.stakeVault`,
      `setStakeVault`, the five claim/draw hook sites, `pendingPayee` entitlement, and the four
      stETH test suites. Core now has no pointer, no hook, no disabled-feature gas.
- [x] `src/stake/ReputationStake.sol`: plain-ETH credit per ID; first depositor sets
      `creditOwner`, and only that owner may top up/withdraw; `registerWithStake`
      needs no reserve opt-in; permissionless `renewWithStake` checks the **raw** owner (so it
      works in grace), stops once the name is sold, and limits non-owner keepers to 1 year
      (`KeeperLimitedToOneYear`) while the credit owner may choose any term; events emit normalized
      IDs; `weightOf` = credit.
- [x] `test/ReputationStake.t.sol` — 13 tests (credit-owner only deposit/withdraw, second-funder
      burn, staked registration + consent + insufficient credit, keeper autopay, grace
      renewal, keeper 1-year limit, sale guard, unregistered ID, full lifecycle, two fuzz tests).
- [x] Core invariant suite retained: `test/CoreInvariant.t.sol` (6 invariants; `runs = 64`,
      `depth = 40` ⇒ 2,560 handler calls total, not per run).

---

## To do

### Next review work (ordered; dapp is a client, not a core feature)
- [x] **Reserve refund + burn lifecycle** — implemented simply: burn pays
      `min(max(30, remainingDays) × PRICE_PER_DAY, balance)` (best effort, no escrow), and the
      burned record uses `owner = 0` + a back-dated expiry to express the 15-day wait and
      65-day premium window. No permissionless cleanup entry point exists. See
      [`specs/economics/reserve-refund-decision.md`](specs/economics/reserve-refund-decision.md).
- [ ] **P1: refund funding decision** — the current payout is balance-funded and can be
      underfunded after `withdraw()`. Decide whether to keep that, add a pull-credit path for
      contracts that cannot receive ETH, or introduce a funded liability (per-ID escrow) later.
      Also model recipient gas and cap-fill spam under open `registerTo`.
- [x] **Premium entry point simplified** — `registerPremium(bytes32)` is self-only by
      signature; dapp ABI, commitments, and caller-primary checks use the new shape.
- [ ] **P1: evaluate optional view surface only** — `getNode` (pure format helper),
      `phase`/`available` (lifecycle convenience) and raw `resolver(uint256)` can live
      in clients/adapters, but removing them breaks current ABI/UX and does not change
      Sybil economics. Do not remove `MAX_IDS`, commit/noBatching,
      paid renewal, or the primary pointer merely to reduce bytecode.
- [ ] **P0: transfer policy review** — self-transfers now revert `TransferToSelf`; verify
      marketplace/ERC-721 integration assumptions and fuzz rollback of approval, balances and
      expiry across owner/operator/safe entry points. See [`specs/core/edges.md`](specs/core/edges.md).
- [ ] **P1: core and adapter cleanup decisions** — test resolver record and approval/delegate behavior after transfer/reacquisition.
      A fully-free primary stays counted until re-registration; keep adapter policy outside core.
- [ ] **P2: typed-write gas tradeoff** — retain packed `Token` typed assignments as requested;
      do not count the historical raw-slot gas wins as current (+343 gas/fresh register,
      +335 gas/non-self transfer max, +299 runtime bytes). New proposals need same-profile
      Solc A/B and a concrete readability/correctness benefit.
- [ ] **P1: exercise dapp registration recovery end to end** — add a UI test runner and simulate
      commit → reload during/after confirmation → reveal, failed reveal → retry, wallet switch,
      expired/consumed commitment, and unavailable localStorage. Verify on-chain block time and
      that saved secrets never cross chain/deployment/wallet boundaries.
- [ ] **P1: isolate client identity and input races** — test an address lookup finishing after
      the user edits the field; test two configured contract addresses on the same chain with
      cached history. Check indexer live-feed behavior and invalidation on chain/wallet changes.
- [ ] **P2: lifecycle UX and transfers** — add UI tests for the receiver-side fee warning when
      transfer moves expiry into grace (subtract from raw expiry, not remaining time), and for
      `phase` versus the raw historical ERC-721 owner. Refresh the remaining date-sensitive
      screens at lifecycle boundaries and re-quote premium immediately before reveal.
- [ ] **P2: registration callbacks and independent competition** — fuzz refund callbacks from
      `register*`/`renew` (renewal reentry is intentionally allowed), and test aged independent
      commitments competing for a newly free ID. Do not describe copied-reveal protection as
      general front-running prevention.
- [ ] **P3: format and deployment checks** — add shared contract/client encoding vectors and
      validate custom-chain RPC ID and configured contract bytecode before enabling writes.
- [ ] **P3: research gates** — price/address-splitting sensitivity, sponsored abandoned names,
      resolver record/reacquired-owner permissions, admin posture and external security review.

### Research (gates before freeze — `specs/design-review.md`)
- [ ] **Pricing sensitivity refresh** — test base annual cost, exponential prepayment, twin-ID
      reservation, premium curve, commit PoW, and transfer fee independently across ETH-price and
      demand ranges. Include address splitting; do not report a “Sybil-proof” aggregate score.
- [ ] **Concentration/adversary model** — quantify how many names one actor can sustain across
      addresses and transactions, including third-party renewal of abandoned names. Distinguish
      bounded griefing, paid sponsorship, and identity uniqueness.
- [x] **Q1 pricing/demand simulation** — `specs/research/q1-pricing-sim.py`: exponential rent
      shortens prepaid locks (2.7yr vs 5.1yr flat) and doubles renewals; squatting ≈ 0%, gini 0.30.
      Not falsified. Transfer fee shown non-binding at realistic balances (sim finding).
- [x] **Archived yield-variant study** — `specs/research/q2-yield-mc.py`: gross yield clears
      swap overhead only at >=0.1 ETH balances; the exploit/depeg tail (12yr p5 = 0) exceeds the
      whole benefit. The result remains historical; yield is outside current scope.
- [x] **Q3 commit-reveal MEV simulation** — `specs/research/q3-mev-sim.py`: recipient-bound
       commitments prevent a copied reveal from redirecting ownership. Its consumption-griefing
       model is not a model of independent competing commitments or all mempool strategies;
       test those separately before claiming the 25s–25min window is sufficient.
- [x] **Q4 small migration rehearsal** — `test/Migration.t.sol`: five cooperative names
      re-registered on a fresh core; owner reveals primary, operator reveals reserves in separate
      transactions, paying exact quotes. Checks owners, primary, balances, supply and terms
      (within one year). The apparent `CommitmentTooOld` anomaly was a `vm.prank` consumed by
      an external price quote in the call's value expression.
- [ ] **Q4 large migration gate** — no privileged state-copy API exists. 1k/5k throughput,
      competition for names, resolver reconfiguration and credit withdrawals need an operational
      rehearsal or a separately approved migration design; do not call this a record copy.
- [ ] **Q5 resolver records across ownership changes** — adversarial reads + ENSIP-10 checks.
- [ ] **Q6 reserve griefing within `MAX_IDS`** — unsolicited transfers + holder-burn/reclaim simulation.
- [x] **Archived bridge lifecycle fork test** — `test_fork_lifecycle_reclaim_mirrorsNewOwner` (lapse →
      re-register → bridge → real relayed frame updates the L2 mirror).
- [ ] **Stake adoption work** — deferred until core pricing is stable and a separate composition
      scope is approved.
- [ ] **G1 (research)** — Q1–Q3 and Q8–Q11 documented with sensitivity ranges; design confirmed
      or adjusted.
- [ ] **G2 (security)** — external audit of the core; admin-surface decision. Sidecars and bridges
      require separate reviews if selected later.
- [ ] **G3 (operations)** — migration rehearsal (Q4) and deployment runbook.
- [ ] **G4 (compat)** — resolver record policy (decided: persist) and ENSIP-10 check.
- [ ] **G6 (sidecar)** — deferred; not a core freeze gate.
- [x] **G5 core invariants** — multi-actor transfers/primaries (3 actors) and re-registration
      after burn; premium reclaim uses separate `premiumCommit` and `premiumReveal` actions,
      with a deterministic success test (random-walk success is not guaranteed).
- [x] **Alpha admin posture** — retain the existing single owner as already recommended in
      `specs/design-review.md` §5; `transferOwnership` can hand it to a timelock later without
      modifying the immutable core. Timelock/renounce before freeze and external audit remain G2.

### Core / adapter (follow-ups)
- [x] **ENS node-write migration note** — documented in `specs/core/registry.md`: writes are id-based;
      reads preserved via `NodeIndex`; indexing is permissionless.
- [x] **Indexer decision** — documented: operator `indexBatch` or user indexing; either is safe.
- [x] **L2 node reads** — decision: `L2Registry` keeps its bridge-local node cache.
- [x] **Bridge edge pass** — canonical ID normalization on L1/L2, adapter contract check,
  L2Bridge registry event + setter contract guards, L2Registry rejects all twin IDs; added
  Bridge.t.sol admin/normalization/revert coverage (30 unit tests) and Resolver edge tests
  (45 tests). Compaction/risk notes live in `specs/deferred/bridge.md`.

### Core
- [x] **Resolver `records`** — reads/writes scoped to the current live owner;
      a different owner reads blank records, with no clearing write on core paths.
      Same-address reacquisition revives earlier records. See `specs/compat/resolver.md`.
- [x] **Payout policy** — documented in `specs/core/registrar.md`: `withdraw()` sends only
      the whole balance and emits `FeesWithdrawn(owner, amount)`; burn refunds are paid
      from that balance (best effort); excess registration overpayment is immediate and a
      burning recipient reverts.
- [x] **Fuzzing** — `CoreInvariant` (state machine), `EdgeFuzz` (pricing/marginal identity, commit
      window, lifecycle seams, renew cap, node adapter, credit conservation), plus edge/revert
      coverage in Registration/Lifecycle/Transfer/Views/Registrar/NodeIndex/ReputationStake
      (low-timestamp fresh slot, reclaim-primary clear, self re-registration, premium dead
      primary, zero-treasury/low-timestamp burn, ERC-721 wrong receiver, stake overflow/zeros).
- [x] **Registration batching burned** — restored `noBatching` to `commit` and every
      `register*` path; even pre-committed reveals require separate transactions. Tests assert
      a second reveal in one transaction reverts atomically.
- [x] **External-callback regression coverage** — receiver reads final accounting/expiry and sets
      primary; refund recipient's guarded commit reentry fails without storing its commitment.
      Broader callback interleaving fuzzing remains a pre-freeze research item.
- [x] **Resolver `approval` hygiene** — decision: owner-scoped approvals are inert after transfer;
       they can reactivate if the same address reacquires the name. No clearing write/hook added.
       Documented in `specs/compat/resolver.md`.

### Sidecar (optional follow-ups, `specs/deferred/stake.md` §8)
- [x] **End-to-end sidecar test** — `test_fullLifecycle_registerRenewSell` (commit → staked
      register → keeper renew → sale stops autopay → seller recovers credit).
- [x] **Credit-owner funding test** — `test_secondFunder_cannotDepositOrWithdraw` (only the first
      depositor may top up or withdraw).
- [ ] **Dapp reads / yield variant** — deferred; not a current work item.

---

## Open decisions
- **Scope** — settled for this pass: immutable naming/lifecycle/pricing core plus minimum resolver
  compatibility. Stake, permanent-buy, auto-pay, yield, and bridges are deferred composable
  layers. See [`specs/scope.md`](specs/scope.md).
- **Registrar extraction** — v0.1 alpha stays monolithic (Option 1; changing the pricing in a
  deployed immutable core requires a new deployment, with no state-copy API). Option 2 (delegatecall facet) only if pricing iterates within a
  release cycle. Measured coupling: Registrar → 7 `Config` storage fields, ~78 refs; options priced
  in [`specs/design-review.md`](specs/design-review.md) §5.
- **Stake entitlement** — not a current core decision. The existing depositor-bound experiment is
  retained; any future entitlement model must remain external.
- **ENS surface** — settled: bytes4-only core; node reads via the optional `NodeIndex` adapter, node
  writes are id-based. The migration note is done (`specs/core/registry.md`); any residual question is
  only whether an integration can *exclusively* call node setters (none known).
- **Cross-chain authority** — open for later research: Ethereum-authoritative mirror, independent
  per-chain namespaces, or application-selected canonical deployment. No choice changes core rules.

---

## Verification
```shell
forge build
forge test          # 365 tests (355 unit + 10 fork; fork skips without L1_RPC_URL / L2_RPC_URL)
forge test --gas-report   # medians are noisy across suites; use per-test A/B (specs/gas/README.md §1)
```
