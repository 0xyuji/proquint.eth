# Design review — evidence, research, and gates

**Status: alpha contract design; pre-audit.** This document separates what is *proven* from what is
*assumed*, lists the research still owed, and prices the one architectural alternative (Registrar
extraction). Companion: [`design.md`](design.md) (what the design is), [`gas.md`](gas.md) (measured
costs), [`stake.md`](stake.md) (stake sidecar).

**Security scope before deployment:** independent review must treat `Config` + `Registry` +
`Registrar` + `ERC721` + `Proquint` as a single, immutable state machine, not separately
upgradeable pieces. Validate paid renewals (including exact whole-year price cliffs, grace,
raw-seconds 12-year cap), transfer-fee expiry changes, re-registration and primary-pointer
clearing, commit transaction guard, refunds/reentrancy, and owner powers. Audit external
resolver/adapter calls and failure modes **as integrations**, not as a way to patch core rules.
Bridge and stake are separate research surfaces; their existence does not establish core safety.
See [`attendance.md`](attendance.md) and [`research/core-footnotes.md`](research/core-footnotes.md).

## 1. What is actually proven (executable evidence)

| Claim | Evidence |
| --- | --- |
| Lifecycle state machine is internally consistent | `test/CoreInvariant.t.sol` — 6 invariants; `runs = 64`, `depth = 40` ⇒ 2,560 handler calls total (not per run), 0 reverts: supply == Σ balances; primaries point at existing tokens; node views via `NodeIndex` == id views; `available == (phase == Free)`; effective expiry 0 iff available; live owner == raw owner iff active |
| Pricing formulas are pure and monotone; renewal path-independence at year boundaries | `test/Registrar.t.sol` fuzz (`priceWei`, `renewPriceWei`) |
| Registration/renewal/burn/premium flows behave as specified incl. consent gate, tombstones, half-open windows | `test/Registration.t.sol`, `test/Lifecycle.t.sol`, `test/Transfer.t.sol`, `test/Views.t.sol`, `test/Registrar.t.sol` |
| Bytes4-only core + ENS adapter: permissionless indexing grants nothing, node reads track live lifecycle, unindexed nodes read zero | `test/NodeIndex.t.sol` — 6 tests; invariant `invariant_nodeIndexConsistent` compares `index.ownerOfNode` with `ownerOfId` |
| Stake sidecar credit, consent, spending and sale guard hold | `test/ReputationStake.t.sol` — 13 tests: credit-owner-only deposit/withdraw + second-funder rejection, staked registration (opt-in + insufficient-credit), permissionless keeper renewal, grace renewal, keeper 1-year limit, auto-pay stops after sale, unregistered ID, full lifecycle, two fuzz tests |
| The sidecar cannot affect core liveness | structural: the core holds no sidecar pointer and calls it never; the sidecar only calls public/permissionless core functions |
| Bridge framing/auth works against real OP Stack transport | `test/fork/BridgeFork.t.sol` |
| Gas costs are as documented | controlled A/B in `specs/gas.md`; fresh `register` max 89,866, 2-cold-slot storage floor ≈ 44.2k |

The test suite (281 unit tests) plus 10 fork tests runs green: **291 tests**.

## 2. What is still an assumption (no evidence yet)

| # | Assumption | Risk if wrong |
| --- | --- | --- |
| A1 | Exponential rent + premium curve produces sane demand/hoarding behaviour | wrong revenue/hoarding economics; no elasticity data |
| A2 | Prepaid credit is a useful reputation signal and users keep topping it up | sidecar stays unused; weight is meaningless |
| A3 | 25 s–25 min commit-reveal window actually prevents front-running | MEV still profitable via other channels |
| A4 | Immutable core and no privileged state import are acceptable for R&D | a rules change requires a new deployment; records do not carry over |
| A5 | Bridge trust anchor (messenger + adapter gate) is acceptable without fraud proofs | L2 mirror can be wrong/halted |
| A6 | Resolver records persisting across re-registration is desired | stale records served to a new owner |
| A7 | `MAX_IDS = 255` + consent gate makes reserve griefing uneconomic | cap exhaustion / spam edges |
| A8 | Depositor-bound credit is the desired entitlement (vs credit riding the name) | buyers feel shortchanged after a sale; no protocol risk |

