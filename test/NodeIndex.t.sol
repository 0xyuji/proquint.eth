// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import {CoreFixture} from "./CoreFixture.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {NodeIndex} from "src/NodeIndex.sol";

contract NodeIndexTest is CoreFixture {
    function test_constructor_revert_zeroAddress() public {
        vm.expectRevert(NodeIndex.ZeroAddress.selector);
        new NodeIndex(address(0));
    }

    function test_constructor_revert_notContract() public {
        vm.expectRevert(NodeIndex.NotAContract.selector);
        new NodeIndex(alice);
    }

    function test_unindexedNodeReadsZero() public {
        // Register directly (the fixture helpers index; this path deliberately does not).
        bytes4 ID = LibProquint.normalize(TEST_ID);
        _commit(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.register{value: _estimateFee(1, ID) + 0.05 ether}(_input(ID, TEST_SECRET, 1));
        bytes32 node = index.getNode(TEST_ID);
        assertEq(index.ownerOfNode(node), address(0));
        assertEq(index.resolverOfNode(node), address(0));
    }

    function test_indexingIsPermissionlessAndDoesNotGrantOwnership() public {
        _registerPrimary(alice, TEST_ID, TEST_SECRET);
        bytes32 node = index.getNode(TEST_ID);
        vm.prank(bob);
        index.index(TEST_ID);
        assertEq(index.ownerOfNode(node), alice, "indexing grants nothing");
        index.index(TEST_ID);
        assertEq(index.ownerOfNode(node), alice);
    }

    function test_nodeViewsTrackLifecycle() public {
        _registerPrimary(alice, TEST_ID, TEST_SECRET);
        bytes32 node = index.getNode(TEST_ID);
        assertEq(index.ownerOfNode(node), alice);
        assertEq(index.resolverOfNode(node), registry.resolverOfId(LibProquint.normalize(TEST_ID)));

        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registrar.burn(LibProquint.normalize(TEST_ID));
        assertEq(index.ownerOfNode(node), address(0));

        vm.warp(uint256(registry.expiry(LibProquint.normalize(TEST_ID))) + registrar.PREMIUM_END() + 1);
        _registerPrimary(bob, TEST_ID, TEST_SECRET);
        assertEq(index.ownerOfNode(node), bob);
    }

    function test_batchIndexAndApprovals() public {
        _registerPrimary(alice, TEST_ID, TEST_SECRET);
        bytes4[] memory ids = new bytes4[](1);
        ids[0] = TEST_ID;
        index.indexBatch(ids);
        assertEq(index.ownerOfNode(index.getNode(TEST_ID)), alice);

        vm.prank(alice);
        registry.setApprovalForAll(bob, true);
        assertTrue(index.isApprovedForAll(alice, bob));
    }

    function test_indexBatch_emptyDoesNotRevert() public {
        bytes4[] memory ids = new bytes4[](0);
        index.indexBatch(ids);
    }

    function testFuzz_indexRoundTrip(bytes4 id) public pure {
        // Pure convenience: getNode is namehash4(id); property checked in the invariant suite.
        assertEq(LibProquint.namehash4(id), LibProquint.namehash4(LibProquint.normalize(id)));
    }
}
