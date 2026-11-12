# Spec — `Proquint` (`src/Proquint.sol`)

The only concrete contract and the only deployment: `contract Proquint is Registry, Registrar,
ERC721`. Owns the branding/metadata surface and the constructor wiring. There is no proxy, no
module registry, and no cross-contract call between components.

## Inheritance

```
Proquint
  ├─ Registry   (abstract)  primary / resolver pointers / namehash views
  ├─ Registrar  (abstract)  commit-reveal / pricing / premium / renew / burns / withdraw
  └─ ERC721     (abstract)  EIP-721 transfer surface + expiry fee + primary lock
        └─ all inherit Config (constants · errors · events · state · owner)
```

## Constructor

`constructor(address owner_) Config(owner_)` — validates the owner, sets `_owner`, emits
`OwnershipTransferred`, installs the `NULL_ID`/`CONTROL_ID` tombstones, and deploys the on-chain
`TokenURI` generator.

## Metadata surface

| Function | Behaviour |
| --- | --- |
| `name() → string` | `"Proquint Name System"` |
| `symbol() → string` | `"PROQUINT"` |
| `tokenURI(uint256 tokenId) → string` | reverts `NotMinted` if unminted; else `tokenURIGenerator.tokenURI(tokenId, owner)` (on-chain SVG + JSON) |
| `setTokenURI(address)` | `onlyOwner`; non-zero; emit `TokenURIUpdated` |

`tokenURIGenerator` is the only replaceable metadata dependency; it is set by the owner and
defaults to a freshly deployed `TokenURI`.

## Deployment

`script/Deploy.s.sol`:

```solidity
Proquint proquint = new Proquint(msg.sender);
// no setRegistrar — the registrar logic is compiled in
NodeIndex index = new NodeIndex(address(proquint));
UniversalResolver resolver = new UniversalResolver(address(index));
proquint.setDefaultResolver(address(resolver));
```

Local dev: `./script/anvil.sh`.

## Integration

- `UniversalResolver(NodeIndex(proquint))` — reads `ownerOfNode` / `isApprovedForAll` from the adapter.
- `BridgeManager(proquint)` — reads `ownerOfId`.
- Tests deploy `Proquint` (and `RegistrarHarness is Registrar` for pricing internals).
