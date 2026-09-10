// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {Inbox721} from "./Inbox721.sol";
import {IRegistry} from "./IRegistry.sol";
import {TokenURI} from "./utils/TokenURI.sol";
import {LibProquint} from "./utils/LibProquint.sol";

contract Registry is Inbox721, IRegistry {
    event RegistrarUpdated(address indexed oldRegistrar, address indexed newRegistrar);
    event DefaultResolverUpdated(address indexed oldResolver, address indexed newResolver);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event TokenURIUpdated(address indexed oldGenerator, address indexed newGenerator);

    constructor(address controlOwner_) Inbox721(controlOwner_) {
        emit OwnershipTransferred(address(0), controlOwner_);
    }

    function transferOwnership(address newOwner) external onlyControlOwner {
        address previousOwner = _records[CONTROL_ID].owner;
        _transferControlOwnership(newOwner);
        emit OwnershipTransferred(previousOwner, newOwner);
    }

    function setRegistrar(address newRegistrar) external onlyControlOwner {
        require(newRegistrar != address(0), ZeroAddress());
        address old = registrar;
        registrar = newRegistrar;
        emit RegistrarUpdated(old, newRegistrar);
    }

    function setDefaultResolver(address newResolver) external onlyControlOwner {
        require(newResolver != address(0), ZeroAddress());
        address old = defaultResolver;
        defaultResolver = newResolver;
        emit DefaultResolverUpdated(old, newResolver);
    }

    function setTokenURI(address newGenerator) external onlyControlOwner {
        require(newGenerator != address(0), ZeroAddress());
        address old = address(tokenURIGenerator);
        tokenURIGenerator = TokenURI(newGenerator);
        emit TokenURIUpdated(old, newGenerator);
    }

    function name() external pure returns (string memory) {
        return "Proquint Name System";
    }

    function symbol() external pure returns (string memory) {
        return "PROQUINT";
    }

    function tokenURI(uint256 tokenId) public view returns (string memory) {
        bytes4 id = _idFromTokenId(tokenId);
        address tokenOwner = _records[id].owner;
        require(tokenOwner != address(0), NotMinted());
        return tokenURIGenerator.tokenURI(tokenId, tokenOwner);
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balanceOf(account);
    }

    function ownerOf(uint256 tokenId) public view returns (address) {
        bytes4 id = _idFromTokenId(tokenId);
        address tokenOwner = _records[id].owner;
        require(tokenOwner != address(0), NotMinted());
        return tokenOwner;
    }

    function getApproved(uint256 tokenId) external view returns (address) {
        bytes4 id = _idFromTokenId(tokenId);
        address tokenOwner = _records[id].owner;
        require(tokenOwner != address(0), NotMinted());
        return _tokenApprovals[id];
    }

    function isApprovedForAll(address owner_, address operator) external view returns (bool) {
        return _operatorApprovals[owner_][operator];
    }

    function inboxCount(address user) external view returns (uint8) {
        return _inboxCount[user];
    }

    function totalInbox() external view returns (uint256) {
        return _totalInbox;
    }

    function primaryName(address user) external view returns (bytes4) {
        return _primary[user];
    }

    function resolver(bytes32 node) external view returns (address) {
        bytes4 id = _idsByNode[node];
        NodeRecord memory nodeRecord = _records[id];
        if (nodeRecord.owner == address(0) || LibProquint.namehash4(id) != node) return address(0);
        if (nodeRecord.resolver != address(0)) return nodeRecord.resolver;
        return defaultResolver;
    }

    function owner(bytes32 node) external view returns (address) {
        bytes4 id = _idsByNode[node];
        NodeRecord memory nodeRecord = _records[id];
        if (nodeRecord.owner == address(0) || LibProquint.namehash4(id) != node || nodeRecord.expiry < block.timestamp) {
            return address(0);
        }
        return nodeRecord.owner;
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }
}
