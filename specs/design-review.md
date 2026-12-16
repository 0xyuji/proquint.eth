# Design review — evidence, research, and gates

**Status: alpha contract design; pre-audit.** This document separates what is *proven* from what is
*assumed*, lists the research still owed, and prices the one architectural alternative (Registrar
extraction). [`scope.md`](scope.md) is authoritative for active scope. Companions:
[`design.md`](design.md) (what the design is) and [`gas.md`](gas/README.md) (measured costs).

**Security scope before deployment:** independent review must treat `Config` + `Registry` +
`Registrar` + `ERC721` + `Proquint` as a single, immutable state machine, not separately
upgradeable pieces. Validate paid renewals (including exact whole-year price cliffs, grace,
raw-seconds 12-year cap), transfer-fee expiry changes, re-registration and primary-pointer
clearing, commit transaction guard, refunds/reentrancy, and owner powers. Audit external
resolver/adapter calls and failure modes **as integrations**, not as a way to patch core rules.
Bridge and stake/permanent-buy are deferred composition surfaces; their existence does not
establish core safety and their adoption is not a core freeze gate.
See [`attendance.md`](economics/attendance.md) and [`research/core-footnotes.md`](research/core-footnotes.md).

## 1. What is actually proven (executable evidence)

| Claim | Evidence |
| --- | --- |
| Lifecycle state machine is internally consistent | `test/CoreInvariant.t.sol` — 6 invariants; `runs = 64`, `depth = 40` ⇒ 2,560 handler calls total (not per run). All invariants pass; contained handler burns are seed-dependent. Checks: supply == Σ balances; primaries point at existing tokens; node views via `NodeIndex` == id views; `available == (phase == Free)`; effective expiry 0 iff available; live owner == raw owner iff active |
| Pricing formulas are pure and monotone; renewal path-independence at year boundaries | `test/Registrar.t.sol` fuzz (`priceWei`, `renewPriceWei`) |
| Registration/renewal/burn/premium flows behave as specified incl. open reserve mint, self-only premium, tombstones and half-open windows | `test/Registration.t.sol`, `test/Lifecycle.t.sol`, `test/Transfer.t.sol`, `test/Views.t.sol`, `test/Registrar.t.sol` |
| Bytes4-only core + ENS adapter: permissionless indexing grants nothing, node reads track live lifecycle, unindexed nodes read zero | `test/NodeIndex.t.sol` — 6 tests; invariant `invariant_nodeIndexConsistent` compares `index.ownerOfNode` with `ownerOfId` |
| Stake sidecar credit, spending and sale guard hold | `test/ReputationStake.t.sol` — credit-owner-only deposit/withdraw + second-funder burn, staked registration, permissionless keeper renewal, grace renewal, keeper 1-year limit, auto-pay stops after sale, unregistered ID, full lifecycle, fuzz tests |
| The sidecar cannot affect core liveness | structural: the core holds no sidecar pointer and calls it never; the sidecar only calls public/permissionless core functions |
| Bridge framing/auth works against real OP Stack transport | `test/fork/BridgeFork.t.sol` |
| Gas costs are as documented | controlled A/B in `specs/gas/README.md`; typed-write fresh `register` max 90,209 in TransferTest; packed storage remains one slot per token/account |

The test suite (355 unit tests) plus 10 fork tests runs green: **365 tests**.

## 2. What is still an assumption (no evidence yet)

| # | Assumption | Risk if wrong |
| --- | --- | --- |
| A1 | Exponential rent + premium curve produces sane demand/hoarding behaviour | wrong revenue/hoarding economics; no elasticity data |
| A2 | Base annual cost is high enough to discourage bulk passive holding without excluding ordinary use | cheap concentration or unusable names |
| A3 | Recipient binding and the 25 s–25 min window sufficiently limit copied-reveal griefing and competitive ordering | independent aged commitments or other MEV strategies remain profitable |
| A4 | Immutable core and no privileged state import are acceptable for R&D | a rules change requires a new deployment; records do not carry over |
| A5 | Address-level friction meaningfully raises actor-level concentration cost | address splitting defeats the intended economics |
| A6 | Owner-address scoping of resolver records is sufficient | same address reacquiring a name revives its earlier records |
| A7 | Paid reserve mints and holder burn provide enough friction without a consent flag | cap exhaustion / spam and recipient gas costs; no permissionless cleanup |
| A8 | Twin-ID reservation, the premium curve, configurable commit PoW, and transfer fee target distinct abuse surfaces | PoW is optional computational friction, not a storage-spam or identity guarantee |