## 3. Research questions and falsification criteria

| # | Question | Experiment | Falsified if |
| --- | --- | --- | --- |
| Q1 | Does the pricing curve keep names circulating (not hoarded)? | agent-based simulation run: `specs/research/q1-pricing-sim.py` (5yr horizon, 3 seeds) — exponential vs flat rent | long-term holders dominate and secondary market stays thin |
| Q2 | Is the yield-variant stake worth a dependency? | Monte Carlo run: `specs/research/q2-yield-mc.py` (N=200k, 3 principals x 3 horizons, depeg + exploit shocks) | yield clears overhead only at >=0.1 ETH balances while the exploit tail wipes credit |
| Q3 | Is commit-reveal sufficient against reveal-sniping? | mempool simulation with 25 s–25 min window | sniping is profitable at realistic gas |
| Q4 | Does the migration plan actually work? | five-name manual re-registration in `test/Migration.t.sol`; no state import or batch reveals | migration loses state or bricks users |
| Q5 | Are resolver records safe across ownership changes? | adversarial write/overwrite test (done); ENSIP-10 integration still open | stale record served to a new owner in a realistic integration |
| Q6 | Can reserves be griefed within `MAX_IDS`? | unit test proves slots self-heal via permissionless `cleanReserve`; full economic simulation open | cheap permanent cap exhaustion |
| Q7 | Does the L2 mirror stay correct under lifecycle edges? | fork test: lapse → re-register → bridge → relayed frame updates the mirror (done) | mirror diverges from L1 on a supported path |
| Q8 | Does the staked-registration flow work end to end, and what does the sidecar cost? | fork/integration run: commit → `registerWithStake` → keeper `renewWithStake` → sale (auto-pay stops); `forge snapshot` for `deposit`/`registerWithStake`/`renewWithStake`/`withdraw` | any step unreachable, credit stranded, or unused-sidecar deployments change core gas |
| Q9 | Do users keep credit topped up? | indexer sampling of `Deposited`/`StakedRenew` over a pilot | credit distribution collapses; stake pays for a negligible share of renewals |
| Q10 | Is depositor-bound entitlement right, and what does the dapp need? | post-sale user research; indexer query design for `weightOf(id)` | buyers expect credit to follow the token in volume — then revisit A8 |

## 4. Threat model

| Actor | Capability | Current mitigation | Residual |
| --- | --- | --- | --- |
| Squatter | register many names, long terms | exponential rent, twin ×5, `MAX_IDS` | rent is still cheap at 1 szabo/day; Q1 |
| Front-runner | watch mempool for reveals | commit-reveal 25 s–25 min, digest binds deployment+chain+recipient | Q3 |
| Griefer | unsolicited reserve mints / transfers | consent gate on mint-to-other; `cleanReserve`; transfer fee | unsolicited ERC-721 transfers remain (standard); Q6 |
| Owner/admin | repoint `defaultResolver`, withdraw fees | single owner, no timelock, zero-address sentinel | admin compromise; needs governance/timelock decision |
| Sidecar funder | bind or fund someone else's credit bucket | first deposit fixes `creditOwner`; later deposits/withdrawals are credit-owner-only. A squatter can bind an unused bucket but cannot spend it unless they own the name, and it cannot lock or block the name | the name's true owner cannot fund that particular bucket (UX, not protocol loss) |
| Sidecar exploitation | drain credit via auto-pay | `renewWithStake` only draws while the raw core owner matches `creditOwner`; non-owner keepers capped at 1 year; `nonReentrant`; debits before calling the core | only the depositor's own name can spend their credit |
| Bridge messenger | forge/withhold L2 messages | adapter gated to manager; messenger + `l1Sender` checks | messenger trust; A5 |
| Resolver delegate | hijack reads | delegate scoped to setter while setter is current owner; non-zero delegate must have code (EOA rejected); self-delegate rejected; data/logic split | A6 |

