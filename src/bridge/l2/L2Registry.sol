// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {LibProquint} from "../../utils/LibProquint.sol";

/**
 * @title L2Registry
 * @notice Minimal mirror registry for an L2. Stores `id → owner` as pushed from L1 by
 *         `L2Bridge`. It is intentionally not the full L1 `Registry`: no expiry, reserve, or
 *         minting. L1 remains the source of truth; the L2 copy is for cheap local resolution.
 */
contract L2Registry {
    error Unauthorized();
    error ZeroAddress();
    error InvalidId();

    event BridgeUpdated(address indexed previousBridge, address indexed newBridge);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event OwnerSet(bytes4 indexed id, address indexed owner);

    address public admin;
    address public bridge;

    mapping(bytes4 id => address recordOwner) internal _owners;
    mapping(bytes32 node => bytes4 id) internal _idsByNode;

    constructor(address owner_) {
        require(owner_ != address(0), ZeroAddress());
        admin = owner_;
        emit OwnershipTransferred(address(0), owner_);
    }

    modifier onlyOwner() {
        require(msg.sender == admin, Unauthorized());
        _;
    }

    modifier onlyBridge() {
        require(msg.sender == bridge, Unauthorized());
        _;
    }

    function setBridge(address newBridge) external onlyOwner {
        require(newBridge != address(0), ZeroAddress());
        address previous = bridge;
        bridge = newBridge;
        emit BridgeUpdated(previous, newBridge);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        require(newOwner != address(0), ZeroAddress());
        emit OwnershipTransferred(admin, newOwner);
        admin = newOwner;
    }

    /// @notice Set the L2 owner of `id`. Only the configured bridge may call.
    function setOwner(bytes4 id, address to) external onlyBridge {
        require(to != address(0), ZeroAddress());
        id = LibProquint.normalize(id);
        // Reject the L1 reserved tombstones: NULL_ID (0x00000000) and CONTROL_ID (0xffffffff).
        require(id != bytes4(0) && id != bytes4(0xffffffff), InvalidId());
        _owners[id] = to;
        bytes32 node = LibProquint.namehash4(id);
        // Bridge updates usually repeat the same id; avoid a redundant nonzero→nonzero SSTORE.
        if (_idsByNode[node] != id) _idsByNode[node] = id;
        emit OwnerSet(id, to);
    }

    function ownerOfId(bytes4 id) external view returns (address) {
        return _owners[LibProquint.normalize(id)];
    }

    function ownerOfNode(bytes32 node) external view returns (address) {
        bytes4 id = _idsByNode[node];
        if (id == bytes4(0) || LibProquint.namehash4(id) != node) return address(0);
        return _owners[id];
    }

    function getNode(bytes4 id) external pure returns (bytes32) {
        return LibProquint.namehash4(LibProquint.normalize(id));
    }
}
