// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Registrar} from "src/Registrar.sol";
import {Registry} from "src/Registry.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

/// @dev Harness to expose Registrar pricing internals for testing.
contract RegistrarHarness is Registrar {
    constructor(address owner_, address registry_) Registrar(owner_, registry_) {}

    function exposed_priceWei(uint8 yrs, bool isTwin) external pure returns (uint256) {
        return priceWei(yrs, isTwin);
    }

    function exposed_renewPriceWei(uint8 yrs, uint256 remaining, bool isTwin) external pure returns (uint256) {
        return renewPriceWei(yrs, remaining, isTwin);
    }

    function exposed_refundRate(bytes4 id) external pure returns (uint256) {
        return _refundRate(id);
    }
}

/// @dev Harness to expose Inbox721 inbox-duration internals for testing.
contract RegistryHarness is Registry {
    constructor(address owner_) Registry(owner_) {}

    function exposed_inboxDuration(uint8 count) external view returns (uint256) {
        return _computeInboxExpiry(count) - uint64(block.timestamp);
    }
}

contract RegistrarTest is Test {
    RegistrarHarness public registrar;
    RegistryHarness public registry;
    address public deployer = makeAddr("deployer");
    address public alice = makeAddr("alice");

    bytes4 constant TEST_ID = bytes4(0x00010002);
    bytes27 constant TEST_SECRET = bytes27(uint216(42));
    uint256 constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 constant PRICE_PER_YEAR = 0.00024 ether;
    uint256 constant PRICE_PER_MONTH = 0.00002 ether;
    uint256 constant REGISTRATION_PERIOD = 365 days;

    function setUp() public {
        vm.warp(1_700_000_000);
        registry = new RegistryHarness(deployer);
        registrar = new RegistrarHarness(deployer, address(registry));
        vm.prank(deployer);
        registry.setRegistrar(address(registrar));
        vm.deal(alice, 100 ether);
    }

    function _commitAndRegister(address user, bytes4 id, uint8 yrs, bytes27 secret) internal returns (uint256 tokenId) {
        bytes4 ID = LibProquint.normalize(id);
        bytes32 input = bytes32(abi.encodePacked(yrs, ID, secret));
        bytes32 commitment = registrar.makeCommitment(ID, secret, user);
        vm.prank(user);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        uint256 fee = registrar.exposed_priceWei(yrs, LibProquint.isTwin(ID));
        vm.prank(user);
        registrar.register{value: fee + 0.5 ether}(input);
        tokenId = uint256(uint32(ID));
    }

    // ════════════════════════════════════════════════════════════════
    //  Pricing
    // ════════════════════════════════════════════════════════════════

    function test_priceWei_1year() public view {
        // 1 year: (2^1 - 1) * 0.00024 ether
        assertEq(registrar.exposed_priceWei(1, false), PRICE_PER_YEAR);
    }

    function test_priceWei_2years() public view {
        // 2 years: (2^2 - 1) * 0.00024 ether = 0.00072 ether
        assertEq(registrar.exposed_priceWei(2, false), 3 * PRICE_PER_YEAR);
    }

    function test_priceWei_twinMultiplier() public view {
        uint256 normal = registrar.exposed_priceWei(1, false);
        uint256 twin = registrar.exposed_priceWei(1, true);
        assertEq(twin, normal * 5);
    }

    function test_priceWei_maxYears() public view {
        uint256 price = registrar.exposed_priceWei(12, false);
        assertEq(price, ((uint256(1) << 12) - 1) * PRICE_PER_YEAR);
    }

    function test_priceWei_revert_zeroYears() public {
        vm.expectRevert(Registrar.InvalidYears.selector);
        registrar.exposed_priceWei(0, false);
    }

    function test_priceWei_revert_tooManyYears() public {
        vm.expectRevert(Registrar.InvalidYears.selector);
        registrar.exposed_priceWei(13, false);
    }

    // ════════════════════════════════════════════════════════════════
    //  Renew Pricing (marginal: only pay for newly crossed year boundaries)
    // ════════════════════════════════════════════════════════════════

    function test_renewPriceWei_noRemaining() public view {
        // 0 full years remaining + 1 yr → (2^1 - 2^0) * P = P
        assertEq(registrar.exposed_renewPriceWei(1, 0, false), PRICE_PER_YEAR);
    }

    function test_renewPriceWei_oneYearRemaining() public view {
        // 1 full year remaining + 1 yr → (2^2 - 2^1) * P = 2P
        assertEq(registrar.exposed_renewPriceWei(1, REGISTRATION_PERIOD, false), 2 * PRICE_PER_YEAR);
    }

    function test_renewPriceWei_partialYearIgnored() public view {
        // 1.5 years remaining floors to 1 full year
        assertEq(registrar.exposed_renewPriceWei(1, REGISTRATION_PERIOD * 3 / 2, false), 2 * PRICE_PER_YEAR);
    }

    function test_renewPriceWei_twinMultiplier() public view {
        uint256 normal = registrar.exposed_renewPriceWei(1, 0, false);
        uint256 twin = registrar.exposed_renewPriceWei(1, 0, true);
        assertEq(twin, normal * 5);
    }

    function test_renewPriceWei_revert_exceedsMaxYears() public {
        // 11 full years remaining + 1 yr → total 12 → revert
        vm.expectRevert(Registrar.InvalidYears.selector);
        registrar.exposed_renewPriceWei(1, 11 * REGISTRATION_PERIOD, false);
    }

    function test_renewPriceWei_revert_zeroYears() public {
        vm.expectRevert(Registrar.InvalidYears.selector);
        registrar.exposed_renewPriceWei(0, 0, false);
    }

    // ════════════════════════════════════════════════════════════════
    //  Refund Rate (PRICE_PER_MONTH, twin multiplier)
    // ════════════════════════════════════════════════════════════════

    function test_refundRate_normal() public view {
        assertEq(registrar.exposed_refundRate(TEST_ID), PRICE_PER_MONTH);
    }

    function test_refundRate_twin() public view {
        bytes4 twinId = bytes4(0x12341234);
        assertTrue(LibProquint.isTwin(twinId));
        assertEq(registrar.exposed_refundRate(twinId), 5 * PRICE_PER_MONTH);
    }

    // ════════════════════════════════════════════════════════════════
    //  Inbox Duration (decays from 42 days to 7 days over inbox cap)
    // ════════════════════════════════════════════════════════════════

    function test_inboxDuration_zero() public view {
        assertEq(registry.exposed_inboxDuration(0), 42 days);
    }

    function test_inboxDuration_one() public view {
        assertEq(registry.exposed_inboxDuration(1), 42 days);
    }

    function test_inboxDuration_max() public view {
        // count=45 → BASE - range*(44)/44 = MIN_PENDING_PERIOD (7 days)
        assertEq(registry.exposed_inboxDuration(45), 7 days);
    }

    function test_inboxDuration_monotonicallyDecreasing() public view {
        uint256 prev = registry.exposed_inboxDuration(0);
        for (uint8 i = 1; i <= 45; i++) {
            uint256 curr = registry.exposed_inboxDuration(i);
            assertTrue(curr <= prev, "duration should decrease with count");
            prev = curr;
        }
    }
}
