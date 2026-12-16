# Spec — `Config` (`src/Config.sol`)

Shared abstract base: all constants, errors, events, state mappings and ERC-173 owner. `ERC721`,
`Registry`, `Registrar`, `Proquint` inherit one storage instance.

## Key constants

| Constant | Value | Meaning |
| --- | --- | --- |
| `NULL_ID` / `CONTROL_ID` | `bytes4(0)` / `bytes4(0xffffffff)` | twin tombstones with max expiry |
| `MAX_YEARS` / `REGISTRATION_PERIOD` | `12` / `365 days` | registration cap and year unit |
| `GRACE_PERIOD` / `PREMIUM_PERIOD` | `300 days` / `65 days` | post-expiry windows |
| `PREMIUM_END` | `365 days` | `GRACE + PREMIUM`; free boundary |
| `BURN_WAIT` | `15 days` | unowned wait after `burn` before premium |
| `MAX_IDS` / `FEE_FREE_COUNT` / `DEFAULT_TRANSFER_FEE` | `255` / `12` / `7 days` | transfer cap/fee |
| `MIN/MAX_COMMITMENT_AGE` | `25s` / `25min` | commit-reveal window |
| `MAX_COMMITMENT_BITS` | `32` | PoW difficulty hard cap |
| `RATE_WINDOW` / `RATE_HIGH` / `RATE_LOW` / `RATE_ADJUST_BITS` | hour / 100 / 25 / 1 | dynamic difficulty |
| `PREMIUM_START` / `PRICE_PER_YEAR` / `PRICE_PER_DAY` | `65 ether` / `0.000365 ether` / `1 szabo` | pricing |
| `MAX_SUPPLY` | `2_147_450_880` | `2^31 − 2^15` non-twin canonical IDs |

`NULL_ID`/`CONTROL_ID` are internal; all other constants are public.

## State

| Slot | Type / meaning |
| --- | --- |
| `_token` | `mapping(bytes4 => Token{address owner; uint64 expiry})` — one packed slot |
| `_account` | `mapping(address => Account{uint16 balance; bytes4 primary})` — one packed slot |
| `_approvals` | `mapping(bytes4 => address)` per-token approval |
| `_operatorApprovals` | owner → operator → bool |
| `_resolverOf` | `mapping(bytes4 => address)`; `0` means live `defaultResolver`; cleared on burn/reclaim |
| `_totalSupply` + `_owner` + difficulty bits | packed together; supply bounded by `MAX_SUPPLY` |
| `_rateWindowStart`, `_rateCount`, `defaultResolver` | difficulty window state and resolver fallback |
| `commitments` | `mapping(bytes32 commitment => uint256 committedAt)` |

All ID state is normalized-`bytes4`-keyed; ERC-721 `uint256 tokenId = uint256(uint32(ID))` is
only the boundary encoding. No namehash storage lives in the core (`NodeIndex` is optional).

## Errors / events / admin

- Shared/lifecycle errors: `ZeroAddress`, `Unauthorized`, `NotMinted`, `Expired`, `NotOwner`,
  `PrimaryLocked`, `HasPrimary`, `TooManyIds`.
- ERC-721 errors: `InvalidOwner`, `NonexistentToken`, `NotOwnerNorApproved`,
  `ApprovalToCurrentOwner`, `TransferFromIncorrectOwner`, `TransferToZeroAddress`,
  `TransferToSelf`, `UnsafeRecipient`, `InvalidOperator`.
- Registrar errors: `InvalidYears`, `NameNotAvailable`, `CommitmentExists`, `CommitmentTooNew`,
  `CommitmentTooOld`, `InsufficientPayment`, `InvalidDifficulty`, `InsufficientWork`,
  `NotInPremiumPeriod`, `BatchedCallDisallowed`.
- Events: standard ERC-721 events, `PrimarySet(address,bytes4)`, `OwnershipTransferred`,
  `DefaultResolverUpdated`, `Committed`, `CommitmentDifficultyUpdated`, `Renewed`,
  `Burned`, `FeesWithdrawn`; `TokenURIUpdated` is declared on `Proquint`.
- Owner: `owner()`, `transferOwnership(address)`, `onlyOwner`; manages `defaultResolver`,
  `setCommitmentDifficulty`, fee withdrawal, and (on `Proquint`) `tokenURIGenerator`.
- Constructor sets `_owner` and installs the two max-expiry tombstones.
