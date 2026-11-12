// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {NodeIndex} from "src/NodeIndex.sol";
import {LibProquint} from "src/utils/LibProquint.sol";

contract NodeIndexTest is Test {
    Proquint internal p;
    Registrar internal registrar;
    NodeIndex internal index;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    bytes4 internal constant TEST_ID = bytes4(0x00010002);
    bytes27 internal constant SECRET = bytes27(uint216(42));
    uint256 internal constant COMMIT_FEE = 1e12;
    uint256 internal constant FLOOR = 0.000365 ether;

    function setUp() public {
        vm.warp(1_700_000_000);
        p = new Proquint(address(this));
        registrar = Registrar(address(p));
        index = new NodeIndex(address(p));
        vm.deal(alice, 10 ether);
        vm.deal(bob, 10 ether);
    }

    function _register(address who) internal {
        bytes4 ID = LibProquint.normalize(TEST_ID);
        vm.prank(who);
        registrar.commit{value: COMMIT_FEE}(registrar.makeCommitment(ID, SECRET, who));
        vm.warp(block.timestamp + 26);
        vm.prank(who);
        registrar.register{value: FLOOR + 0.01 ether}(bytes32(abi.encodePacked(uint8(1), ID, SECRET)));
    }

    function test_unindexedNodeReadsZero() public {
        _register(alice);
        bytes32 node = index.getNode(TEST_ID);
        assertEq(index.ownerOfNode(node), address(0));
        assertEq(index.resolverOfNode(node), address(0));
    }

    function test_indexingIsPermissionlessAndDoesNotGrantOwnership() public {
        _register(alice);
        bytes32 node = index.getNode(TEST_ID);
        vm.prank(bob); // anyone may index
        index.index(TEST_ID);
        assertEq(index.ownerOfNode(node), alice, "indexing grants nothing");
        index.index(TEST_ID); // idempotent
        assertEq(index.ownerOfNode(node), alice);
    }

    function test_nodeViewsTrackLifecycle() public {
        _register(alice);
        bytes32 node = index.getNode(TEST_ID);
        index.index(TEST_ID);
        assertEq(index.ownerOfNode(node), alice);
        assertEq(index.resolverOfNode(node), p.resolverOfId(LibProquint.normalize(TEST_ID)));

        // Burn: the index entry survives, ownership reads live from the core -> 0.
        vm.prank(alice);
        p.clearPrimary();
        vm.prank(alice);
        registrar.rejectReserve(LibProquint.normalize(TEST_ID));
        assertEq(index.ownerOfNode(node), address(0));

        // Re-register: entry already points at the same id; views follow the new owner.
        _register(bob);
        assertEq(index.ownerOfNode(node), bob);
    }

    function test_batchIndexAndApprovals() public {
        _register(alice);
        bytes4[] memory ids = new bytes4[](1);
        ids[0] = TEST_ID;
        index.indexBatch(ids);
        assertEq(index.ownerOfNode(index.getNode(TEST_ID)), alice);

        vm.prank(alice);
        p.setApprovalForAll(bob, true);
        assertTrue(index.isApprovedForAll(alice, bob));
    }
}
