# Tasks — Proquint R&D

Status: research alpha, not deployable. 365 tests (355 unit + 10 optional fork).
Scope/design: [`specs/scope.md`](specs/scope.md), [`specs/design.md`](specs/design.md).

## Done

- Immutable `Proquint is Registry, Registrar, ERC721` over shared `Config`; no add-on hooks.
- Normalized `bytes4` core state; ERC-721 boundary `uint256` guarded; twins unregisterable;
  `MAX_SUPPLY = 2^31 − 2^15`; tombstones.
- Commit-reveal + configurable/dynamic PoW; `noBatching` on `commit` and all `register*`.
- Pricing: exponential prepay, marginal permissionless renewal, premium decay, transfer fee.
- Primary/reserve lifecycle, `registerTo`, self-only `registerPremium`, `burn` with best-effort
  refund quote + 15d wait + 65d premium.
- Optional NodeIndex/UniversalResolver; deferred stake sidecar and bridge mirror experiments.
- Core/resolver/bridge/stake tests + fuzz/invariants; dapp updated to current ABI and local anvil.

## Next R&D

- [ ] Pricing/adversary sensitivity: base rent, prepay curve, premium, PoW, transfer fee,
      address splitting, sponsored renewal.
- [ ] Format decision: original vs current proquint bit order + shared vectors.
- [ ] Resolver ownership-epoch question (same-address reacquisition revives old state).
- [ ] Callback/ordering fuzz and adversarial commit competition.
- [ ] Bridge research only if topology selected: nonce/epoch/stale/reorg model.
- [ ] Admin posture and external review before any deployment claim.
