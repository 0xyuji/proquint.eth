// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {Config} from "./Config.sol";
import {Registry} from "./Registry.sol";
import {Registrar} from "./Registrar.sol";
import {ERC721} from "./ERC721.sol";
import {TokenURI} from "./utils/TokenURI.sol";

/**
 * @title Proquint
 * @notice Front-facing contract and only deployment: `Proquint is Registry, Registrar, ERC721`.
 * @dev `Config` is the shared core (constants, errors, events, state, owner);
 *      `ERC721` the token transfer surface; `Registry` the primary/resolver/namehash domain;
 *      `Registrar` the business end (commit-reveal, pricing, payment). This contract owns the
 *      branding and metadata surface.
 */
contract Proquint is Registry, Registrar, ERC721 {
    event TokenURIUpdated(address indexed oldGenerator, address indexed newGenerator);

    TokenURI public tokenURIGenerator;

    constructor(address owner_) Config(owner_) {
        tokenURIGenerator = new TokenURI();
    }

    function name() public pure returns (string memory) {
        return "Proquint Name System";
    }

    function symbol() public pure returns (string memory) {
        return "PROQUINT";
    }

    function tokenURI(uint256 tokenId) public view returns (string memory) {
        require(tokenId <= type(uint32).max, NotMinted());
        bytes4 ID = bytes4(uint32(tokenId));
        address o = _token[ID].owner;
        require(o != address(0), NotMinted());
        return tokenURIGenerator.tokenURI(ID, o);
    }

    function setTokenURI(address newGenerator) external onlyOwner {
        require(newGenerator != address(0), ZeroAddress());
        emit TokenURIUpdated(address(tokenURIGenerator), newGenerator);
        tokenURIGenerator = TokenURI(newGenerator);
    }
}
