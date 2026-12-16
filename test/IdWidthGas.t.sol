// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

/// @dev Temporary A/B microbenchmark; both mappings hold the same normalized 32-bit NFT ID.
contract IdWidthProbe {
    mapping(uint32 => uint64) internal narrow;
    mapping(uint256 => uint64) internal wide;

    constructor() {
        narrow[0x00010002] = 1700000000;
        wide[0x00010002] = 1700000000;
    }

    function narrowRead(bytes4 id) external view returns (uint64) {
        return narrow[uint32(LibProquint.normalize(id))];
    }

    function wideRead(bytes4 id) external view returns (uint64) {
        return wide[uint256(uint32(LibProquint.normalize(id)))];
    }

    function narrowWrite(bytes4 id, uint64 expiry) external {
        narrow[uint32(LibProquint.normalize(id))] = expiry;
    }

    function wideWrite(bytes4 id, uint64 expiry) external {
        wide[uint256(uint32(LibProquint.normalize(id)))] = expiry;
    }
}

contract IdWidthGasTest is Test {
    function test_narrowRead() public {
        IdWidthProbe probe = new IdWidthProbe();
        assertEq(probe.narrowRead(0x00020001), 1700000000);
    }

    function test_wideRead() public {
        IdWidthProbe probe = new IdWidthProbe();
        assertEq(probe.wideRead(0x00020001), 1700000000);
    }

    function test_narrowWrite() public {
        IdWidthProbe probe = new IdWidthProbe();
        probe.narrowWrite(0x00020001, 1700000025);
        assertEq(probe.narrowRead(0x00010002), 1700000025);
    }

    function test_wideWrite() public {
        IdWidthProbe probe = new IdWidthProbe();
        probe.wideWrite(0x00020001, 1700000025);
        assertEq(probe.wideRead(0x00010002), 1700000025);
    }
}
