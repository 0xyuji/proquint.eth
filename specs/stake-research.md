# ReputationStake — Registrar extraction cost + research backlog

**Status: v0.1 alpha.** Companion to [`stake.md`](stake.md). Part A is the standing analysis of what
it would cost to make the Registrar replaceable; Part B is the research and test backlog. The stETH
yield-stake design that once filled this file is **archived** — see §E for what it left behind.

---

## A. Cost of breaking the Registrar out

### A.0 The coupling, measured

**Historical snapshot** (pre-inline, pre-bytes4): `Proquint is Registry, Registrar, ERC721` over one
immutable `Config`. `_idsByNode` has since been removed from the core (see `core-boundary.md`);
the coupling argument stands, only the counts shrank. Registrar references the remaining shared
state variables 71 times:

| State | Registrar refs | Registry | ERC721 |
| --- | --- | --- | --- |
| `_primary` | 16 | 3 | 1 |
| `_expiryOf` | 15 | 6 | 3 |
| `_balanceOf` | 11 | — | 4 |
| `_ownerOf` | 11 | 4 | 5 |
| `_resolverOf` | 6 | 2 | 1 |
| `_approvals` | 5 | — | 5 |
| `_totalSupply` | 4 | — | 1 |
| `_acceptsReserves` | 2 | 2 | — |
| `_owner` (admin) | 1 | — | — |
| **total** | **71** | **17** | **20** |

All ten must move or be exposed — that is the whole cost. (Counts are word-boundary occurrences in
each file; column sums equal the totals.)

### A.1 Option 1 — stay monolithic (chosen for alpha)

- **Engineering: ~0.** No new interface, no trust boundary, no audit delta. Matches the repo's
  deliberate "no cross-contract calls between components" property.
- **Cost of change instead of upgrade:** a pricing change = deploy a new `Proquint` + migrate name
  records (`id → owner, expiry, resolver, primary`, plus `_acceptsReserves`). For alpha-scale
  supply (say ≤5k names) that is ~5k × ~20–25k gas ≈ 0.1–0.13 B gas, batchable across txs;
  commitments are ephemeral (drop them). Dapp/config/README address updates; resolver and bridge
  are separate and unchanged (bridge `registry` is immutable — redeploy the manager too).
- **Honest limitation:** no way to ship a pricing change without a migration; every migration is an
  event users must follow. Acceptable *because it is v0.1 alpha*.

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
Registrar genuinely becomes a product boundary. The stake sidecar never forces a Registrar split: it
is a fully external contract, so extraction remains orthogonal.

---

## B. Research scope — data to gather

The stake questions are now about plain-ETH credit, not Lido mechanics. The yield-variant questions
are kept but demoted to a single "should we ever build it" gate.

| # | Question | Method | Data / acceptance |
| --- | --- | --- | --- |
| R1 | Does the staked-registration flow work end to end on a live chain? | fork/integration run: commit → `registerWithStake` → `renewWithStake` by a keeper → sale → auto-pay stops | all five steps reproduced; no credit stranded |
| R2 | What does the sidecar cost? | `forge snapshot` per entry point (unit) | measured `deposit`, `registerWithStake`, `renewWithStake`, `withdraw`; core gas unchanged when the sidecar is unused |
| R3 | Do users keep credit topped up? | indexer sampling of `Deposited`/`StakedRenew` over a pilot period | distribution of credit vs price; share of renewals paid by stake |
| R4 | Is depositor-bound entitlement the right product choice? | user research: behaviour after a name sale | fraction of buyers who expected credit to follow the name — informs A8 |
| R5 | Would a yield variant ever pay for itself? | APY Monte Carlo + exit-cost model, compared with plain ETH | yield net of exit/slippage covers median rent, else stay plain ETH |
| R6 | Migration rehearsal (if a redeploy is ever needed) | script a record-copy migration over synthetic 1k/5k names | gas per name, batch size, total cost |
| R7 | Dapp needs for `weightOf(id)` | indexer query design | reads per page; event-derived vs per-ID storage |

## A.4b Alpha migration policy (Option 1)

If a repricing or module change requires a redeploy (v0.1 alpha: yes, no upgrade path):

1. Deploy the new `Proquint` (+ resolver, + bridge manager). A new `ReputationStake` can be deployed
   against the new core at any time; the old sidecar keeps its ETH and its owners withdraw from it —
   the operator never migrates user credit.
2. Batch-copy name records: `id → owner, expiry, resolver` for every live/lapsed record, plus
   `_acceptsReserves` and `_primary` per owner (~20–25k gas/name; batch ~100/tx).
3. Drop commitments (ephemeral, 25 min TTL); users re-commit.
4. Redeploy `BridgeManager` (its `registry` is immutable) and update the L2 mirror config.
5. Update dapp addresses; verify `ownerOfId`/`phase` on a sample before announcing.

## A.5 What the archive already tells us (tempo / redesign-2025-12 / pq4 / origin-2023)

Full notes: `research/README.md` and (for the module boundaries) the archived specs. Extract:

