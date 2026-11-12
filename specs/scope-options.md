# Scope options — minimal core vs external stake vs heavier

**Status: research / decision document.** The core is fixed and inlined; this compares what to
ship and what to cut, with measured costs. Design map: [`design.md`](design.md); research gates:
[`design-review.md`](design-review.md); gas: [`gas.md`](gas.md).

## 1. The three scope tiers

| | **A — Minimal core** | **B — Core + external stake wrapper** | **C — Heavy add-ons** |
| --- | --- | --- | --- |
| Contents | names/ownership, lifecycle, pricing, commit-reveal, renew, burns, resolver pointers, bridge | A + optional `StakeVault` behind `Config.stakeVault` (deposit → self-paying renewals, weight/reputation) | B + premium sharing, `autoRenew`, rETH/Aave backends, L2 stake mirror, financialized positions |
| Enforced coupling | none | 5 hook sites in Registrar (`claim` ×4 paths, `payRenewal` in renew), all `try/catch` | more core knowledge of yield/backends |
| Disabled-feature cost | 0 | ~2.1k SLOAD on reclaim/burn and on owner renewals (fresh mints: 0); module bytecode in the add-on only | grows with each backend |
| Attack surface | core + bridge | core + bridge + Lido assumptions (pause, rate, queue) + module `pendingPayee` state machine | + oracle/backend/strategy surface |
| Gas evidence | `register` 113,156; `renew` ~30.7k; `transferFrom` ~34.3k | `deposit` 172.7k (Lido `submit` dominates), `payRenewal` ~71.5k, `claim` ~72.6k | untested |
| Ops | deploy core (+bridge) | + deploy/whitelist vault, treasury, rotation policy | + backend whitelists, keepers, monitoring |

Verdict: **A is the product; B is an optional module, not part of the core claim; C is out of
scope for v1** (every C item is either unevidenced or measured as complexity without a buyer).

## 2. If B is kept, where should the stake live? (four placements)

| Placement | Core hooks | Entitlement | Cost when disabled | Verdict |
| --- | --- | --- | --- | --- |
| **P1 — attached (current)** | `claim` on 3 register reclaims + `rejectReserve` + `cleanReserve`; `payRenewal` in `renew` | follows the name (stake rides transfers); `pendingPayee` pins a failed release | ~5 × 2.1k SLOADs on reclaim/burn paths, 2.1k on owner renew; 0 on mints | correct, but the most coupled |
| **P2 — one hook (renew only)** | `payRenewal` in `renew` only; module is a depositor-sticky credit (`stakeOwner[id]` frozen at deposit, stake does **not** ride transfers) | depositor keeps the credit regardless of sale; reclaim/burn never need to settle | ~2.1k on owner renew only | **simplest correct option** if "stake per ID = credit held by the depositor" is acceptable |
| **P3 — fully external (ETH conversion)** | none | wrapper must convert stETH → ETH to call `renew{value}` | 0 | rejected: Lido withdrawal is queued (async), DEX swap adds slippage/oracle/venue risk — more parts than P1 |
| **P4 — plain ETH credit, fully external** | **none** — `renew` is permissionless, so the wrapper calls `proquint.renew{value: price}(input)` itself | prepaid ETH balance per ID in the wrapper; the wrapper checks `ownerOfId(id) == depositor` before paying | **0** (no `stakeVault` slot, no hook, no SLOAD) | **best simple self-paying option**: no Lido, no shares/rounding, no core coupling, no yield |

Measured context: Lido `submit` alone is ~90k of the 172.7k `deposit`; the yield-stake module's own
logic is a small fraction. Plain-ETH credit would remove that external dependency at the cost of
yield (an economic, not correctness, trade).

## 2b. Where the node index and reputation live

See [`core-boundary.md`](core-boundary.md): drop `_idsByNode`/node APIs from the core (bytes4
land), move ENS node lookups to a permissionless `NodeIndex` adapter, and run reputation/auto-pay
as an external `Credit` sidecar calling the permissionless `renew`. This removes the last two core
couplings and makes `register` ~91k.

## 3. Recommendation

1. **Ship A.** The core's value (names, pricing, lifecycle, bridge) does not require any stake code.
2. **Keep B out of the core claim.** It is optional, opt-in, and fully `try/catch`-contained today.
3. **If self-payment is wanted in v0.1**, prefer **P4 (plain ETH credit, fully external)**: the
   wrapper holds ETH per ID and calls the already-permissionless `renew{value: price}`. This
   removes *all* core hooks (`Config.stakeVault`, the 5 claim/draw sites, the stored slot) and the
   Lido dependency; it costs yield but not correctness. P2 is the fallback if the credit must be
   settled by the core. Choose between P4 and the current yield stake with Q2 research (does yield
   actually cover rent under realistic rate paths?).
4. **Do not adopt C** until Q1–Q3 produce evidence; none of it has a measured user.

## 4. What to remove from the current scope

- Inbox / reserve delivery machinery — already gone; keep it gone.
- `autoRenew` — dropped for v1 (a keeper can call the permissionless `renew`).
- Premium sharing to the previous owner — deferred (needs a split policy and a payout path).
- rETH / Aave backends, L2 stake mirroring, financialized stake positions — deferred/rejected.
- Upgradeable registrar — measured but deferred; alpha = redeploy + record copy.
- Batched `register` reveals — proposal only, needs a security review.
- **Core stake hooks** — if P4 wins, delete `Config.stakeVault`, `setStakeVault`, the 5 claim/draw
  sites and the storage slot: the core returns to zero add-on coupling (~2.1k cheaper on
  reclaim/burn/owner-renew and a smaller ABI). Keep the stETH module as an experimental external
  wrapper only.

## 5. What to add (evidence-gated, cheap)

- **Admin surface decision** — timelock or renounce for `setDefaultResolver` / `setStakeVault` /
  `withdraw`; currently instant single-owner.
- **Bridge lifecycle fork test** — lapse/reclaim/burn while relaying (Q7).
- **Resolver record policy** — clear or persist across re-registration (explicit decision).
- **Core invariant extension** — re-registration/premium/multi-actor paths in the random walk.
- **Research data** — Q1 pricing simulation, Q2 stake longevity, Q3 commit-reveal MEV (the real
  blockers before "research phase" is complete).

## 6. Decision table

| Decision | Choice | Gate |
| --- | --- | --- |
| Core scope | A (minimal) | none — ship |
| Stake inclusion | optional B; P4/P2 preferred over P1 if kept | Q2 evidence |
| Heavy add-ons | out | evidence + a user for each |
| Admin model | timelock or renounce | G2 (security) |
| Migration | redeploy + record copy | Q4 rehearsal |