## 5. Registrar extraction cost (alternative considered, deferred)

The core is one deployment (`Proquint is Registry, Registrar, ERC721` over shared `Config`). The
Registrar currently touches **7 `Config` storage fields in ~78 word-boundary references**:
`_account` 27, `_token` 24, `commitments` 8, `_resolverOf` 6, `_approvals` 5, `_totalSupply` 4,
`defaultResolver` 4. Extracting it means moving or exposing exactly those.

| Option | Engineering | Gas | Verdict |
| --- | --- | --- | --- |
| **1. Stay monolithic** (chosen) | ~0; no interface, trust boundary, or audit delta | 0 | Matches "no cross-contract calls". Rule changes require a new deployment without state import (§5.1) |
| **2. Delegatecall facet** (replaceable Registrar, one address) | ~1–2 days + 40–60 tests (routing, frozen storage layout, selector clashes, `msg.value`, `receive()`); audit +1 contract | +~2.6k/call delegatecall +~1–2k dispatch ≈ **3–5%** on a 100–200k register | Only if pricing iterates more than once per release; document the layout freeze and upgrade key first |
| **3. Separate Registrar contract** | ~1–2 weeks + test rewrite; ~10 privileged mutators or a purpose-built interface | several external calls ≈ **+30–70k/register**, plus repeated auth | Only if the Registrar is a separate product surface; privileged mutators are the attack surface the monolith avoids |

Recommendation: **Option 1 for v0.1 alpha**, with the written migration policy below. The stake
sidecar never forces a split — it is fully external, so extraction is orthogonal. Archive precedent
supports option 2's *shape* (immutable core + replaceable policy pointer) if it ever becomes
necessary; see §6.

### 5.1 Alpha migration policy (no upgrade path)

1. Deploy the new `Proquint` (+ resolver, + bridge manager). A new `ReputationStake` can be deployed
   against the new core at any time; the old sidecar keeps its ETH and its owners withdraw from it —
   the operator never migrates user credit.
2. **No state-copy API exists.** Existing records, expiry, resolver settings, approvals, and
   `acceptsReserves` cannot be imported. Owners must pay and re-register each name on the new
   deployment; expiry is rounded up to whole years (at most one extra year), and each owner must
   reveal their own primary. An operator may reveal reserves only after owners opt in
   on the **new** core. Every commit and every reveal needs its own transaction; each commitment
   must be revealed between 25 seconds and 25 minutes later. The operator pays each quoted price.
   The five-name `test/Migration.t.sol` rehearses this voluntary flow, **not** preservation of all
   on-chain state or 1k/5k throughput. Contested names have no priority on the new deployment.
3. Old commitments are deployment-bound and cannot be reused; users commit on the new core.
   Old resolver records and sidecar credit are not copied; users must configure the new deployment
   and withdraw credit from the old sidecar themselves.
4. Redeploy `BridgeManager` (its `registry` is immutable) and update the L2 mirror config.
5. Update dapp addresses; verify `ownerOfId`/`phase` on a sample before announcing.

## 6. Prior art — what the archive already tells us

