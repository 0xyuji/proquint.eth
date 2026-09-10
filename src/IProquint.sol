// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 *  @notice ERC-721 safe transfer callback (EIP-721).
 */
interface IERC721Receiver {
    function onERC721Received(address operator, address from, uint256 tokenId, bytes calldata data)
        external
        returns (bytes4);
}

/**
 * @title IProquint
 * @notice Interface for the Proquint Registry: ERC-721 + inbox state machine + registry views.
 * @dev Registration business logic (commit-reveal, renew, premium, inbox burns) lives in the
 *      replaceable Registrar contract. Overloaded bytes32 lookups (owner/resolver by node)
 *      are in IRegistry.sol to avoid ABI ambiguity.
 */
interface IProquint {
    // ============ Errors ============
    error ZeroAddress();
    error UnsafeRecipient();
    error InvalidTokenId();
    error NotMinted();
    error HasPrimary();
    error Unauthorized();
    error Expired();
    error NotOwner();
    error AlreadyInInbox();
    error NotInInbox();
    error NotReceiver();
    error InboxExpired();
    error InboxFull();
    error NotPrimary();
    error BadState();

    // ============ Events ============
    event Transfer(address indexed from, address indexed to, uint256 indexed tokenId);
    event Approval(address indexed owner, address indexed approved, uint256 indexed tokenId);
    event ApprovalForAll(address indexed owner, address indexed operator, bool approved);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event RegistrarUpdated(address indexed oldRegistrar, address indexed newRegistrar);
    event DefaultResolverUpdated(address indexed oldResolver, address indexed newResolver);
    event TokenURIUpdated(address indexed oldGenerator, address indexed newGenerator);

    // ============ ERC173 ============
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

    // ============ Inbox ============
    function inboxCount(address user) external view returns (uint8);
    function inboxExpiry(bytes4 id) external view returns (uint64);
    function totalInbox() external view returns (uint256);
    function claimInbox(bytes4 id) external;
    function moveToInbox(bytes4 id) external;
    function claimInboxAsPrimary(bytes4 inboxId) external;

    // ============ Registry (non-overloaded) ============
    function primaryName(address user) external view returns (bytes4);
    function getNode(bytes4 id) external pure returns (bytes32);
    function owner(bytes4 id) external view returns (address);
    function recordExists(bytes4 id) external view returns (bool);
    function expiry(bytes4 id) external view returns (uint64);
    function resolver(bytes4 id) external view returns (address);
    function setResolver(bytes4 id, address newResolver) external;
    function totalSupply() external view returns (uint256);

    // ============ Admin ============
    function setRegistrar(address newRegistrar) external;
    function setDefaultResolver(address newResolver) external;
    function setTokenURI(address newGenerator) external;
}