## 3. Research questions and falsification criteria

| # | Question | Experiment | Falsified if |
| --- | --- | --- | --- |
| Q1 | Does the pricing curve keep names circulating (not hoarded)? | agent-based simulation run: `specs/research/q1-pricing-sim.py` (5yr horizon, 3 seeds) — exponential vs flat rent | long-term holders dominate and secondary market stays thin |
| Q2 | How sensitive is concentration to base price and ETH price? | sweep annual cost, demand, actor budgets, and address counts | realistic actors sustain large inventories cheaply |
| Q3 | Is commit-reveal sufficient against reveal-sniping? | mempool simulation with 25 s–25 min window | sniping is profitable at realistic gas |
| Q4 | Does the migration plan actually work? | five-name manual re-registration in `test/Migration.t.sol`; no state import or batch reveals | migration loses state or bricks users |
| Q5 | Are resolver records safe across ownership changes? | different-owner blank read and same-owner reacquisition tests; ENSIP-10 integration still open | stale records served to a distinct owner, or same-owner revival is unacceptable |
| Q6 | Can reserves be griefed within `MAX_IDS`? | holder burn releases a slot; another registrant reclaims that same ID after it becomes free; full economic simulation open | cap exhaustion while holder cannot act and names remain unclaimed |
| Q7 | Which cross-chain authority model fits the namespace? | compare Ethereum-authoritative mirrors, independent deployments, and app-selected canonical deployments | no model has explicit finality, conflict, and recovery semantics |
| Q8 | Does the exponential prepaid curve outperform flat/capped alternatives? | rerun demand simulation across price and elasticity ranges | lock duration falls without improving circulation or concentration |
| Q9 | Do twin reservation, premium, commit, and transfer charges each change their target behavior? | isolate each mechanism in simulation/adversarial tests | a charge is non-binding or creates a larger bypass incentive |
| Q10 | What does transaction-level `noBatching` actually prevent? | model one actor across addresses, bundles, and many transactions | documentation implies actor uniqueness or global rate limiting |
| Q11 | Can permissionless renewal preserve abandoned inventory too cheaply? | model third-party sponsors renewing names whose owners take no action | payment is mistaken for owner activity or materially blocks recirculation |

## 4. Threat model

| Actor | Capability | Current mitigation | Residual |
| --- | --- | --- | --- |
| Squatter | register many names, long terms, and split them across addresses | exponential prepaid terms, annual rent, twin reservation | `MAX_IDS` is per address; rent may still be cheap; Q1/Q2/Q8 |
| Front-runner | watch mempool for reveals | commit-reveal 25 s–25 min, digest binds deployment+chain+recipient | Q3 |
| Griefer | unsolicited reserve mints / transfers | sender pays registration/transfer friction; recipient can burn active or fully-free reserves for a balance-funded base-day quote; fully-free records also clear on that ID's re-registration | refund is best effort; the recipient still pays gas and must act unless a third party reclaims; Q6 |
| Owner/admin | repoint `defaultResolver`/`tokenURIGenerator`, withdraw fees | single owner, no timelock, zero-address sentinel | admin compromise or resolver/metadata liveness failure; needs timelock/renounce decision |
| Multi-address actor | bypass balance caps and per-account friction | only economic costs survive address splitting | no identity uniqueness; Q2/Q10 |
| Renewal sponsor | keep another account's abandoned names from expiring | renewal always charges the public quote; owner can clear primary and burn while active | no owner intent is required; inactive/lost owners cannot force release; Q11 |
| Receiver/refund callback | reenter after a safe transfer or ETH refund | ownership/payment effects occur before callbacks; guarded registration entries share transient state | unguarded surfaces remain callable and must preserve invariants |
| Deferred sidecar/bridge | exploit optional composition or stale cross-chain state | zero core callbacks/pointers; separate contracts | separate threat models and audits if selected later |
| Resolver delegate | hijack reads | delegate scoped to setter's address while it is current owner; non-zero delegate must have code (EOA burned); self-delegate burned | A6; stale delegates may reactivate if an address reacquires a name |