Full notes: [`research/README.md`](../research/README.md). Adopt: immutable core + replaceable policy
pointer (old commitments/registrar funds stranded, no state migration — keep fee custody out of the
replaceable contract); an explicit "policy decides, core enforces invariants" boundary; a
liability-aware treasury bucket (pq4's `reserved = Σ prepaidDays`); pure, separately-tested pricing
(tempo's inlined pricing had zero fuzz tests); commit binding to deployment + chain.

Do not revive: hybrid v1/v2 subregistry ownership (tempo H-1); `defaultSubRegistry = address(this)`;
unsolicited inbox delivery (superseded by the consent gate); broad `noBatching` on
transfers/approvals/resolver writes; single-sig instant `setRegistrar`/`setDefaultResolver`,
unrestricted `withdraw`, or `MAX_YEARS = 50` with unchecked pricing; resolver data+logic in one
upgradeable contract; copying the archived tree (`redesign-2025-12` cannot build — reference only).

Prior art on stake: no archived iteration used staking or slashing. Only prepaid rent and pq4's
`reserved` liability bucket are deposit-like; commit fees are non-refundable and transfer penalties
are time-based. Per-ID prepaid credit is novel in this lineage, so Q8–Q10 carry the evidence burden.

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
2. **No evidence the stake sidecar is used or useful (A2)** — the mechanism is tested, the demand is not; Q8–Q10 decide whether it is a product surface or an experiment, and Q2 whether a yield variant is ever worth the dependency.
3. **Commit-reveal efficacy (Q3) — modeled, not falsified.** `specs/research/q3-mev-sim.py`:
   digests bind the recipient, so a front-run reveal mints to the victim — theft is structurally
   impossible (redirect value 0 at every desirability tier). The only attack, commitment
   consumption, costs the attacker a full reveal-shaped tx (1e-3 ETH @ 10 gwei) to cost the
   victim 1 szabo + a 25s retry; availability is expiry-based so the name is never lost.
   25s min blocks same-tx sniping; max age is economically irrelevant. Remaining: an empirical
   mempool check on a live L2 would only confirm what the digest binding already guarantees.
4. **Migration policy partially rehearsed (Q4)** — `test/Migration.t.sol` reproduces owners, one primary, reserves, balances, approximate expiries and supply for five cooperative names, each with a separate commit and reveal. The old policy's privileged state-copy estimate was impossible: the new core has no import API. Full-scale 1k/5k throughput, contested names, resolver and sidecar configuration remain unproven.
5. **Admin surface** — `setDefaultResolver` / `withdraw` are instant, single-owner. Decide timelock or immutable-bootstrap before audit.
6. **Resolver record lifecycle (A6)** — owner-change tests added (previous owner cannot write, new owner overwrites); external ENSIP-10 integration validation remains (Q5/G4).
7. **Core invariant suite** — multi-actor transfers/primaries and re-registration after burn run in the random walk. Premium reclaim uses separate `premiumCommit` / `premiumReveal` actions; a deterministic test proves a successful aged reveal, but random-walk success is not guaranteed.
8. **Bridge mirror lifecycle (Q7)** — covered by `test_fork_lifecycle_reclaim_mirrorsNewOwner`; burn-without-reclaim still unit-only.
9. **ENS node-write compatibility** — node reads are covered by `NodeIndex` and tested; node **writes** are id-based only (migration note done). No integration that can only call node setters is known.
10. **Sidecar test floor** — credit-owner-only funding, grace renewal and keeper limits are now covered; still missing: fork end-to-end (Q8), reentrancy from a malicious core mock, and a core-gas A/B proving an unused sidecar changes nothing (G6).

## 8. Gates before freezing

- **G1 (research)**: Q1/Q2/Q3 experiments documented with data; design either confirmed or adjusted.
- **G2 (security)**: external audit of core + stake sidecar + bridge; admin-surface decision (timelock vs renounce).
- **G3 (operations)**: migration rehearsal (Q4) and deployment runbook (roles, treasury).
- **G4 (compat)**: resolver record-lifecycle decision (A6) and ENSIP-10 integration check.
- **G5 (evidence)**: extend the core invariant suite to re-registration/premium/multi-actor paths and the bridge lifecycle (Q7); adapter equivalence is covered (`test/NodeIndex.t.sol`, `invariant_nodeIndexConsistent`).
- **G6 (sidecar)**: Q8 end-to-end + gas A/B and the gap-10 tests; adoption data (Q9) before treating the sidecar as a product.

## 9. Non-goals for the alpha

Dapp polish, L2 stake mirroring, premium sharing to the previous owner, protocol-level `autoRenew`,
yield-bearing stake backends (stETH/rETH/Aave — archived), upgradeable registrar (measured in §5,
deferred), financialized stake positions.
