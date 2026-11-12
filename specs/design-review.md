# Design review — research scope, evidence, and gates

**Status: alpha contract design; pre-audit. This document separates what is *proven* from what is
*assumed*, and defines the research needed before the design can be called freeze-ready.**
Companion: [`design.md`](design.md) (what the design is), [`gas.md`](gas.md) (measured costs),
[`stake.md`](stake.md) / [`stake-research.md`](stake-research.md) (stake sidecar).

## 1. What is actually proven (executable evidence)

| Claim | Evidence |
| --- | --- |
| Lifecycle state machine is internally consistent | `test/CoreInvariant.t.sol` — 6 invariants, 64 runs × 2,560 handler calls, 0 reverts: supply == Σ balances; primaries point at existing tokens; node views via `NodeIndex` == id views; `available == (phase == Free)`; effective expiry 0 iff available; live owner == raw owner iff active |
| Pricing formulas are pure and monotone; renewal path-independence at year boundaries | `test/Registrar.t.sol` fuzz (`priceWei`, `renewPriceWei`) |
| Registration/renewal/burn/premium flows behave as specified incl. consent gate, tombstones, half-open windows | `test/Proquint.t.sol`, `test/Registrar.t.sol` |
| Bytes4-only core + ENS adapter: permissionless indexing grants nothing, node reads track live lifecycle, unindexed nodes read zero | `test/NodeIndex.t.sol` — 4 tests; invariant `invariant_nodeIndexConsistent` compares `index.ownerOfNode` with `ownerOfId` |
| Stake sidecar credit, consent, spending and sale guard hold | `test/ReputationStake.t.sol` — 8 tests: depositor-bound deposit/withdraw, staked registration (opt-in + insufficient-credit cases), permissionless keeper renewal, auto-pay stops after sale, unregistered ID, fuzz round-trip |
| The sidecar cannot affect core liveness | structural: the core holds no sidecar pointer and calls it never; the sidecar only calls public/permissionless core functions |
| Bridge framing/auth works against real OP Stack transport | `test/fork/BridgeFork.t.sol` |
| Gas costs are as documented | controlled A/B in `specs/gas.md` |

The core suite (244 unit tests) plus 9 fork tests run green: **253 tests**.

## 2. What is still an assumption (no evidence yet)

| # | Assumption | Risk if wrong |
| --- | --- | --- |
| A1 | Exponential rent + premium curve produces sane demand/hoarding behaviour | wrong revenue/hoarding economics; no elasticity data |
| A2 | Prepaid credit is a useful reputation signal and users keep topping it up | sidecar stays unused; weight is meaningless |
| A3 | 25 s–25 min commit-reveal window actually prevents front-running | MEV still profitable via other channels |
| A4 | Never upgrading is acceptable for v0.1; migration is a redeploy + record copy | painful migrations, stranded commitments |
| A5 | Bridge trust anchor (messenger + adapter gate) is acceptable without fraud proofs | L2 mirror can be wrong/halted |
| A6 | Resolver records persisting across re-registration is desired | stale records served to a new owner |
| A7 | `MAX_IDS = 255` + consent gate makes reserve griefing uneconomic | cap exhaustion / spam edges |
| A8 | Depositor-bound credit is the desired entitlement (vs credit riding the name) | buyers feel shortchanged after a sale; no protocol risk |

## 3. Research questions and falsification criteria

| # | Question | Experiment | Falsified if |
| --- | --- | --- | --- |
| Q1 | Does the pricing curve keep names circulating (not hoarded)? | agent-based simulation: rent curve, premium decay, renewal discount, transfer fee; measure Gini/hoarding vs flat rent | long-term holders dominate and secondary market stays thin |
| Q2 | Is a yield-bearing stake variant ever justified (stETH/rETH/Aave)? | Monte Carlo over stETH APY + slashing scenarios, 1–10 y, compared with plain-ETH prepaid credit; track depletion vs top-ups | yield never covers median rent, or exit/slippage cost exceeds it — then the ETH sidecar stays the only version |
| Q3 | Is commit-reveal sufficient against reveal-sniping? | mempool simulation with 25 s–25 min window; measure profitable sniping | sniping is profitable at realistic gas |
| Q4 | Is no-upgrade acceptable? | migration rehearsal over 1k/5k names; measure cost/disruption | migration cost/loss exceeds benefit of shipping |
| Q5 | Are resolver records safe across ownership changes? | adversarial read tests + ENSIP-10 integrations | stale record served to a new owner in a realistic integration |
| Q6 | Can reserves be griefed within `MAX_IDS`? | adversarial simulation of unsolicited transfers + `cleanReserve` | cheap permanent cap exhaustion |
| Q7 | Does the L2 mirror stay correct under lifecycle edges? | fork tests for lapse/reclaim/burn while relaying | mirror diverges from L1 on a supported path |

