# Specifications

Current R&D map:
- [`scope.md`](scope.md) — active scope and open questions
- [`design.md`](design.md) — architecture boundaries
- [`design-review.md`](design-review.md) — research status/questions
- [`core/`](core/proquint.md) — Config, Proquint, Registry, Registrar, ERC721, utils, edges
- [`economics/`](economics/attendance.md) — attendance pricing and burn refund
- [`compat/`](compat/namehash.md) — NodeIndex format adapter and UniversalResolver
- [`deferred/`](deferred/stake.md) — optional stake, bridge, and voting experiments
- [`gas/`](gas/README.md) — gas measurement notes

`id` = raw input; `ID` = normalized canonical `bytes4`; `tokenId = uint256(uint32(ID))`.
Errors live on `Config`; tests use `Config.<Error>.selector`.
