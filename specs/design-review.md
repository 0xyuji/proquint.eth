# Research review — current status and open questions

R&D status snapshot. Scope: [`scope.md`](scope.md).

## What is covered

- Core state machine invariants (`CoreInvariant`), pricing/fuzzing (`Registrar`, `EdgeFuzz`),
  lifecycle seams, transfer/approval/primary-lock/receiver edges, commit windows/`noBatching`,
  twin reservation/fresh-slot edges, error/revert paths.
- NodeIndex format adapter, UniversalResolver auth/delegation/compression/batch edges.
- Optional stake sidecar credit/renewal/reentrancy and bridge manager/adapter/L2 mirror
  paths; real OP Stack transport tested on forks when RPC env is set.
- `forge test`: 355 unit + 10 fork (skippable) = 365 tests. Dapp checked via lint/build.

## Open questions

- **Pricing/adversary:** base rent vs hoarding, prepayment vs yearly renewal, premium curve,
  PoW cost/griefing, transfer fee bind, address splitting, sponsored renewals.
- **Format:** original proquint bit order vs current `LibProquint`; decide before conformance claims.
- **Resolver:** owner-scoped records/approvals/delegates can reactivate on same-address
  reacquisition; decide whether an ownership epoch is needed.
- **Bridge:** no nonce/ordering/finality; stale messages can overwrite newer L2 mirror state;
  L1 vs L2 authority model undecided. Keep as external research only.
- **Ops/security:** admin posture, callback/ordering fuzz, external review if deployed.