## 4. Threat model

| Actor | Capability | Current mitigation | Residual |
| --- | --- | --- | --- |
| Squatter | register many names, long terms | exponential rent, twin ×5, `MAX_IDS` | rent is still cheap at 1 szabo/day; Q1 |
| Front-runner | watch mempool for reveals | commit-reveal 25 s–25 min, digest binds deployment+chain+recipient | Q3 |
| Griefer | unsolicited reserve mints / transfers | consent gate on mint-to-other; `cleanReserve`; transfer fee | unsolicited ERC-721 transfers remain (standard); Q6 |
| Owner/admin | repoint `defaultResolver`, withdraw fees | single owner, no timelock, zero-address sentinel | admin compromise; needs governance/timelock decision |
| Sidecar funder | top up someone else's credit | credit is depositor-bound: only the first depositor can spend/withdraw; funding cannot lock or block a name | funder can lose ETH to an ID they do not control (documented UX) |
| Sidecar exploitation | drain credit via auto-pay | `renewWithStake` only draws while `ownerOfId == creditOwner`; `nonReentrant`; debits before calling the core | only the depositor's own name can spend their credit |
| Bridge messenger | forge/withhold L2 messages | adapter gated to manager; messenger + `l1Sender` checks | messenger trust; A5 |
| Resolver delegate | hijack reads | delegate scoped to setter while setter is current owner; data/logic split | A6 |

## 5. Design gaps, ranked (what a reviewer should push on)

1. **No pricing/demand research (Q1)** — the curve is a design choice, not an evidenced one. Blocking for "research phase", not for alpha.
2. **No evidence the stake sidecar is used or useful (A2)** — the mechanism is tested, the demand is not; Q2 decides whether a yield variant is ever worth the dependency.
3. **Commit-reveal efficacy unmeasured (Q3)** — the window is a guess.
4. **Migration policy untested (Q4)** — `stake-research.md` §A.4b is a plan, not a rehearsal.
5. **Admin surface** — `setDefaultResolver` / `withdraw` are instant, single-owner. Decide timelock or immutable-bootstrap before audit.
6. **Resolver record lifecycle (A6)** — deliberate persistence is documented but not justified against ENS expectations.
7. **Core invariant suite covers one deployment shape** — missing: re-registration after burn + premium-reclaim scenarios in the random walk (covered by unit tests, not fuzz), multi-actor transfers, tombstone interactions.
8. **Bridge mirror lifecycle (Q7)** — no fork test for lapse/reclaim/burn while relaying.
9. **ENS node-write compatibility** — node reads are covered by `NodeIndex` and tested; node
   **writes** are id-based only, so an integration that can only call node setters would need a
   delegated-auth adapter path (re-couples the core). No such integration is currently known.

## 6. Gates before freezing

- **G1 (research)**: Q1/Q2/Q3 experiments documented with data; design either confirmed or adjusted.
- **G2 (security)**: external audit of core + stake sidecar + bridge; admin-surface decision (timelock vs renounce).
- **G3 (operations)**: migration rehearsal (Q4) and deployment runbook (roles, treasury).
- **G4 (compat)**: resolver record-lifecycle decision (A6) and ENSIP-10 integration check.
- **G5 (evidence)**: extend the core invariant suite to re-registration/premium/multi-actor paths and the bridge lifecycle (Q7); adapter equivalence is covered (`test/NodeIndex.t.sol`, `invariant_nodeIndexConsistent`).

## 7. Non-goals for the alpha

Dapp polish, L2 stake mirroring, premium sharing to the previous owner, protocol-level `autoRenew`,
yield-bearing stake backends (stETH/rETH/Aave — archived option), upgradeable registrar (measured but
deferred), financialized stake positions.
