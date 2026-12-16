// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Registrar} from "src/Registrar.sol";
import {Proquint} from "src/Proquint.sol";
import {Config} from "src/Config.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

/// @dev Harness to expose Registrar pricing internals for testing.
contract RegistrarHarness is Registrar {
    constructor(address owner_) Config(owner_) {}

    function exposed_priceWei(uint8 yrs) external pure returns (uint256) {
        return priceWei(yrs);
    }

    function exposed_renewPriceWei(uint8 yrs, uint256 remaining) external pure returns (uint256) {
        return renewPriceWei(yrs, remaining);
    }

    function exposed_recordRegistration() external {
        _recordRegistration();
    }
}

contract RegistrarTest is Test {
    RegistrarHarness public registrar;
    Proquint public registry;
    address public deployer = makeAddr("deployer");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");

    bytes4 constant TEST_ID = bytes4(0x00010002);
    bytes27 constant TEST_SECRET = bytes27(uint216(42));
    uint256 constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 constant PRICE_PER_YEAR = 0.000365 ether; // 1 szabo/day
    uint256 constant REGISTRATION_PERIOD = 365 days;
    uint64 constant DEFAULT_TRANSFER_FEE = 7 days;

    function setUp() public {
        vm.warp(_t = 1_700_000_000);
        registry = new Proquint(deployer);
        registrar = new RegistrarHarness(deployer);
        vm.deal(alice, 100 ether);
        vm.deal(address(this), 100 ether);
    }

    // ════════════════════════════════════════════════════════════════
    //  Pricing
    // ════════════════════════════════════════════════════════════════

    function test_priceWei_1year() public view {
        // 1 year: (2^1 - 1) * PRICE_PER_YEAR
        assertEq(registrar.exposed_priceWei(1), PRICE_PER_YEAR);
    }

    function test_priceWei_2years() public view {
        // 2 years: (2^2 - 1) * PRICE_PER_YEAR = 3 * PPY
        assertEq(registrar.exposed_priceWei(2), 3 * PRICE_PER_YEAR);
    }

    function test_priceWei_maxYears() public view {
        uint256 price = registrar.exposed_priceWei(12);
        assertEq(price, ((uint256(1) << 12) - 1) * PRICE_PER_YEAR);
    }

    function test_priceWei_revert_zeroYears() public {
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.exposed_priceWei(0);
    }

    function test_priceWei_revert_tooManyYears() public {
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.exposed_priceWei(13);
    }

    // ════════════════════════════════════════════════════════════════
    //  Renew Pricing (marginal: pay only for newly crossed year boundaries;
    //  the cap is on raw remaining seconds, matching `newExpiry <= now + 12y`)
    // ════════════════════════════════════════════════════════════════

    function test_renewPriceWei_noRemaining() public view {
        // 0 full years remaining + 1 yr → (2^1 - 2^0) * P = P
        assertEq(registrar.exposed_renewPriceWei(1, 0), PRICE_PER_YEAR);
    }

    function test_renewPriceWei_oneYearRemaining() public view {
        // 1 full year remaining + 1 yr → (2^2 - 2^1) * P = 2P
        assertEq(registrar.exposed_renewPriceWei(1, REGISTRATION_PERIOD), 2 * PRICE_PER_YEAR);
    }

    function test_renewPriceWei_oneAndTwoYearBoundary() public view {
        uint256 y = REGISTRATION_PERIOD;
        // At the exact boundary, the old full year counts toward the price; one second
        // later it does not. The raw-seconds cap is separate from the floored price.
        assertEq(registrar.exposed_renewPriceWei(1, y - 1), PRICE_PER_YEAR);
        assertEq(registrar.exposed_renewPriceWei(1, y), 2 * PRICE_PER_YEAR);
        assertEq(registrar.exposed_renewPriceWei(1, 2 * y - 1), 2 * PRICE_PER_YEAR);
        assertEq(registrar.exposed_renewPriceWei(1, 2 * y), 4 * PRICE_PER_YEAR);
        assertEq(registrar.exposed_renewPriceWei(2, 0), 3 * PRICE_PER_YEAR);
        assertEq(registrar.exposed_renewPriceWei(2, y - 1), 3 * PRICE_PER_YEAR);
        assertEq(registrar.exposed_renewPriceWei(2, y), 6 * PRICE_PER_YEAR);
        assertEq(registrar.exposed_priceWei(2), 3 * PRICE_PER_YEAR);
    }

    function test_renewPriceWei_partialYearIgnored() public view {
        // 1.5 years remaining floors to 1 full year for pricing
        assertEq(registrar.exposed_renewPriceWei(1, REGISTRATION_PERIOD * 3 / 2), 2 * PRICE_PER_YEAR);
    }

    function test_renewPriceWei_maxYearsAllowed() public view {
        // 0 remaining + 12 yrs → total 12 → allowed, same as registering 12 years.
        assertEq(registrar.exposed_renewPriceWei(12, 0), ((uint256(1) << 12) - 1) * PRICE_PER_YEAR);
    }

    function test_renewPriceWei_revert_exceedsMaxYears() public {
        // 12 full years remaining + 1 yr → total 13 → revert
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.exposed_renewPriceWei(1, 12 * REGISTRATION_PERIOD);
    }

    function test_renewPriceWei_revert_partialExceedsMax() public {
        // 11.5y remaining + 1y extension exceeds the raw 12y cap, even though the
        // floored-year count (11 + 1) would fit.
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.exposed_renewPriceWei(1, REGISTRATION_PERIOD * 23 / 2);
    }

    function test_renewPriceWei_revert_zeroYears() public {
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.exposed_renewPriceWei(0, 0);
    }

    function test_renewPriceWei_revert_hugeRemainingDoesNotOverflow() public {
        vm.expectRevert(Config.InvalidYears.selector);
        registrar.exposed_renewPriceWei(1, type(uint256).max);
    }

    // ── Fuzz: pricing ───────────────────────────────────────────────

    function testFuzz_priceWei_matchesFormula(uint8 yrs) public view {
        yrs = uint8(bound(uint256(yrs), 1, 12));
        uint256 expected = ((uint256(1) << yrs) - 1) * PRICE_PER_YEAR;
        assertEq(registrar.exposed_priceWei(yrs), expected);
    }

    function testFuzz_priceWei_strictlyIncreasing(uint8 a, uint8 b) public view {
        a = uint8(bound(uint256(a), 1, 11));
        b = uint8(bound(uint256(b), uint256(a) + 1, 12));
        assertLt(registrar.exposed_priceWei(a), registrar.exposed_priceWei(b));
    }

    function testFuzz_renewPriceWei_pathIndependentAtYearBoundary(uint8 t, uint8 k) public view {
        // With `remaining` exactly `t` full years, renewing `k` more costs exactly the difference:
        // paying `t` then `k` equals paying `t+k` upfront. The yearly-renewal activity discount
        // only appears once `remaining` is fractional (i.e. after time has actually elapsed).
        t = uint8(bound(uint256(t), 1, 11));
        k = uint8(bound(uint256(k), 1, 12 - t));
        uint256 upfront = registrar.exposed_priceWei(t + k);
        uint256 split =
            registrar.exposed_priceWei(t) + registrar.exposed_renewPriceWei(k, uint256(t) * REGISTRATION_PERIOD);
        assertEq(split, upfront);
    }

    // ════════════════════════════════════════════════════════════════
    //  Transfer fee (receiver-side): flat 7d below 12 owned IDs, then
    //  1 day per resulting ID, capped by the MAX_IDS = 255 balance limit.
    // ════════════════════════════════════════════════════════════════

    uint256 internal _nextReserveId = 0x00010002;
    uint256 internal _t;

    /// @dev Mint a reserve to `to` through the real commit-reveal path and return its tokenId.
    ///      `id`s from `_nextReserveId` are distinct, non-twin, non-reserved (0x0001xxxx).
    function _mintReserve(address to, uint32 rawId) internal returns (uint256 tokenId) {
        bytes4 ID = LibProquint.normalize(bytes4(rawId));
        registry.commit(registry.makeCommitment(ID, TEST_SECRET, to));
        vm.warp(_t += MIN_COMMITMENT_AGE + 1); // local accumulator — TIMESTAMP hoists in via_ir
        registry.registerTo{value: PRICE_PER_YEAR}(bytes32(abi.encodePacked(uint8(1), ID, TEST_SECRET)), to);
        tokenId = uint256(uint32(ID));
    }

    /// @dev Give `to` `n` more reserve IDs (each call allocates a fresh id range).
    function _loadReserves(address to, uint256 n) internal {
        for (uint256 i; i < n; ++i) {
            _mintReserve(to, uint32(_nextReserveId++));
        }
    }

    function test_transferFee_flatBelowThreshold() public {
        uint256 tokenId = _mintReserve(alice, 0x00020003);
        uint64 exp0 = registry.expiry(tokenId);
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId); // bob holds 0 -> resulting balance 1
        assertEq(registry.expiry(tokenId), exp0 - DEFAULT_TRANSFER_FEE);
    }

    function test_transferFee_linearFromThreshold() public {
        _loadReserves(bob, 11); // bob holds 11 -> next received is #12 -> 12-day fee
        uint256 tokenId = _mintReserve(alice, 0x00020003);
        uint64 exp0 = registry.expiry(tokenId);
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);
        assertEq(registry.expiry(tokenId), exp0 - uint64(12 days));

        _loadReserves(bob, 88); // bob holds 100 -> next received is #101 -> 101-day fee
        uint256 tokenId2 = _mintReserve(alice, 0x00020004);
        uint64 exp1 = registry.expiry(tokenId2);
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId2);
        assertEq(registry.expiry(tokenId2), exp1 - uint64(101 days));
    }

    function test_transferFee_maxedOut() public {
        _loadReserves(bob, 254); // bob holds 254 -> next received is #255 -> 255-day fee
        uint256 tokenId = _mintReserve(alice, 0x00020003);
        uint64 exp0 = registry.expiry(tokenId);
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);
        assertEq(registry.expiry(tokenId), exp0 - uint64(255 days));
    }

    function test_transferFee_revert_overMaxIds() public {
        _loadReserves(bob, 255); // at the cap -> receiving any further ID reverts
        uint256 tokenId = _mintReserve(alice, 0x00020003);
        vm.prank(alice);
        vm.expectRevert(Config.TooManyIds.selector);
        registry.transferFrom(alice, bob, tokenId);
    }

    function test_commitmentBits_staticByDefault() public view {
        assertEq(registrar.minCommitmentBits(), 0);
        assertEq(registrar.maxCommitmentBits(), 0);
        assertEq(registrar.commitmentBits(), 0);
    }

    function test_commitmentBits_risesOncePerBusyWindowAndPersists() public {
        vm.prank(deployer);
        registrar.setCommitmentDifficulty(2, 16);
        for (uint256 i; i < 100; ++i) registrar.exposed_recordRegistration();
        assertEq(registrar.commitmentBits(), 2, "adjustment waits for the completed window");
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        assertEq(registrar.commitmentBits(), 3, "busy window adds one bit");
        registrar.exposed_recordRegistration(); // settles 3 and starts the next window
        assertEq(registrar.commitmentBits(), 3, "difficulty persists instead of resetting");
        vm.warp(vm.getBlockTimestamp() + 1 hours); // quiet window (count 1)
        assertEq(registrar.commitmentBits(), 2, "quiet window subtracts one bit");
    }

    function test_commitmentBits_idleDecayStopsAtBase() public {
        vm.prank(deployer);
        registrar.setCommitmentDifficulty(1, 16);
        // Raise three steps, one busy window each.
        for (uint256 step; step < 3; ++step) {
            for (uint256 i; i < 100; ++i) registrar.exposed_recordRegistration();
            vm.warp(vm.getBlockTimestamp() + 1 hours);
            assertEq(registrar.commitmentBits(), 2 + step);
            registrar.exposed_recordRegistration();
        }
        assertEq(registrar.commitmentBits(), 4);
        vm.warp(vm.getBlockTimestamp() + 10 hours);
        assertEq(registrar.commitmentBits(), 1, "idle windows decay only to the admin base");
    }

    function test_commitmentBits_capsAtCeiling() public {
        vm.prank(deployer);
        registrar.setCommitmentDifficulty(15, 16);
        for (uint256 i; i < 100; ++i) registrar.exposed_recordRegistration();
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        assertEq(registrar.commitmentBits(), 16);
        registrar.exposed_recordRegistration();
        for (uint256 i; i < 100; ++i) registrar.exposed_recordRegistration();
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        assertEq(registrar.commitmentBits(), 16, "never exceeds the owner-set ceiling");
    }

    function test_commitmentDifficulty_clampsCurrentBits() public {
        vm.prank(deployer);
        registrar.setCommitmentDifficulty(0, 16);
        for (uint256 i; i < 100; ++i) registrar.exposed_recordRegistration();
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        assertEq(registrar.commitmentBits(), 1, "busy window raises to 1");
        registrar.exposed_recordRegistration();
        vm.prank(deployer);
        registrar.setCommitmentDifficulty(5, 16);
        assertEq(registrar.commitmentBits(), 5, "base raise clamps current up");
        vm.prank(deployer);
        registrar.setCommitmentDifficulty(0, 3);
        assertEq(registrar.commitmentBits(), 3, "ceiling lower clamps current down");
        vm.prank(deployer);
        registrar.setCommitmentDifficulty(2, 2);
        assertEq(registrar.commitmentBits(), 2, "static base==max");
    }

    function test_registrationsThisHour_resetsAfterWindow() public {
        vm.prank(deployer);
        registrar.setCommitmentDifficulty(0, 16);
        registrar.exposed_recordRegistration();
        assertEq(registrar.registrationsThisHour(), 1);
        vm.warp(vm.getBlockTimestamp() + 1 hours);
        assertEq(registrar.registrationsThisHour(), 0);
    }

    function test_commitmentDifficulty_revert_invalidCeiling() public {
        vm.prank(deployer);
        vm.expectRevert(Config.InvalidDifficulty.selector);
        registrar.setCommitmentDifficulty(17, 16);
        vm.prank(deployer);
        vm.expectRevert(Config.InvalidDifficulty.selector);
        registrar.setCommitmentDifficulty(0, 33);
    }

    function test_register_ownDeadName_atBalanceCap() public {
        // The cap check runs after the dead record is reclaimed, so re-registering your own
        // fully-expired name works even at MAX_IDS.
        uint256 tokenId = _mintReserve(bob, 0x00020003);
        vm.warp(registry.expiry(tokenId) + 365 days + 1); // GRACE(300d) + PREMIUM(65d) -> dead
        _t = block.timestamp;
        _loadReserves(bob, 254); // bob at the 255 cap, still owning the dead record
        _mintReserve(bob, 0x00020003); // re-register the dead name as a reserve
        assertEq(registry.ownerOf(tokenId), bob);
        assertEq(registry.balanceOf(bob), 255);
    }
}