**Adopt**
1. **Immutable core + replaceable policy pointer** — `redesign-2025-12` kept token state in
   `Proquint` and swapped the `Registrar` by pointer (`updateRegistrar` + `deactivate`), which is
   the cleanest "updatable registrar" without proxy storage. Costs observed: old commitments
   stranded, old-registrar funds stranded, no state migration needed (state lives in core). If we
   ever extract, this is the pattern; keep fee custody out of the replaceable contract.
2. **Explicit authority boundary** — tempo: "Registrar decides commercial policy; Core enforces
   lifecycle invariants; Registry is a storage backend and must not absorb policy." Matches the
   sidecar boundary: the sidecar decides whether to pay, the core decides whether the name lives.
3. **Liability-aware treasury** — pq4 tracked `reserved = sum(prepaidDays) × 1 szabo` and let the
   owner withdraw only `1% of (balance − reserved)`. Directly relevant if prepaid credit ever
   becomes a protocol liability (today it is sidecar custody, not core revenue).
4. **Pure, separately-testable pricing** — tempo inlined pricing and had zero pricing fuzz tests,
   which the audit flagged. Current `priceWei`/`renewPriceWei` are pure and fuzzed; keep it — the
   sidecar also depends on them being exact quotes.
5. **Commit binding** — keep `makeCommitment`'s `(address(this), chainid)` binding if any
   registrar swap is ever added.

**Do not revive**
1. Hybrid v1/v2 subregistry ownership (tempo H-1) — no subregistry in the current stack; don't
   reintroduce.
2. `defaultSubRegistry = address(this)` self-delegation — caused recursion guards and ambiguity.
3. Unsolicited inbox delivery / "anyone" force-accept — superseded by the consent gate; see
   `stake.md` §5 on why the sidecar adds its own opt-in check instead.
4. Broad `noBatching` on transfers/approvals/resolver writes — kept narrow (commit/register only).
5. Single-sig instant `setRegistrar`/`setDefaultResolver`, unrestricted token `withdraw`, and
   `MAX_YEARS = 50` with unchecked exponential pricing — all rejected for concrete reasons.
6. Resolver data+logic in one upgradeable contract — current `Resolver` already keeps them apart.
7. Copying the archived tree: `redesign-2025-12` cannot build (stale import paths, no concrete
   `Registry`, `MIN_COMMITMENT_AGE = 5s` vs 5 min NatSpec). Reference only.

**Pricing/stake prior art:** no archived iteration used staking or slashing. The only deposit-like
ideas are prepaid rent and pq4's `reserved` liability bucket; commit fees are non-refundable and
transfer penalties are time-based. Prepaid credit per ID is novel in this lineage.

## C. Test scope (sidecar)

Implemented (`test/ReputationStake.t.sol`, 8 tests) — keep as the floor:

- deposit/withdraw incl. `NotCreditOwner`, balance accounting, fuzz round-trip
- `registerWithStake`: spends credit, mints a reserve, requires `setAcceptsReserves(true)`, reverts
  `InsufficientCredit` when short
- `renewWithStake`: permissionless keeper path, exact debit, stops after sale (`NotDepositorsName`),
  reverts for an unregistered ID

Still worth adding:

- fork/integration: commit → `registerWithStake` → keeper `renewWithStake` → grace path
- multi-funder deposit: second funder cannot withdraw, first depositor can
- reentrancy attempt from a malicious core mock (assert `nonReentrant` and debit-before-call)
- core-gas A/B proving "deploying the sidecar changes nothing"
- if a yield variant is ever built: asset-specific exit and pause tests (archived scope, see §E)

## D. To-do (ordered)

1. ~~Decide Option 1 vs 2 for Registrar~~ — Option 1 (A.4); revisit only if pricing iterates.
2. ~~Freeze the helper interface and build it~~ — done; the interface shrank to the four external
   core calls the ETH sidecar needs (`src/stake/ReputationStake.sol`).
3. ~~Prove the core has no coupling~~ — done structurally: no pointer, no hook, no SLOAD.
4. R1/R3 pilot data + R4 user research on entitlement; then decide whether the sidecar is a product
   surface or an experiment.
5. R5 decides whether the yield variant is worth reviving.
6. Document the migration policy for alpha (record copy + commitment drop + bridge redeploy).

## E. Archived: stETH yield-stake design

The removed `StakeVault`/`IStakeVault` design held Lido stETH shares per ID, converted at the share
rate when a renewal drew on the position, and used `pendingPayee` to pin a beneficiary when a release
failed. It required five core hook sites (`try/catch`-contained, `Config.stakeVault`), ~2.1k SLOAD
on reclaim/burn paths when disabled, and a Lido dependency (pause, rate limit, bunker mode). Costs
recorded at the time (now unverifiable, code deleted): `deposit` 172.7k (Lido `submit` dominates),
`payRenewal` 71.5k, `claim` 72.6k, `withdraw` 78.1k. Removed in favour of the hook-free ETH sidecar;
not revived without R5 evidence. Related Lido
risk/backends notes (rETH burn collateral, Aave scaled balances vs shares) belong to that archived
option and are not current scope.
