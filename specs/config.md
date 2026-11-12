# Spec — `Config` (`src/Config.sol`)

Abstract shared core. Holds **all** constants, errors, events, and state mappings for the
monolith, plus the ERC-173 owner. `ERC721`, `Registry`, and `Registrar` all inherit `Config`, so
they operate on the same storage — no value is read twice and there are no cross-contract calls.

## Constants

| Constant | Value | Meaning |
| --- | --- | --- |
| `NULL_ID` | `0` | reserved tombstone (`_expiryOf = max`) |
| `CONTROL_ID` | `0xffffffff` | reserved tombstone (`_expiryOf = max`) |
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

| Slot | Type | Meaning |
| --- | --- | --- |
| `_ownerOf` | `mapping(uint256 => address)` | ERC-721 owner |
| `_balanceOf` | `mapping(address => uint256)` | ERC-721 balance (primary + reserve) |
| `_approvals` | `mapping(uint256 => address)` | per-token approval |
| `_operatorApprovals` | `mapping(address => mapping(address => bool))` | operator approvals |
| `_expiryOf` | `mapping(uint256 => uint64)` | raw deadline (`0` = never registered / burned) |
| `_resolverOf` | `mapping(uint256 => address)` | per-token resolver (pinned to `defaultResolver` at registration) |
| `_totalSupply` | `uint256` | live token count |
| `_owner` | `address` | ERC-173 contract owner |
| `defaultResolver` | `address` | resolver pinned at registration (`_resolverOf` is written with it); no read-time fallback |
| `_idsByNode` | `mapping(bytes32 => uint256)` | namehash → tokenId index (never deleted) |
| `_primary` | `mapping(address => uint256)` | owner's primary tokenId |
| `_acceptsReserves` | `mapping(address => bool)` | addresses that accept reserve mints from others (default off) |
| `commitments` | `mapping(bytes32 => uint256)` | commitment → commit timestamp |

## Errors

Shared/lifecycle: `ZeroAddress`, `Unauthorized`, `NotMinted`, `Expired`, `NotOwner`,
`PrimaryLocked`, `HasPrimary`, `TooManyIds`.
ERC-721: `InvalidOwner`, `NonexistentToken`, `NotOwnerNorApproved`, `TransferFromIncorrectOwner`,
`TransferToZeroAddress`, `UnsafeRecipient`, `InvalidOperator`.
Registrar: `InvalidYears`, `NameNotAvailable`, `CommitmentExists`, `CommitmentTooNew`,
`CommitmentTooOld`, `InsufficientPayment`, `InsufficientCommitFee`, `NotInPremiumPeriod`,
`BatchedCallDisallowed`, `UnsolicitedReserve`.

> Solidity only resolves an error via its declaring contract, so tests use
> `Config.<Error>.selector` — `ERC721.<Error>` / `Registrar.<Error>` do not resolve.

## Events

`Transfer`, `Approval`, `ApprovalForAll`, `PrimarySet`, `ReserveAcceptanceSet`,
`OwnershipTransferred`, `DefaultResolverUpdated`, `Committed`, `Renewed`.
(`TokenURIUpdated` is the one exception — declared on `Proquint`.)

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
- Tests reference `Config.<Error>` for all revert assertions.
