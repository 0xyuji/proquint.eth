// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {LibProquint} from "./utils/LibProquint.sol";
import {INodeSource} from "./INodeSource.sol";

/// @notice Minimal id-keyed core surface consumed by the node adapter.
interface IIdView {
    function ownerOfId(bytes4 id) external view returns (address);
    function resolverOfId(bytes4 id) external view returns (address);
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}

/// @title NodeIndex
/// @notice Generic `node -> id` adapter for an id-keyed name core. A `node` is the ERC-137
///         `namehash` output (`keccak256(parent || keccak256(label))`) — a format, not a protocol:
///         Proquint is not ENS and never calls the ENS registry. This adapter caches
///         `namehash4(id) -> id` so node-speaking layers (ENS JS/wallet compatibility) can read
///         ownership/resolvers, and implements the abstract `INodeSource` consumed by the
///         universal resolver.
/// @dev `index(id)` is permissionless and safe: `namehash4(id) -> id` is deterministic and the
///      cached entry is never invalidated (owner/expiry are read live from the core). This is
///      not an ERC-721 token or owner enumeration index. Indexing an unowned name grants nothing.
contract NodeIndex is INodeSource {
    error ZeroAddress();
    error NotAContract();

    IIdView public immutable core;
    /// @dev `bytes4(0)` means unindexed; ID 0 is a reserved twin tombstone and never registerable.
    mapping(bytes32 node => bytes4 id) public idOf;

    constructor(address core_) {
        require(core_ != address(0), ZeroAddress());
        require(core_.code.length != 0, NotAContract());
        core = IIdView(core_);
    }

    /// @notice Cache the node for `id`. Idempotent; write-once per id.
    function index(bytes4 id) external {
        bytes4 ID = LibProquint.normalize(id);
        idOf[LibProquint.namehash4(ID)] = ID;
    }

    /// @notice Batch variant for indexers / registrars.
    function indexBatch(bytes4[] calldata ids) external {
        unchecked {
            for (uint256 i; i < ids.length; ++i) {
                bytes4 ID = LibProquint.normalize(ids[i]);
                idOf[LibProquint.namehash4(ID)] = ID;
            }
        }
    }

    /// @notice The namehash for an id (pure convenience; no storage).
    function getNode(bytes4 id) external pure returns (bytes32) {
        return LibProquint.namehash4(id);
    }

    function ownerOfNode(bytes32 node) external view override returns (address) {
        bytes4 ID = idOf[node];
        return ID == bytes4(0) ? address(0) : core.ownerOfId(ID);
    }

    function resolverOfNode(bytes32 node) external view returns (address) {
        bytes4 ID = idOf[node];
        return ID == bytes4(0) ? address(0) : core.resolverOfId(ID);
    }


    function isApprovedForAll(address owner_, address operator) external view override returns (bool) {
        return core.isApprovedForAll(owner_, operator);
    }
}
