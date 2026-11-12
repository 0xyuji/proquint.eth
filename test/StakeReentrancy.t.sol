// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {ReputationStake} from "src/stake/ReputationStake.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

/// @dev Minimal malicious core: answers the sidecar's views and re-enters `renewWithStake`
///      from inside `renew`.
contract MaliciousCore {
    ReputationStake public stake;
    address public ownerAddr;
    bool public reentered;
    bool public reentryReverted;

    function setStake(address stake_) external {
        stake = ReputationStake(stake_);
    }

    function setOwner(address owner_) external {
        ownerAddr = owner_;
    }

    function ownerOf(uint256) external view returns (address) {
        return ownerAddr;
    }

    function ownerOfId(bytes4) external view returns (address) {
        return ownerAddr;
    }

    function expiry(uint256) external view returns (uint64) {
        return uint64(block.timestamp + 365 days);
    }

    function priceWei(uint8, bool) external pure returns (uint256) {
        return 1;
    }

    function renewPriceWei(uint8, uint256, bool) external pure returns (uint256) {
        return 1;
    }

    function acceptsReserves(address) external pure returns (bool) {
        return true;
    }

    function registerReserve(bytes32, address) external payable {}

    function renew(bytes5 input) external payable returns (uint64) {
        if (!reentered) {
            reentered = true;
            try stake.renewWithStake(input) {
                reentryReverted = false;
            } catch {
                reentryReverted = true;
            }
        }
        return uint64(block.timestamp + 365 days);
    }
}

contract StakeReentrancyTest is Test {
    MaliciousCore internal core;
    ReputationStake internal stake;
    address internal alice = makeAddr("alice");
    bytes4 internal constant ID = bytes4(0x00010002);

    function setUp() public {
        core = new MaliciousCore();
        stake = new ReputationStake(address(core));
        core.setStake(address(stake));
        core.setOwner(alice);
        vm.deal(alice, 10 ether);
    }

    function test_renewWithStake_blocksReentrancy() public {
        vm.prank(alice);
        stake.deposit{value: 1 ether}(ID);

        bytes5 input = bytes5((uint40(uint8(1)) << 32) | uint40(uint32(LibProquint.normalize(ID))));
        vm.prank(alice);
        stake.renewWithStake(input);

        assertTrue(core.reentered(), "core re-entered");
        assertTrue(core.reentryReverted(), "reentrant call was rejected by the guard");
        assertEq(stake.weightOf(ID), 1 ether - 1, "credit debited exactly once");
    }
}
