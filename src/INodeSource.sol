// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

/**
 * @title INodeSource
 * @notice Abstract read surface consumed by the universal resolver: given a `bytes32` **node**
 *         (the ERC-137 `namehash` output), return the owning address, plus the ERC-721 operator
 *         check used for per-node write authorization.
 * @dev Deliberately generic: any name system that produces ERC-137 namehash nodes can implement
 *      this (the `NodeIndex` adapter does it for the bytes4-keyed core). It is NOT the ENS
 *      registry and implies no ENS protocol interaction.
 */
interface INodeSource {
    /// @notice Resolve a namehash node to its owner (`address(0)` once the name is not live).
    function ownerOfNode(bytes32 node) external view returns (address);


    /// @notice ERC-721 operator approval, consulted when authorizing resolver writes.
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}
