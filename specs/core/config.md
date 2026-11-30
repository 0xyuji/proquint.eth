# Spec — `Config` (`src/Config.sol`)

Abstract shared core. Holds **all** constants, errors, events, and state mappings for the
monolith, plus the ERC-173 owner. `ERC721`, `Registry`, and `Registrar` all inherit `Config`, so
they operate on the same storage — no value is read twice and there are no cross-contract calls.

## Constants

| Constant | Value | Meaning |
| --- | --- | --- |
| `NULL_ID` | `0` | reserved tombstone (`_token[].expiry = max`) |
| `CONTROL_ID` | `0xffffffff` | reserved tombstone (`_token[].expiry = max`) |
| `REGISTRATION_PERIOD` | `365 days` | one year of registration time |
| `MAX_YEARS` | `12` | max total registration length |
| `GRACE_PERIOD` | `300 days` | owner renewal window after expiry |
| `PREMIUM_PERIOD` | `65 days` | priced public re-registration window |
| `PREMIUM_END` | `GRACE_PERIOD + PREMIUM_PERIOD` (`365 days`) | seconds after expiry until fully free |
| `MAX_IDS` | `255` | per-address balance cap |
| `FEE_FREE_COUNT` | `12` | below this, the flat transfer fee applies |
| `DEFAULT_TRANSFER_FEE` | `7 days` | flat receiver-side fee |
| `MIN_COMMITMENT_AGE` | `25 seconds` | minimum commit→reveal delay |
| `MAX_COMMITMENT_AGE` | `25 minutes` | commitment expiry |
| `COMMIT_FEE` | `1e12` (1 szabo) | non-refundable commit fee |
| `PREMIUM_START` | `65 ether` | premium surcharge at the start of the window |
| `PRICE_PER_YEAR` | `0.000365 ether` | 1 szabo/day base rent |
| `TWIN_MULTIPLIER` | `5` | price multiplier for palindrome IDs |

All constants are `public` except `NULL_ID`/`CONTROL_ID`, which are `internal` (they are
structural and never part of the external surface), so off-chain callers read the source of
truth directly instead of mirroring values (the dapp's `CONSTANTS` mirror is verified against
these getters).

## State

Per-key values are packed: `Token` (owner + expiry) and `Account` (balance + primary + accepts)
each occupy one slot; `_totalSupply` (uint32) and `_owner` share one slot.

| Slot | Type | Meaning |
| --- | --- | --- |
| `_token` | `mapping(uint256 => Token{address owner; uint64 expiry})` | ERC-721 owner and raw deadline (`0` = never registered / burned) in one slot |
| `_account` | `mapping(address => Account{uint16 balance; uint32 primary; bool accepts})` | balance (primary + reserve), primary tokenId, reserve opt-in, one slot |
| `_approvals` | `mapping(uint256 => address)` | per-token approval |
| `_operatorApprovals` | `mapping(address => mapping(address => bool))` | operator approvals |
| `_resolverOf` | `mapping(uint256 => address)` | per-token resolver override; `0` means "use the live `defaultResolver`". Fresh mints write nothing; reclaims and both burns `delete` it, so a custom resolver never survives a burn/re-registration |
| `_totalSupply` | `uint32` | live token count (packed with `_owner`) |
| `_owner` | `address` | ERC-173 contract owner |
| `defaultResolver` | `address` | read-time fallback for tokens whose `_resolverOf` is `0` |
| `commitments` | `mapping(bytes32 => uint256)` | commitment → commit timestamp |

The core stores **no namehash index**: it is bytes4/tokenId-keyed, and ENS node lookups live in the
optional `NodeIndex` adapter (`src/NodeIndex.sol`, its own storage).

## Errors

Shared/lifecycle: `ZeroAddress`, `Unauthorized`, `NotMinted`, `Expired`, `NotOwner`,
`PrimaryLocked`, `HasPrimary`, `TooManyIds`.
ERC-721: `InvalidOwner`, `NonexistentToken`, `NotOwnerNorApproved`, `ApprovalToCurrentOwner`, `TransferFromIncorrectOwner`,
`TransferToZeroAddress`, `TransferToSelf`, `UnsafeRecipient`, `InvalidOperator`.
Registrar: `InvalidYears`, `NameNotAvailable`, `CommitmentExists`, `CommitmentTooNew`,
`CommitmentTooOld`, `InsufficientPayment`, `InsufficientCommitFee`, `NotInPremiumPeriod`,
`BatchedCallDisallowed`, `UnsolicitedReserve`.

> Solidity only resolves an error via its declaring contract, so tests use
> `Config.<Error>.selector` — `ERC721.<Error>` / `Registrar.<Error>` do not resolve.

## Events

`Transfer`, `Approval`, `ApprovalForAll`, `PrimarySet`, `ReserveAcceptanceSet`,
`OwnershipTransferred`, `DefaultResolverUpdated`, `Committed`, `Renewed`, `FeesWithdrawn`.
(`TokenURIUpdated` is the one exception — declared on `Proquint`; `IProquint` mirrors
`FeesWithdrawn` in the external interface.)

## Owner admin

- `owner() → address` — ERC-173 contract owner.
- `transferOwnership(address)` — `onlyOwner`.
- `modifier onlyOwner` — `msg.sender == _owner`.

The owner manages `defaultResolver`, fee withdrawal, and (on `Proquint`) `tokenURIGenerator`. It has no power over
name ownership or expiry.

## Constructor

`constructor(address owner_)` — requires non-zero; sets `_owner`, emits `OwnershipTransferred`,
and installs the two max-expiry tombstones (`NULL_ID`, `CONTROL_ID`).

## Integration

- `ERC721` / `Registry` / `Registrar` — all `is Config`; they share this storage directly.
- `Proquint` — `is Registry, Registrar, ERC721`, constructor calls `Config(owner_)`.
- `NodeIndex` — separate optional adapter implementing `INodeSource`; caches `namehash4(id) -> id` in its own storage and reads the core via the internal `IIdView` surface (`ownerOfId`/`resolverOfId`/`isApprovedForAll`).
- Tests reference `Config.<Error>` for all revert assertions.
