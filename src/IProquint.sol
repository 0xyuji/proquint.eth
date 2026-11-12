// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 * @title IProquint
 * @notice Full external interface for the Proquint contract: ERC-721 + registry
 *         (primary/reverse-registrar, reserve acceptance, namehash, resolvers) + registrar
 *         business (commit-reveal, register, renew, burns).
 * @dev One deployment — `Proquint is Registry, Registrar, ERC721` over a shared `Config`.
 *      Lookups are named by the key they take (`ownerOfId`/`ownerOfNode`,
 *      `resolverOfId`/`resolverOfNode`, `setResolverForId`/`setResolverForNode`) so no
 *      overloaded selector is ambiguous to a client. `expiry(bytes4)` is the effective
 *      deadline (`0` once free); `expiry(uint256)` is the raw stored deadline.
 */
interface IProquint {
    /// @dev Lifecycle phase returned by `phase(bytes4)`; mirrors `Registry.Phase`.
    enum Phase {
        Free,
        Active,
        Grace,
        Premium,
        Reserved
    }

    // ============ Errors ============
    error ZeroAddress();
    error Unauthorized();
    error NotMinted();
    error Expired();
    error NotOwner();
    error PrimaryLocked();
    error HasPrimary();
    error TooManyIds();
    error InvalidOwner();
    error NonexistentToken();
    error NotOwnerNorApproved();
    error TransferFromIncorrectOwner();
    error TransferToZeroAddress();
    error UnsafeRecipient();
    error InvalidOperator();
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
    event ReserveAcceptanceSet(address indexed account, bool accepted);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event DefaultResolverUpdated(address indexed oldResolver, address indexed newResolver);
    event TokenURIUpdated(address indexed oldGenerator, address indexed newGenerator);
    event Committed(bytes32 indexed commitment, address indexed committer);
    event Renewed(bytes4 indexed id, uint64 newExpiry);

    // ============ ERC173 ============
    function owner() external view returns (address);
    function transferOwnership(address newOwner) external;

    // ============ ERC721 ============
    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function tokenURI(uint256 tokenId) external view returns (string memory);
    function balanceOf(address user) external view returns (uint256);
    function ownerOf(uint256 tokenId) external view returns (address);
    function getApproved(uint256 tokenId) external view returns (address);
    function isApprovedForAll(address owner_, address operator) external view returns (bool);
    function approve(address to, uint256 tokenId) external;
    function setApprovalForAll(address operator, bool approved) external;
    function transferFrom(address from, address to, uint256 tokenId) external;
    function safeTransferFrom(address from, address to, uint256 tokenId) external;
    function safeTransferFrom(address from, address to, uint256 tokenId, bytes calldata data) external;
    function supportsInterface(bytes4 interfaceId) external view returns (bool);
    function totalSupply() external view returns (uint256);
    function expiry(uint256 tokenId) external view returns (uint64);
    function resolver(uint256 tokenId) external view returns (address);

    // ============ Primary (reverse registrar) ============
    function setPrimary(bytes4 id) external;
    function clearPrimary() external;
    function primaryOf(address owner) external view returns (uint256);
    function setAcceptsReserves(bool accepts) external;
    function acceptsReserves(address account) external view returns (bool);

    // ============ Registry ============
    function getNode(bytes4 id) external pure returns (bytes32);
    function recordExists(bytes4 id) external view returns (bool);
    function ownerOfId(bytes4 id) external view returns (address);
    function ownerOfNode(bytes32 node) external view returns (address);
    function expiry(bytes4 id) external view returns (uint64);
    function resolverOfId(bytes4 id) external view returns (address);
    function resolverOfNode(bytes32 node) external view returns (address);
    function setResolverForId(bytes4 id, address newResolver) external;
    function setResolverForNode(bytes32 node, address newResolver) external;
    function phase(bytes4 id) external view returns (Phase);
    function available(bytes4 id) external view returns (bool);

    // ============ Registrar ============
    function makeCommitment(bytes4 id, bytes27 secret, address recipient) external view returns (bytes32);
    function commit(bytes32 commitment) external payable;
    function commitments(bytes32 commitment) external view returns (uint256);
    function register(bytes32 input) external payable;
    function registerReserve(bytes32 input, address to) external payable;
    function registerPremium(bytes32 input, address to) external payable;
    function renew(bytes5 input) external payable returns (uint64);
    function rejectReserve(bytes4 id) external;
    function cleanReserve(bytes4 id) external;
    function withdraw() external;

    // ============ Admin ============
    function defaultResolver() external view returns (address);
    function setDefaultResolver(address newResolver) external;

    // ============ Quotes ============
    /// @notice Registration quote for `yrs` years (×5 for twins).
    function priceWei(uint8 yrs, bool isTwin) external pure returns (uint256);

    /// @notice Marginal renew quote for `yrs` more years with `remaining` seconds on the clock.
    function renewPriceWei(uint8 yrs, uint256 remaining, bool isTwin) external pure returns (uint256);
    function tokenURIGenerator() external view returns (address);
    function setTokenURI(address newGenerator) external;
}
