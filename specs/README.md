# Proquint — Specifications

Start with [`scope.md`](scope.md) (authority), [`design.md`](design.md) (architecture), then
[`design-review.md`](design-review.md) (evidence, risks and freeze gates). The remaining files
describe existing code or experiments, **not** additional deployment requirements.

| Directory | Contents |
| --- | --- |
| [`core/`](core/proquint.md) | Deployed `Proquint` and its shared `Config`, `Registry`, `Registrar`, `ERC721`, and utils: [`config`](core/config.md), [`registry`](core/registry.md), [`registrar`](core/registrar.md), [`erc721`](core/erc721.md), [`utils`](core/utils.md); [edge review and cleanup plan](core/edges.md) |
| [`economics/`](economics/attendance.md) | Paid attendance and checked renewal boundaries; [twin/type simplification review](rethink-2026-12-16.md) |
| [`compat/`](compat/namehash.md) | Optional [`NodeIndex`/node format](compat/namehash.md) and [resolver](compat/resolver.md) |
| [`gas/`](gas/README.md) | [Measurement method and applied work](gas/README.md); [dated A/B and burned attempts](gas/2026-11-23.md) |
| [`deferred/`](deferred/stake.md) | Experimental [stake sidecar](deferred/stake.md), [bridge mirror](deferred/bridge.md), and [off-chain snapshot voting seam](deferred/voting.md); not current core scope |
| [`research/`](research/core-footnotes.md) | Archived historical footnotes and simulations; not architecture authority |

`id` denotes raw input; `ID` denotes the normalized canonical ID; `tokenId =
uint256(uint32(ID))`. Errors are declared on `Config` (`Config.<Error>.selector` in tests).