## 5. Registrar extraction cost (alternative considered, deferred)

The core is one deployment (`Proquint is Registry, Registrar, ERC721` over shared `Config`). The
Registrar currently touches **7 `Config` storage fields in ~78 word-boundary references**:
`_account` 27, `_token` 24, `commitments` 8, `_resolverOf` 6, `_approvals` 5, `_totalSupply` 4,
`defaultResolver` 4. Extracting it means moving or exposing exactly those.

| Option | Engineering | Gas | Verdict |
| --- | --- | --- | --- |
| **1. Stay monolithic** (chosen) | ~0; no interface, trust boundary, or audit delta | 0 | No cross-contract calls between Registry, Registrar and ERC721 components; ERC-721 receiver, refund and metadata calls still occur. Rule changes require a new deployment without state import (§5.1) |
| **2. Delegatecall facet** (replaceable Registrar, one address) | ~1–2 days + 40–60 tests (routing, frozen storage layout, selector clashes, `msg.value`, `receive()`); audit +1 contract | +~2.6k/call delegatecall +~1–2k dispatch ≈ **3–5%** on a 100–200k register | Only if pricing iterates more than once per release; document the layout freeze and upgrade key first |
| **3. Separate Registrar contract** | ~1–2 weeks + test rewrite; ~10 privileged mutators or a purpose-built interface | several external calls ≈ **+30–70k/register**, plus repeated auth | Only if the Registrar is a separate product surface; privileged mutators are the attack surface the monolith avoids |

Recommendation: **Option 1 for the research alpha**, with the written migration policy below.
External composition never forces a split, so Registrar extraction is orthogonal. Archive precedent
supports option 2's *shape* (immutable core + replaceable policy pointer) if it ever becomes
necessary; see §6.

### 5.1 Alpha migration policy (no upgrade path)

1. Deploy the new `Proquint` and any selected resolver compatibility contracts. Deferred sidecars
   and bridges are not part of core migration.
2. **No state-copy API exists.** Existing records, expiry, resolver settings, approvals, and
    account records cannot be imported. Owners must pay and re-register each name on the new
   deployment; expiry is rounded up to whole years (at most one extra year), and each owner must
    reveal their own primary. An operator may reveal reserves without recipient opt-in
    on the **new** core. Every commit and every reveal needs its own transaction; each commitment
   must be revealed between 25 seconds and 25 minutes later. The operator pays each quoted price.
   The five-name `test/Migration.t.sol` rehearses this voluntary flow, **not** preservation of all
   on-chain state or 1k/5k throughput. Contested names have no priority on the new deployment.
3. Old commitments are deployment-bound and cannot be reused; users commit on the new core.
   Old resolver records and sidecar credit are not copied; users must configure the new deployment
   and withdraw credit from the old sidecar themselves.
4. Update client addresses; verify `ownerOfId`/`phase` on a sample before announcing.

## 6. Prior art — what the archive already tells us

