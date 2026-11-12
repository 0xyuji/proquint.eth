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
    error TransferFromIncorrectOwner();
    error TransferToZeroAddress();
    error UnsafeRecipient();
    error InvalidOperator();
    // Registrar / business
    error InvalidYears();
    error NameNotAvailable();
    error CommitmentExists();
    error CommitmentTooNew();
    error CommitmentTooOld();
    error InsufficientPayment();
    error InsufficientCommitFee();
    error NotInPremiumPeriod();
    error BatchedCallDisallowed();
    error UnsolicitedReserve();

    // ============ Events ============
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);
    event PrimarySet(address indexed owner, uint256 indexed tokenId);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event DefaultResolverUpdated(address indexed oldResolver, address indexed newResolver);
    event Committed(bytes32 indexed commitment, address indexed committer);
    event Renewed(bytes4 indexed id, uint64 newExpiry);
    event ReserveAcceptanceSet(address indexed account, bool accepted);

    // ============ Reserved IDs ============
    /// @dev Unowned max-expiry tombstones; never tokens, never registerable.
    uint256 internal constant NULL_ID = 0;
    uint256 internal constant CONTROL_ID = 0xffffffff;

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
    /// @dev Non-refundable fee per `commit`, in wei (1 szabo).
    uint256 public constant COMMIT_FEE = 1e12;
    /// @dev Premium surcharge at the start of the premium window, decaying to 0.
    uint256 public constant PREMIUM_START = 65 ether;
    /// @dev Rent per year, in wei (1 szabo/day).
    uint256 public constant PRICE_PER_YEAR = 0.000365 ether;
    /// @dev Price multiplier for twin (palindrome) IDs.
    uint256 public constant TWIN_MULTIPLIER = 5;

    // ============ State ============
    // Token
    mapping(uint256 tokenId => address owner) internal _ownerOf;
    mapping(address owner => uint256 balance) internal _balanceOf;
    mapping(uint256 tokenId => address approved) internal _approvals;
    mapping(address owner => mapping(address operator => bool)) internal _operatorApprovals;
    /// @dev Raw per-token registration deadline (`0` = never registered / burned).
    mapping(uint256 tokenId => uint64 expiry) internal _expiryOf;
    /// @dev Per-token resolver — pinned to `defaultResolver` at registration, override via
    ///      `setResolver`. `0` on an unminted/burned token.
    mapping(uint256 tokenId => address resolver) internal _resolverOf;
    uint256 internal _totalSupply;
    // Registry
    address internal _owner;
    address public defaultResolver;
    mapping(bytes32 node => uint256 tokenId) internal _idsByNode;
    mapping(address owner => uint256 tokenId) internal _primary;
    /// @dev Addresses that accept reserve mints from someone else (`registerReserve` with
    ///      `to != msg.sender`). Off by default so an address cannot be griefed by unsolicited
    ///      mints filling its `MAX_IDS` balance.
    mapping(address account => bool accepted) internal _acceptsReserves;
    // Registrar
    mapping(bytes32 commitment => uint256 committedAt) public commitments;

    constructor(address owner_) {
        require(owner_ != address(0), ZeroAddress());
        _owner = owner_;
        emit OwnershipTransferred(address(0), owner_);
        // Reserved tombstones: a max expiry makes them unavailable — the registration
        // gate rejects any slot whose record isn't zero, so they can never be registered.
        _expiryOf[NULL_ID] = type(uint64).max;
        _expiryOf[CONTROL_ID] = type(uint64).max;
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
}
