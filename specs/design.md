# Design — immutable naming core

`Proquint is Registry, Registrar, ERC721` over shared `Config` state; one deployment, no upgrade or
state-import path. Component behavior lives in [`core/`](core/); pricing math in
[`economics/attendance.md`](economics/attendance.md).

| Boundary | Rule |
| --- | --- |
| Name | Normalized `bytes4` ID (`P1 <= P2`) keys core state; ERC-721 boundary token is `uint256(uint32(ID))` with range guard. Twins (`P1 == P2`) and tombstones are unregisterable. |
| Storage | `_token` packs owner+expiry; `_account` packs balance+primary; supply/owner/difficulty pack together; resolver override `0` means live `defaultResolver`. |
| Lifecycle | Active → 300d grace → 65d premium → free. Renew extends old expiry (cap 12y raw seconds). |
| Economics | Exponential prepay, marginal permissionless renewal, twin IDs excluded, decaying premium, receiver time fee, `MAX_IDS = 255`, best-effort burn refund. |
| Transactions | `commit` and all `register*` paths are `noBatching` per deployment; `renew` is permissionless/batchable. |
| External | Receiver callbacks, refunds, withdraw, metadata generator, resolver; no add-on core hooks. |

Optional adapters: `NodeIndex` caches `namehash4(id) → id` for node-speaking readers;
`UniversalResolver` is format-compatible storage keyed by node/owner; `ReputationStake` and
`src/bridge/**` are deferred external experiments.

Hot paths stay inline (shared tails measured slower under `via_ir`). Fresh mints write no resolver;
burn/reclaim clear it. Open `registerTo` mints reserves without primary; premium is self-only.