Full notes: [`research/README.md`](../research/README.md). Adopt: immutable core + replaceable policy
pointer (old commitments/registrar funds stranded, no state migration — keep fee custody out of the
replaceable contract); an explicit "policy decides, core enforces invariants" boundary; a
liability-aware treasury bucket (pq4's `reserved = Σ prepaidDays`); pure, separately-tested pricing
(tempo's inlined pricing had zero fuzz tests); commit binding to deployment + chain.

Do not revive: hybrid v1/v2 subregistry ownership (tempo H-1); `defaultSubRegistry = address(this)`;
 unsolicited inbox delivery (no inbox in the current core); broad `noBatching` on
transfers/approvals/resolver writes; single-sig instant `setRegistrar`/`setDefaultResolver`,
unrestricted `withdraw`, or `MAX_YEARS = 50` with unchecked pricing; resolver data+logic in one
upgradeable contract; copying the archived tree (`redesign-2025-12` cannot build — reference only).

Prior art on stake: no archived iteration used staking or slashing. Only prepaid rent and pq4's
`reserved` liability bucket are deposit-like; commits no longer collect ETH and transfer penalties
are time-based. Per-ID prepaid credit is novel in this lineage and remains deferred composition.

## 7. Design gaps, ranked (what a reviewer should push on)

1. **Pricing/demand research (Q1) — run, not falsified.** `specs/research/q1-pricing-sim.py`
   (agent sim, 5yr, 3 seeds; synthetic demand so treat as directional): the exponential curve
   shortens prepaid locks (mean term 2.7yr vs 5.1yr flat) and roughly doubles renewal activity
   (1044 vs 474), i.e. it behaves like rent rather than a sale. Desirable-name squatting ≈ 0%,
   gini 0.30 (not domination), secondary share 3.8% (thin, but with no squatters and no
   buy-out price discovery in the model). Two secondary findings: (a) the receiver-side transfer
   fee is non-binding at realistic balances (7d fee ≪ price — scenario C == B); (b) flat rent
   locks names ~2x longer, confirming the exponent is the anti-hoarding mechanism. Limitations:
   no third-party buyer market, term choice is utility-driven by assumption. Not falsified:
   holders do not dominate AND the market-thinness failure mode has no squatting to feed it.
2. **Address splitting and sponsored abandonment are not modeled (A5)** — `MAX_IDS`, primary
   limits, and transaction guards constrain accounts or calls, not actors. Anyone can also renew a
   name without owner action. Q2/Q10/Q11 must quantify what economic cost remains.
 3. **Commit-reveal efficacy (Q3) — modeled for copied reveals only.**
    `specs/research/q3-mev-sim.py`: the digest binds the recipient, so copying a reveal cannot
    redirect that particular mint to the copier. A third party can consume the same commitment
    by revealing for its intended recipient; separate actors with their own commitments can
    still compete for the available name. The simulation prices the copied-reveal nuisance,
    not independent competition, ordering manipulation, or every MEV strategy. The 25s minimum
    blocks same-transaction commit/reveal, not competing aged commitments; empirical mempool
    behavior and realistic competition remain open.
4. **Migration policy partially rehearsed (Q4)** — `test/Migration.t.sol` reproduces owners, one primary, reserves, balances, approximate expiries and supply for five cooperative names, each with a separate commit and reveal. The old policy's privileged state-copy estimate was impossible: the new core has no import API. Full-scale 1k/5k throughput, contested names, resolver and sidecar configuration remain unproven.
5. **Admin surface** — `setDefaultResolver` / `withdraw` are instant, single-owner. Decide timelock or immutable-bootstrap before audit.
6. **Resolver record lifecycle (A6)** — owner-change tests added (previous owner cannot write, new owner overwrites); external ENSIP-10 integration validation remains (Q5/G4).
7. **Core invariant suite** — multi-actor transfers/primaries and re-registration after burn run in the random walk. Premium reclaim uses separate `premiumCommit` / `premiumReveal` actions; a deterministic test proves a successful aged reveal, but random-walk success is not guaranteed.
8. **Cross-chain authority is undecided (Q7)** — the existing mirror test proves one transport
   path, not that an L1-authoritative mirror is the right namespace model.
9. **ENS node-write compatibility** — node reads are covered by `NodeIndex` and tested; node **writes** are id-based only (migration note done). No integration that can only call node setters is known.
10. **Deferred composition** — sidecar and bridge tests remain useful evidence, but neither module
    is part of the current core claim or freeze criteria.
11. **Core callback coverage** — receiver callback state/primary accounting and a burned
    nested commit during a refund are tested. Other callback interleavings (e.g. renewal or
    withdrawal) have not been exhaustively fuzzed.

## 8. Gates before freezing

- **G1 (research)**: Q1–Q3 and Q8–Q11 documented with sensitivity ranges; design confirmed or adjusted.
- **G2 (security)**: external audit of the core; admin-surface decision (timelock vs renounce).
- **G3 (operations)**: migration rehearsal (Q4) and deployment runbook (roles, treasury).
- **G4 (compat)**: resolver record-lifecycle decision (A6) and ENSIP-10 integration check.
- **G5 (evidence)**: extend core invariants to re-registration/premium/multi-actor paths; adapter
  equivalence is covered (`test/NodeIndex.t.sol`, `invariant_nodeIndexConsistent`). Receiver and
  refund callback regressions are covered; broader adversarial callback fuzzing remains open.

## 9. Non-goals for the alpha

Dapp polish, stake/permanent-buy, auto-renew, proof of personhood, bridge/L2 authority, premium
sharing, yield backends, governance, financialized positions, and an upgradeable Registrar.
