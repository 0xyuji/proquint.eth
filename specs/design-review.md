# Design review — research scope, evidence, and gates

**Status: alpha contract design; pre-audit. This document separates what is *proven* from what is
*assumed*, and defines the research needed before the design can be called freeze-ready.**
Companion: [`design.md`](design.md) (what the design is), [`gas.md`](gas.md) (measured costs),
[`stake.md`](stake.md) / [`stake-research.md`](stake-research.md) (stake module).

## 1. What is actually proven (executable evidence)

| Claim | Evidence |
| --- | --- |
| Lifecycle state machine is internally consistent | `test/CoreInvariant.t.sol` — 6 invariants, 64 runs × 2,560 handler calls, 0 reverts: supply == Σ balances; primaries point at existing tokens; node index == id views; `available == (phase == Free)`; effective expiry 0 iff available; live owner == raw owner iff active |
| Pricing formulas are pure and monotone; renewal path-independence at year boundaries | `test/Registrar.t.sol` fuzz (`priceWei`, `renewPriceWei`) |
| Registration/renewal/burn/premium flows behave as specified incl. consent gate, tombstones, half-open windows | `test/Proquint.t.sol`, `test/Registrar.t.sol` |
| Staking accounting and entitlement are conserved | `test/StakeInvariant.t.sol` — share conservation, vault backing, entitlement; `test/StakeEdges.t.sol` boundary maths |
| stETH integration assumptions hold on mainnet (shares, rate, full-exit rounding) | `test/fork/StakeFork.t.sol` (real Lido) |
| Bridge framing/auth works against real OP Stack transport | `test/fork/BridgeFork.t.sol` |
| Gas costs are as documented | controlled A/B in `specs/gas.md` |

## 2. What is still an assumption (no evidence yet)

| # | Assumption | Risk if wrong |
| --- | --- | --- |
| A1 | Exponential rent + premium curve produces sane demand/hoarding behaviour | wrong revenue/hoarding economics; no elasticity data |
| A2 | `0.02 ETH`-scale stakes self-fund renewals under realistic rate paths | depletion faster than modelled if APY < ~1.8% or slashing |
| A3 | 25 s–25 min commit-reveal window actually prevents front-running | MEV still profitable via other channels |
| A4 | Never upgrading is acceptable for v0.1; migration is a redeploy + record copy | painful migrations, stranded commitments |
| A5 | Bridge trust anchor (messenger + adapter gate) is acceptable without fraud proofs | L2 mirror can be wrong/halted |
| A6 | Resolver records persisting across re-registration is desired | stale records served to a new owner |
| A7 | `MAX_IDS = 255` + consent gate makes reserve griefing uneconomic | cap exhaustion / spam edges |
| A8 | Lido pause/bunker behaviour is tolerable (pull claims, token-denominated allowances) | delayed exits, failed top-ups |

## 3. Research questions and falsification criteria

| # | Question | Experiment | Falsified if |
| --- | --- | --- | --- |
| Q1 | Does the pricing curve keep names circulating (not hoarded)? | agent-based simulation: rent curve, premium decay, renewal discount, transfer fee; measure Gini/hoarding vs flat rent | long-term holders dominate and secondary market stays thin |
| Q2 | Does staking actually self-fund under rate paths? | Monte Carlo over stETH APY + slashing scenarios, 1–10 y; track depletion vs `MIN` top-ups | median position depletes under realistic APY |
| Q3 | Is commit-reveal sufficient against reveal-sniping? | mempool simulation with 25 s–25 min window; measure profitable sniping | sniping is profitable at realistic gas |
| Q4 | Is no-upgrade acceptable? | migration rehearsal over 1k/5k names; measure cost/disruption | migration cost/loss exceeds benefit of shipping |
| Q5 | Are resolver records safe across ownership changes? | adversarial read tests + ENSIP-10 integrations | stale record served to a new owner in a realistic integration |
| Q6 | Can reserves be griefed within `MAX_IDS`? | adversarial simulation of unsolicited transfers + `cleanReserve` | cheap permanent cap exhaustion |
| Q7 | Does the L2 mirror stay correct under lifecycle edges? | fork tests for lapse/reclaim/burn while relaying | mirror diverges from L1 on a supported path |

## 4. Threat model

| Actor | Capability | Current mitigation | Residual |
| --- | --- | --- | --- |
| Squatter | register many names, long terms | exponential rent, twin ×5, `MAX_IDS`, optional stake cost | rent is still cheap at 1 szabo/day; Q1 |
| Front-runner | watch mempool for reveals | commit-reveal 25 s–25 min, digest binds deployment+chain+recipient | Q3 |
| Griefer | unsolicited reserve mints / transfers | consent gate on mint-to-other; `cleanReserve`; transfer fee | unsolicited ERC-721 transfers remain (standard); Q6 |
| Owner/admin | repoint `defaultResolver`, `stakeVault`, withdraw fees | single owner, no timelock, zero-address sentinel | admin compromise; needs governance/timelock decision |
| Malicious stake module | revert/steal on hooks | opt-in pointer, all hooks try/catch, rotation guard, core storage untouched | admin misconfiguration; no module audit yet |
| Lido failure | pause, slashing, negative rebase | no swaps, pull claims, principal can deplete; liveness never yield-dependent | A2/A8 |
| Bridge messenger | forge/withhold L2 messages | adapter gated to manager; messenger + `l1Sender` checks | messenger trust; A5 |
| Resolver delegate | hijack reads | delegate scoped to setter while setter is current owner; data/logic split | A6 |

## 5. Design gaps, ranked (what a reviewer should push on)

1. **No pricing/demand research (Q1)** — the curve is a design choice, not an evidenced one. Blocking for "research phase", not for alpha.
2. **No stake-longevity simulation (Q2)** — break-even maths exists; multi-year rate paths and slashing are untested.
3. **Commit-reveal efficacy unmeasured (Q3)** — the window is a guess.
4. **Migration policy untested (Q4)** — `stake-research.md` §A.4b is a plan, not a rehearsal.
5. **Admin surface** — `setDefaultResolver` / `setStakeVault` / `withdraw` are instant, single-owner. Decide timelock or immutable-bootstrap before audit.
6. **Resolver record lifecycle (A6)** — deliberate persistence is documented but not justified against ENS expectations.
7. **Core invariant suite covers one deployment shape** — missing: re-registration after burn + premium-reclaim scenarios in the random walk (covered by unit tests, not fuzz), multi-actor transfers, tombstone interactions.
8. **Bridge mirror lifecycle (Q7)** — no fork test for lapse/reclaim/burn while relaying.

## 6. Gates before freezing

- **G1 (research)**: Q1/Q2/Q3 experiments documented with data; design either confirmed or adjusted.
- **G2 (security)**: external audit of core + stake module + bridge; admin-surface decision (timelock vs renounce).
- **G3 (operations)**: migration rehearsal (Q4) and deployment runbook (roles, vault wiring, treasury).
- **G4 (compat)**: resolver record-lifecycle decision (A6) and ENSIP-10 integration check.
- **G5 (evidence)**: extend the core invariant suite to re-registration/premium/multi-actor paths and the bridge lifecycle (Q7).

## 7. Non-goals for the alpha

Dapp polish, L2 stake mirroring, premium sharing to the previous owner, `autoRenew`, rETH/Aave
backends, upgradeable registrar (measured but deferred), financialized stake positions.
