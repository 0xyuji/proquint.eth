// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {CoreFixture} from "./CoreFixture.sol";
import {Config} from "src/Config.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {ReputationStake} from "src/stake/ReputationStake.sol";

/// @notice Boundary and invariant fuzzing for pricing, commit-reveal, lifecycle seams, and the
///         node adapter.
contract EdgeFuzzTest is CoreFixture {
    uint256 internal constant PREMIUM_END = uint256(GRACE_PERIOD) + uint256(PREMIUM_PERIOD);

    /* ── pricing ──────────────────────────────────────────────────── */

    function testFuzz_priceWei_closedForm(uint8 yrs) public view {
        yrs = uint8(bound(yrs, 1, MAX_YEARS));
        uint256 base = ((uint256(1) << yrs) - 1) * FLOOR;
        assertEq(registry.priceWei(yrs, false), base);
        assertEq(registry.priceWei(yrs, true), base * TWIN_MULTIPLIER);
    }

    function testFuzz_priceWei_monotone(uint8 a, uint8 b) public view {
        a = uint8(bound(a, 1, MAX_YEARS));
        b = uint8(bound(b, 1, MAX_YEARS));
        if (a == b) return;
        (a, b) = a < b ? (a, b) : (b, a);
        assertLt(registry.priceWei(a, false), registry.priceWei(b, false));
    }

    function testFuzz_renewPrice_isMarginalDifference(uint8 yrs, uint256 remaining) public view {
        yrs = uint8(bound(yrs, 1, MAX_YEARS));
        remaining = bound(remaining, 0, uint256(MAX_YEARS) * REGISTRATION_PERIOD);
        uint256 floored = remaining / REGISTRATION_PERIOD;
        // The core caps on raw seconds, not the floored year count.
        if (remaining + uint256(yrs) * REGISTRATION_PERIOD > uint256(MAX_YEARS) * REGISTRATION_PERIOD) return;
        // Marginal price == price(floored+yrs) - price(floored), for one-year units.
        uint256 expected = floored == 0
            ? registry.priceWei(yrs, false)
            : registry.priceWei(uint8(floored + yrs), false) - registry.priceWei(uint8(floored), false);
        assertEq(registry.renewPriceWei(yrs, remaining, false), expected);
    }

    function testFuzz_renewPrice_twinIsFivefold(uint8 yrs) public view {
        yrs = uint8(bound(yrs, 1, MAX_YEARS - 1));
        assertEq(registry.renewPriceWei(yrs, 0, true), registry.renewPriceWei(yrs, 0, false) * TWIN_MULTIPLIER);
    }

    /* ── commit-reveal window ─────────────────────────────────────── */

    function testFuzz_commitWindow(uint64 delta) public {
        delta = uint64(bound(delta, 0, 26 minutes));
        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + delta);

        bool ok;
        vm.prank(alice);
        try registrar.register{value: _estimateFee(1, ID) + 0.01 ether}(_input(ID, TEST_SECRET, 1)) {
            ok = true;
        } catch {}

        bool expected = delta >= MIN_COMMITMENT_AGE && delta <= MAX_COMMITMENT_AGE;
        assertEq(ok, expected, "reveal only inside the window");
        assertEq(registry.ownerOfId(ID) != address(0), expected);
    }

    /* ── lifecycle seams ──────────────────────────────────────────── */

    function testFuzz_lifecycleSeams(uint64 offset) public {
        uint256 tokenId = _registerPrimary(alice, TEST_ID, TEST_SECRET);
        uint64 raw = registry.expiry(tokenId);
        offset = uint64(bound(offset, 0, PREMIUM_END + 100 days));
        vm.warp(uint256(raw) + offset);

        bytes4 ID = LibProquint.normalize(TEST_ID);
        bool available = registry.available(ID);
        uint8 phase = uint8(registry.phase(ID));
        uint64 effective = registry.expiry(ID);

        // Free iff at/past expiry + GRACE + PREMIUM; effective expiry is 0 exactly then.
        bool expectFree = offset >= PREMIUM_END;
        assertEq(available, expectFree, "available == Free");
        assertEq(phase == 0, expectFree, "phase 0 == Free");
        assertEq(effective == 0, expectFree, "effective expiry 0 iff free");
        // Live ownership ends at the raw expiry (grace onward reads 0); the warp above is always
        // at/after it, so the live owner must be zero on every sampled seam.
        assertEq(registry.ownerOfId(ID), address(0), "no live owner from expiry onward");
    }

    function testFuzz_phaseLadder(uint64 offset) public {
        uint256 tokenId = _registerPrimary(alice, TEST_ID, TEST_SECRET);
        uint64 exp = registry.expiry(tokenId);
        offset = uint64(bound(offset, 0, PREMIUM_END + 1 days));
        uint256 nowTs = uint256(exp) + offset;
        vm.warp(nowTs);

        uint8 phase = uint8(registry.phase(LibProquint.normalize(TEST_ID)));
        // At exactly `expiry` the phase is Grace (Active is strictly `now < expiry`).
        if (offset <= uint256(GRACE_PERIOD)) assertEq(phase, 2, "Grace");
        else if (offset < PREMIUM_END) assertEq(phase, 3, "Premium");
        else assertEq(phase, 0, "Free");
    }

    function testFuzz_renewCapEnforced(uint8 yrs) public {
        uint256 tokenId = _registerPrimary(alice, TEST_ID, TEST_SECRET);
        uint64 exp = registry.expiry(tokenId);
        uint256 remaining = uint256(exp) - block.timestamp;
        yrs = uint8(bound(yrs, 1, 20));
        uint256 floored = remaining / REGISTRATION_PERIOD;

        if (floored + yrs <= MAX_YEARS) {
            vm.prank(alice);
            registrar.renew{value: 10 ether}(_renewInput(TEST_ID, yrs));
        } else {
            vm.prank(alice);
            vm.expectRevert(Config.InvalidYears.selector);
            registrar.renew{value: 10 ether}(_renewInput(TEST_ID, yrs));
        }
    }

    /* ── node adapter ─────────────────────────────────────────────── */

    function testFuzz_nodeIndex_matchesIdViews(bytes4 id) public {
        if (id == bytes4(0)) return; // reserved tombstone sentinel
        uint256 tokenId = _registerPrimary(alice, TEST_ID, TEST_SECRET);
        tokenId; // fixture registration gives the same core state for any queried id
        index.index(id);
        bytes32 node = index.getNode(id);
        assertEq(index.ownerOfNode(node), registry.ownerOfId(id));
        assertEq(index.resolverOfNode(node), registry.resolverOfId(id));
    }

    /* ── sidecar credit ───────────────────────────────────────────── */

    function testFuzz_stake_creditNeverExceedsBalance(uint96 a, uint96 b, uint96 w) public {
        a = uint96(bound(a, 1, 5 ether));
        b = uint96(bound(b, 1, 5 ether));
        vm.prank(alice);
        stake.deposit{value: a}(TEST_ID);
        vm.prank(alice); // only the credit owner may top up
        stake.deposit{value: b}(TEST_ID);

        // Third parties cannot capture the bucket.
        vm.prank(bob);
        vm.expectRevert(ReputationStake.NotCreditOwner.selector);
        stake.deposit{value: 1}(TEST_ID);

        w = uint96(bound(w, 0, uint256(a) + uint256(b)));
        if (w != 0) {
            vm.prank(alice);
            stake.withdraw(TEST_ID, w);
        }
        assertEq(stake.weightOf(TEST_ID), uint256(a) + uint256(b) - w);
        assertEq(address(stake).balance, uint256(a) + uint256(b) - w);
    }
}
