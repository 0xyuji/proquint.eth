# Design — immutable naming core

[`scope.md`](scope.md) is authoritative for what is active and deferred. This is the architecture
map; module behavior belongs in the module specs, measured gas in [`gas.md`](gas/README.md), and open
evidence and freeze gates in [`design-review.md`](design-review.md). Research-stage, not deployable.

## One deployment, shared storage

`Proquint is Registry, Registrar, ERC721`: three abstract components inherit a single `Config`
storage layout. `Registry` owns primary, reserve consent, resolver pointers and bytes4 lifecycle
views; `Registrar` owns commit/reveal, registration, premium, renewal, burns and fee custody;
`ERC721` owns approvals and transfers. `Proquint` provides metadata and deploys its default
generator. There are no privileged calls between these components, no core virtuals, and no
upgrade or state-import path. Changing lifecycle or economics requires a new deployment.

| Boundary | Rule |
| --- | --- |
| Name | A normalized `bytes4` ID is a `uint256(uint32(ID))` token; two halves sort smaller-first. `NULL_ID` and `CONTROL_ID` are reserved max-expiry tombstones. The current encoding differs from the proposal: see [`../docs/format-compat.md`](../docs/format-compat.md). |
| Storage | `_token` packs owner/expiry; `_account` packs balance/primary/consent; `_totalSupply` shares a slot with the admin owner. Approvals and resolver overrides are separate; `0` resolver means the *current* default. See [`config.md`](core/config.md). |
| Lifecycle | Active → 300-day grace → 65-day premium → free; renewals extend the old expiry. Primary is a transfer lock; reserves are owned non-primaries. See [`registry.md`](core/registry.md) and [`registrar.md`](core/registrar.md). |
| Economics | Exponential multi-year registration, marginal paid renewal by anyone, twin ×5, decaying premium, receiver-side time fee, and per-address cap. Payment proves someone returned, not who they are. See [`attendance.md`](economics/attendance.md). |
| Transactions | `commit` and all `register*` calls are `noBatching` per transaction **per deployment**; public `renew` is permissionless and may be externally batched. |
| External calls | Receiver callbacks, refunds, withdrawal and metadata generation exist. No optional module has a core hook or privileged lifecycle/pricing authority. |

## Optional compatibility, not core state

The core stores no namehash index. `getNode(bytes4)` computes a node without writing state.
`NodeIndex` independently caches `namehash4(id) → id` through permissionless indexing and reads
ownership and resolver views live from the core. `UniversalResolver` consumes `INodeSource`; its
records and delegation are independent of the core's ownership rules. See
[`namehash.md`](compat/namehash.md) and [`resolver.md`](compat/resolver.md). A node is an ENS-compatible *format*,
not an ENS registry or cross-chain ownership assertion.

The retained [`stake.md`](deferred/stake.md) sidecar and [`bridge.md`](deferred/bridge.md) mirror document **deferred
experiments**, not prerequisites or current deployment decisions. The core has no stake pointer,
attached vault, bridge policy or privileged renew entry. Prior alternatives and extraction costs
are tracked in [`design-review.md`](design-review.md) and archived research.

## Decisions to preserve

- Hot registration, transfer, renewal and burn paths stay inline: shared tails were measured
  slower under `via_ir`; keep public pricing quotes and the single commitment digest helper.
- Fresh mints skip resolver-pointer writes; reclaims and burns clear custom pointers. Transfer
  keeps the existing resolver, so buyers must inspect and reset it if needed.
- Reserve mint-to-others requires opt-in; a fully-free reserve can be cleaned permissionlessly.
  Standard ERC-721 transfers remain unsolicited.
- No automatic migration: another deployment needs fresh, individually paid registrations and
  commitments; existing ownership and resolver data are not imported.

For the current work order and non-claims read [`scope.md`](scope.md); for evidence, unresolved
security choices and research questions read [`design-review.md`](design-review.md).
