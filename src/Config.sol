// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 * @title Config
 * @notice Shared core for the Proquint contract: constants, errors, events, and every state
 *         mapping, plus the shared owner admin.
 * @dev Abstract. Inherited by `ERC721`, `Registry`, `Registrar` and `Proquint`, so every
 *      component reads and writes the same storage — no value is ever read twice or from
 *      two places, and constants are compile-time local everywhere.
 */
abstract contract Config {
    // ============ Errors ============
    // Shared / lifecycle
    error ZeroAddress();
    error Unauthorized();
    error NotMinted();
    error Expired();
    error NotOwner();
    error PrimaryLocked();
    error HasPrimary();
    error TooManyIds();
    // ERC-721
    error InvalidOwner();
    error NonexistentToken();
    error NotOwnerNorApproved();
    error ApprovalToCurrentOwner();
    error TransferFromIncorrectOwner();
    error TransferToZeroAddress();
    error TransferToSelf();
    error UnsafeRecipient();
    error InvalidOperator();
    // Registrar / business
    error InvalidYears();
    error NameNotAvailable();
    error CommitmentExists();
    error CommitmentTooNew();
    error CommitmentTooOld();
    error InsufficientPayment();
    error InvalidDifficulty();
    error InsufficientWork();
    error NotInPremiumPeriod();
    error BatchedCallDisallowed();

    // ============ Events ============
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);
    event PrimarySet(address indexed owner, bytes4 indexed id);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event DefaultResolverUpdated(address indexed oldResolver, address indexed newResolver);
    event Committed(bytes32 indexed commitment, address indexed committer);
    event CommitmentDifficultyUpdated(uint8 baseBits, uint8 maxBits);
    event Renewed(bytes4 indexed id, uint64 newExpiry);
    event Burned(bytes4 indexed id, address indexed holder, uint256 refund, uint64 premiumStart);
    event FeesWithdrawn(address indexed owner, uint256 amount);

    // ============ Reserved IDs ============
    /// @dev Unowned max-expiry tombstones; never tokens, never registerable.
    bytes4 internal constant NULL_ID = 0x00000000;
    bytes4 internal constant CONTROL_ID = 0xffffffff;

    // ============ Lifecycle ============
    /// @dev One year of registration time.
    uint256 public constant REGISTRATION_PERIOD = 365 days;
    /// @dev Maximum total registration length, in years.
    uint8 public constant MAX_YEARS = 12;
    /// @dev Grace after expiry during which the owner may still renew.
    uint64 public constant GRACE_PERIOD = 300 days;
    /// @dev Priced public re-registration window that follows grace.
    uint64 public constant PREMIUM_PERIOD = 65 days;
    /// @dev Seconds after expiry until the name is fully free (`GRACE + PREMIUM`).
    uint64 public constant PREMIUM_END = GRACE_PERIOD + PREMIUM_PERIOD;
    /// @dev A burned reserve enters the premium window after this delay.
    uint64 public constant BURN_WAIT = 15 days;

    // ============ Movement fee ============
    /// @dev Per-address cap on owned IDs (primary + reserve); also bounds the transfer fee.
    uint256 public constant MAX_IDS = 255;
    /// @dev Below this many owned IDs the flat fee applies.
    uint256 public constant FEE_FREE_COUNT = 12;
    /// @dev Flat fee for a receiver holding fewer than `FEE_FREE_COUNT` IDs.
    uint64 public constant DEFAULT_TRANSFER_FEE = 7 days;

    // ============ Registration / pricing ============
    /// @dev Commit-reveal window bounds.
    uint256 public constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 public constant MAX_COMMITMENT_AGE = 25 minutes;
    /// @dev Maximum leading-zero-bit requirement for a commitment digest.
    uint8 public constant MAX_COMMITMENT_BITS = 32;
    /// @dev Difficulty observation window. Adjustments happen once per completed window.
    uint64 public constant RATE_WINDOW = 1 hours;
    /// @dev Registrations in a window that raise difficulty by one step.
    uint32 public constant RATE_HIGH = 100;
    /// @dev Registrations in a window that lower difficulty by one step.
    uint32 public constant RATE_LOW = 25;
    /// @dev Bits moved per adjustment step.
    uint8 public constant RATE_ADJUST_BITS = 1;
    /// @dev Premium surcharge at the start of the premium window, decaying to 0.
    uint256 public constant PREMIUM_START = 65 ether;
    /// @dev Rent per year, in wei (1 szabo/day).
    uint256 public constant PRICE_PER_YEAR = 0.000365 ether;
    uint256 public constant PRICE_PER_DAY = PRICE_PER_YEAR / 365;
    /// @dev Registerable non-twin canonical IDs: 2^16 * (2^16 - 1) / 2 = 2^31 - 2^15.
    ///      Twin IDs (`P1 == P2`) are unregisterable, so the ERC-721 supply can never exceed this.
    uint256 public constant MAX_SUPPLY = 2_147_450_880;

    // ============ State ============
    /// @dev Token slot: `owner` + `expiry` share one storage slot (20 + 8 bytes).
    struct Token {
        address owner;
        uint64 expiry;
    }

    /// @dev Account slot: `balance` + `primary` share one storage slot
    ///      (2 + 4 bytes; balance is bounded by `MAX_IDS = 255`).
    struct Account {
        uint16 balance;
        bytes4 primary;
    }

    // Token — all core state is keyed by the normalized bytes4 ID. ERC-721's uint256
    // tokenId is only a boundary encoding (`uint256(uint32(ID))`).
    mapping(bytes4 id => Token token) internal _token;
    mapping(address owner => Account account) internal _account;
    mapping(bytes4 id => address approved) internal _approvals;
    mapping(address owner => mapping(address operator => bool)) internal _operatorApprovals;
    /// @dev Per-token resolver override; `0` follows the current `defaultResolver`.
    ///      Reclaims and burns clear custom settings.
    mapping(bytes4 id => address resolver) internal _resolverOf;
    // Supply and owner share a slot (supply ≤ MAX_SUPPLY = 2^31 − 2^15).
    uint32 internal _totalSupply;
    address internal _owner;
    /// @dev Base difficulty. Packs with supply, owner, and the dynamic ceiling.
    uint8 public minCommitmentBits;
    /// @dev Optional dynamic ceiling. Equal to the base disables rate-based difficulty.
    uint8 public maxCommitmentBits;
    /// @dev Persisted dynamic difficulty. Moves toward the base/ceiling, never resets hourly.
    uint8 internal _currentCommitmentBits;
    /// @dev Registration window used for the next slow adjustment.
    uint64 internal _rateWindowStart;
    uint32 internal _rateCount;
    address public defaultResolver;
    // Registrar
    mapping(bytes32 commitment => uint256 committedAt) public commitments;

    constructor(address owner_) {
        require(owner_ != address(0), ZeroAddress());
        _owner = owner_;
        emit OwnershipTransferred(address(0), owner_);
        // Reserved tombstones: a max expiry makes them unavailable — the registration
        // gate rejects any slot whose record isn't zero, so they can never be registered.
        _token[NULL_ID].expiry = type(uint64).max;
        _token[CONTROL_ID].expiry = type(uint64).max;
    }

    /* ────────────────────────────── Shared admin ──────────────────────────── */

    modifier onlyOwner() {
        require(msg.sender == _owner, Unauthorized());
        _;
    }

    /// @notice Contract owner (ERC-173). Manages the registry configuration.
    function owner() public view returns (address) {
        return _owner;
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), ZeroAddress());
        emit OwnershipTransferred(_owner, newOwner);
        _owner = newOwner;
    }

    /// @notice Set the base commitment difficulty and its optional dynamic ceiling.
    /// @dev Base > ceiling is rejected, and both are bounded by `MAX_COMMITMENT_BITS`.
    ///      Setting them equal disables rate-based increases. Accepted commitments are never
    ///      invalidated by a later change; only new `commit` calls use the new difficulty.
    function setCommitmentDifficulty(uint8 baseBits, uint8 maxBits) external onlyOwner {
        require(baseBits <= maxBits && maxBits <= MAX_COMMITMENT_BITS, InvalidDifficulty());
        minCommitmentBits = baseBits;
        maxCommitmentBits = maxBits;
        // Keep the persisted difficulty inside the new bounds; `base == max` is static.
        uint8 current = baseBits == maxBits ? baseBits : _currentCommitmentBits;
        if (current < baseBits) current = baseBits;
        else if (current > maxBits) current = maxBits;
        _currentCommitmentBits = current;
        // A policy change starts a fresh observation window; stale counts from a previous
        // dynamic period must not trigger an adjustment.
        _rateWindowStart = 0;
        _rateCount = 0;
        emit CommitmentDifficultyUpdated(baseBits, maxBits);
    }
}
