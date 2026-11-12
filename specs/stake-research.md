# Stake module — Registrar extraction cost + research/test backlog

**Status: v0.1 alpha design.** Companion to [`stake.md`](stake.md). Two parts: (A) what it costs to
make the Registrar replaceable, (B) the research and test scope needed to gather data before code.

---

## A. Cost of breaking the Registrar out

### A.0 The coupling, measured

Today `Proquint is Registry, Registrar, ERC721`, one immutable deployment over `Config` storage.
Registrar references **10 shared state variables, 75 times**:

| State | Registrar refs | Registry | ERC721 |
| --- | --- | --- | --- |
| `_primary` | 16 | 3 | 1 |
| `_expiryOf` | 15 | 6 | 3 |
| `_balanceOf` | 11 | — | 4 |
| `_ownerOf` | 11 | 4 | 5 |
| `_resolverOf` | 6 | 2 | 1 |
| `_approvals` | 5 | — | 5 |
| `_idsByNode` | 4 | 3 | — |
| `_totalSupply` | 4 | — | 1 |
| `_acceptsReserves` | 2 | 2 | — |
| `_owner` (admin) | 1 | — | — |
| **total** | **75** | **20** | **20** |

All ten must move or be exposed — that is the whole cost. (Counts are word-boundary occurrences
in each file; column sums equal the totals.)

### A.1 Option 1 — stay monolithic (recommended for alpha)

- **Engineering: ~0.** No new interface, no trust boundary, no audit delta. Matches the repo's
  deliberate "no cross-contract calls between components" property.
- **Cost of change instead of upgrade:** a pricing change = deploy a new `Proquint` + migrate name
  records (`id → owner, expiry, resolver, primary`, plus `_acceptsReserves`). For alpha-scale
  supply (say ≤5k names) that is ~5k × ~20–25k gas ≈ 0.1–0.13 B gas, batchable across txs;
  commitments are ephemeral (drop them). Dapp/config/README address updates; resolver and bridge
  are separate and unchanged (bridge `registry` is immutable — redeploy the manager too).
- **Honest limitation:** no way to ship a pricing/module change without a migration; every
  migration is an event users must follow. Acceptable *because it is v0.1 alpha*.

### A.2 Option 2 — Registrar as a delegatecall facet (if updateability is a hard requirement)

Keep one address and shared storage; `Proquint` gains a fallback that routes Registrar selectors to
a replaceable implementation.

- **Engineering:** ~1–2 days refactor + ~40–60 new tests (routing, storage-layout freeze, selector
  clashes, `msg.value`, `receive()` fallback interaction) + audit scope +1 contract.
- **Gas:** +~2.6k/call (delegatecall) + ~1–2k dispatch; on a ~100–200k register that is **~3–5%**.
- **Risks:** storage layout becomes a frozen ABI (any reorder is a latent bug), selector collisions,
  one upgrade key controls pricing (governance/trust trade-off), fallback complicates `receive()`.
- **Verdict:** only if post-launch pricing iteration is expected; document the layout freeze and
  the upgrade key first.

### A.3 Option 3 — clean separate Registrar contract (most flexible, most cost)

`Proquint` exposes a `registrar` role with ~10 privileged mutators (`mint`, `reclaim`, `setExpiry`,
`setPrimary`, `adjustBalance`, …) or a narrower purpose-built interface; Registrar becomes a normal
contract calling it.

- **Engineering:** ~1–2 weeks + a substantial test rewrite; interface, auth and event surface grow
  materially.
- **Gas:** each registration/renewal becomes several external calls (~2.6k+ each) — rough
  **+30–70k gas per register**, plus repeated auth checks.
- **Risk:** privileged mutators are exactly the attack surface AGENTS.md's monolithic design
  avoids; the Registrar becomes a permanent trusted caller.
- **Verdict:** only if pricing must be a separate, frequently-replaced product surface.

### A.4 Recommendation

For v0.1 alpha: **Option 1** (stay monolithic), with a written migration policy. Adopt Option 2
only if pricing changes are expected more than once per release cycle; avoid Option 3 unless the
Registrar genuinely becomes a product boundary. The stake module already respects this: it is an
*external helper* the Registrar calls, so it never forces a Registrar split.

---

## B. Research scope — data to gather

| # | Question | Method | Data / acceptance |
| --- | --- | --- | --- |
| R1 | Does stETH behave as spec'd (`submit` returns shares, rounding, rate limit, pause)? | fork tests against mainnet Lido, 30-day window | returned shares == `getSharesByPooledEth` within rounding; rate-limit revert reproduced; `transferSharesFrom` fallback works |
| R2 | What does staking cost in gas vs the current flow? | `forge snapshot` on fork: register, renew, stake, withdraw, claim | **measured** (unit, median): `deposit` 172.7k (Lido `submit` dominates), `withdraw` 78.1k, `claim` 72.6k, `payRenewal` 71.5k, `valueOf` 10.2k; register unchanged when unused (hook only inside `prev_ != 0`) |
| R3 | Is `stETH` yield stable enough for "self-paying"? | sample `pooledEthByShares` over 30/90/180 days | distribution of annualized yield; share of time coverage ≥ 1 year per 0.02 ETH |
| R4 | Lido risk bounds (slash, sanity caps, bunker frequency) | Lido docs + on-chain reports | documented bound (5%/day), historical rebase series |
| R5 | Treasury parking viability | Aave v3 `aWETH` supply/withdraw on fork at varying liquidity | withdraw latency/revert rate; decision: park or hold stETH |
| R6 | rETH exit viability | `getTotalCollateral` series + burn simulations | % of time burn would revert; confirms deferral |
| R7 | Migration rehearsal (if a redeploy is ever needed) | script a record-copy migration over synthetic 1k/5k names | gas per name, batch size, total cost |
| R8 | Dapp needs for `weight(id)` | indexer query design | reads per page; shares view vs per-ID balance |

