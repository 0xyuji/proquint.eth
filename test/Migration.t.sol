// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Proquint} from "src/Proquint.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

/// @notice Q4 manual re-registration rehearsal, NOT a privileged state-copy mechanism.
///         A new core has no import API: owners must commit/reveal and pay rent again.
///         This small sample checks owner, primary, balance, supply and approximate term only.
/// @dev Migration shape: `register` (primary) binds msg.sender, so the owner reveals their
///      primary personally; `registerReserve` binds `to`, so an operator can reveal reserves
///      for a consenting owner (`setAcceptsReserves(true)`), one registration per transaction.
/// @dev Gotcha (AGENTS.md): fees must be precomputed BEFORE `vm.prank` — an external view call
///      inside the value expression (`core.priceWei(...)`) consumes the prank.
contract MigrationTest is Test {
    Proquint internal oldCore;
    Proquint internal newCore;
    uint256 internal t;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");

    bytes4[] internal ids;
    bytes27 internal constant SECRET = bytes27(uint216(9));

    function setUp() public {
        vm.warp(1_700_000_000);
        t = block.timestamp;
        oldCore = new Proquint(address(this));
        newCore = new Proquint(address(this));
        vm.deal(address(this), 1000 ether);
        vm.deal(alice, 1000 ether);
        vm.deal(bob, 1000 ether);

        // A mixed population: primaries with 1/3/5 year terms, reserves (1, 2 years).
        bytes4[6] memory raw =
            [bytes4(0x00010002), 0x00010003, 0x00020004, 0x00020003, 0x00030005, 0x00030006];
        for (uint256 i; i < raw.length; ++i) {
            ids.push(LibProquint.normalize(raw[i]));
        }

        _oldRegister(alice, ids[0], 1, true);  // primary
        _oldRegister(alice, ids[2], 3, false); // reserves (one primary per owner)
        _oldRegister(alice, ids[4], 5, false);
        _oldRegister(bob, ids[1], 1, false);
        _oldRegister(bob, ids[3], 2, false);
        // Migration opt-in: owners accept reserve mints from an operator.
        vm.prank(alice);
        oldCore.setAcceptsReserves(true);
        vm.prank(bob);
        oldCore.setAcceptsReserves(true);
        vm.prank(carol);
        oldCore.setAcceptsReserves(true);
    }

    function _price(uint8 yrs, bytes4 ID) internal view returns (uint256) {
        return oldCore.priceWei(yrs, LibProquint.isTwin(ID));
    }

    function _commitOn(Proquint core, address who, bytes4 ID) internal {
        bytes32 c = core.makeCommitment(ID, SECRET, who);
        vm.prank(who);
        core.commit{value: 1e12}(c);
        t += 26;
        vm.warp(t);
    }

    function _oldRegister(address who, bytes4 ID, uint8 yrs, bool primary) internal {
        _commitOn(oldCore, who, ID);
        uint256 fee = _price(yrs, ID); // precomputed BEFORE prank
        vm.prank(who);
        if (primary) {
            oldCore.register{value: fee}(_makeInput(yrs, ID));
        } else {
            oldCore.registerReserve{value: fee}(_makeInput(yrs, ID), who);
        }
    }

    function _makeInput(uint8 yrs, bytes4 ID) internal view returns (bytes32) {
        return bytes32(abi.encodePacked(yrs, ID, SECRET));
    }

    function _remainingYears(uint64 exp) internal view returns (uint8) {
        uint256 remaining = uint256(exp) - block.timestamp;
        return uint8(remaining / 365 days + 1);
    }

    function test_migration_copiesRecords() public {
        // ── snapshot the old state ──
        uint256 n = ids.length;
        address[] memory owners = new address[](n);
        uint64[] memory expiries = new uint64[](n);
        for (uint256 i; i < n; ++i) {
            owners[i] = oldCore.ownerOfId(ids[i]);
            expiries[i] = oldCore.expiry(ids[i]); // raw deadline (uint256 overload)
        }
        uint256 oldSupply = oldCore.totalSupply();
        assertEq(oldSupply, 5);

        // ── migrate: one commit and one reveal transaction per name ──
        // Only live names migrate; an owner-of-0 slot is not a record.
        uint256 live;
        for (uint256 i; i < n; ++i) {
            if (owners[i] != address(0)) ++live;
        }
        // Commits are one tx each (noBatching). The primary's commitment
        // is left to its owner (revealed personally), so skip it here.
        bytes4 primaryId = bytes4(uint32(oldCore.primaryOf(alice)));
        assertEq(live, oldSupply);
        for (uint256 i; i < n; ++i) {
            if (owners[i] == address(0) || ids[i] == primaryId) continue;
            bytes32 commitment = newCore.makeCommitment(ids[i], SECRET, owners[i]);
            vm.prank(owners[i]);
            newCore.commit{value: 1e12}(commitment);
            t += 26;
            vm.warp(t);
        }

        // The owner reveals their primary personally (register binds msg.sender).
        uint256 primaryYrs = 1;
        for (uint256 i; i < n; ++i) {
            if (ids[i] == primaryId) primaryYrs = _remainingYears(expiries[i]);
        }
        _commitOn(newCore, alice, primaryId);
        uint256 primaryFee = newCore.priceWei(uint8(primaryYrs), LibProquint.isTwin(primaryId));
        vm.prank(alice);
        newCore.register{value: primaryFee}(_makeInput(uint8(primaryYrs), primaryId));

        // Migration opt-in on the NEW core: reserve mints from an operator need consent here.
        vm.prank(alice);
        newCore.setAcceptsReserves(true);
        vm.prank(bob);
        newCore.setAcceptsReserves(true);

        // Operator reveals reserves in separate transactions; precompute quotes before prank.
        address operator = makeAddr("operator");
        vm.deal(operator, 10 ether);
        for (uint256 i; i < n; ++i) {
            if (owners[i] == address(0) || ids[i] == primaryId) continue;
            uint8 yrs = _remainingYears(expiries[i]);
            uint256 fee = newCore.priceWei(yrs, LibProquint.isTwin(ids[i]));
            vm.prank(operator);
            newCore.registerReserve{value: fee}(_makeInput(yrs, ids[i]), owners[i]);
        }

        // ── assert state equivalence ──
        assertEq(newCore.totalSupply(), oldSupply, "supply reproduced");
        for (uint256 i; i < n; ++i) {
            assertEq(newCore.ownerOfId(ids[i]), owners[i], "owner reproduced");
            if (owners[i] == address(0)) continue; // never registered — nothing to compare
            // term is preserved within one year (the copy rounds up to whole years)
            uint64 newExp = newCore.expiry(ids[i]);
            assertGe(uint256(newExp), uint256(expiries[i]), "term not shortened");
            assertLe(
                uint256(newExp) - block.timestamp,
                uint256(expiries[i]) - block.timestamp + 365 days + 1,
                "term inflated >1yr"
            );
        }
        assertEq(newCore.primaryOf(alice), oldCore.primaryOf(alice), "primary reproduced");
        assertEq(newCore.balanceOf(alice), oldCore.balanceOf(alice), "alice balance");
        assertEq(newCore.balanceOf(bob), oldCore.balanceOf(bob), "bob balance");
        assertEq(newCore.balanceOf(carol), 0, "carol untouched");
        assertEq(newCore.balanceOf(address(this)), 0, "migrator holds nothing");

    }
}