## A.4b Alpha migration policy (Option 1)

If a repricing or module change requires a redeploy (v0.1 alpha: yes, no upgrade path):

1. Deploy the new `Proquint` (+ resolver) and, if stake is enabled, a new `StakeVault` bound to
   the new Proquint. The old vault keeps its stETH; old positions are withdrawn/claimed from the
   old vault by their owners — the operator never migrates user stake.
2. Batch-copy name records: `id → owner, expiry, resolver` for every live/lapsed record, plus
   `_acceptsReserves` and `_primary` per owner (~20–25k gas/name; batch ~100/tx).
3. Drop commitments (ephemeral, 25 min TTL); users re-commit.
4. Redeploy `BridgeManager` (its `registry` is immutable) and update the L2 mirror config.
5. Update dapp addresses; verify `ownerOfNode`/`phase` on a sample before announcing.

## A.5 What the archive already tells us (tempo / redesign-2025-12 / pq4 / origin-2023)

Full notes: `research/README.md` and (for the module boundaries) the archived specs. Extract:

**Adopt**
1. **Immutable core + replaceable policy pointer** — `redesign-2025-12` kept token state in
   `Proquint` and swapped the `Registrar` by pointer (`updateRegistrar` + `deactivate`), which is
   the cleanest "updatable registrar" without proxy storage. Costs observed: old commitments
   stranded, old-registrar funds stranded, no state migration needed (state lives in core). If we
   ever extract, this is the pattern; keep fee/stake custody out of the replaceable contract.
2. **Explicit authority boundary** — tempo: "Registrar decides commercial policy; Core enforces
   lifecycle invariants; Registry is a storage backend and must not absorb policy." Matches the
   helper boundary in `stake.md`.
3. **Liability-aware treasury** — pq4 tracked `reserved = sum(prepaidDays) × 1 szabo` and let the
   owner withdraw only `1% of (balance − reserved)`. Directly reusable if stake ever holds
   obligations the protocol owes back.
4. **Pure, separately-testable pricing** — tempo inlined pricing and had zero pricing fuzz tests,
   which the audit flagged. Current `priceWei`/`renewPriceWei` are pure and fuzzed; keep it.
5. **Commit binding** — keep `makeCommitment`'s `(address(this), chainid)` binding if any
   registrar swap is ever added.

**Do not revive**
1. Hybrid v1/v2 subregistry ownership (tempo H-1) — no subregistry in the current stack; don't
   reintroduce.
2. `defaultSubRegistry = address(this)` self-delegation — caused recursion guards and ambiguity.
3. Unsolicited inbox delivery / "anyone" force-accept — superseded by the consent gate; the inbox
   system is gone (see `stake.md` §7 modularity).
4. Broad `noBatching` on transfers/approvals/resolver writes — kept narrow (commit/register only).
5. Single-sig instant `setRegistrar`/`setDefaultResolver`, unrestricted token `withdraw`, and
   `MAX_YEARS = 50` with unchecked exponential pricing — all rejected for concrete reasons.
6. Resolver data+logic in one upgradeable contract — current `Resolver` already keeps them apart.
7. Copying the archived tree: `redesign-2025-12` cannot build (stale import paths, no concrete
   `Registry`, `MIN_COMMITMENT_AGE = 5s` vs 5 min NatSpec). Reference only.

**Pricing/stake prior art:** no archived iteration used staking or slashing. The only
deposit-like ideas are prepaid rent and pq4's `reserved` liability bucket; commit fees are
non-refundable and transfer penalties are time-based. The optional-stake design is novel in this
lineage.

## C. Test scope (before any code is merged)

**Unit (stake helper, no core):**
- deposit/withdraw round-trip incl. shares↔ETH rounding, zero/1-wei amounts
- `submit` revert → `transferSharesFrom` fallback path
- claim after: lapse, `cleanReserve` burn, `rejectReserve`
- last-owner release before every reclaim path; newcomer never inherits
- `stakeVault == 0` disabled path (all calls revert/no-op cleanly)

**Invariant/fuzz:**
- `valueOf` monotone in shares; helper stETH balance ≥ sum of per-ID values
- draw ≤ quoted price; nothing swept implicitly
- `renew`/`register*` never revert because of the helper (helpers mocked to revert)
- no register path completes with a funded, unclaimed ID
- withdrawal never changes expiry/ownership

**Fork/integration:**
- mainnet-fork: register with stake → renew draws → shortfall paid (the grace path is covered by
  the existing suite; `autoRenew` is out of scope for v1)
- Lido pause/bunker: withdrawals blocked, renewals still work
- resolver + bridge unaffected with module enabled

**Gas snapshots:** current suite vs with-module-enabled; assert "disabled = byte-identical".

## D. To-do (ordered; each item closes with data + tests)

1. Decide Option 1 vs 2 for Registrar (A.4) — **do not start module code before this**.
2. Freeze `IStakeVault` (`deposit`/`depositStEth`/`withdraw`/`payRenewal`/`valueOf`/`entitledOf`/`claim`/`proquint`/`totalSharesHeld`) in `specs/stake.md`.
3. Build helper against R1/R2 findings; run the unit + invariant suites.
4. Add `Config.stakeVault` + hooks; prove the deletion test and gas delta (R2).
5. Fork test + R3/R5 data capture; then confirm treasury destination (stETH, no swap) and the
   `renew` mutable-vs-immutable `stakeVault` choice.
6. Document the migration policy for alpha (record copy + commitment drop + bridge redeploy).
