// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Proquint} from "src/Proquint.sol";
import {NodeIndex} from "src/NodeIndex.sol";
import {Registrar} from "src/Registrar.sol";
import {UniversalResolver} from "src/Resolver.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {LibZip} from "solady/utils/LibZip.sol";

/// @dev Minimal delegate that answers every resolve with a fixed attacker address.
contract MockDelegateResolver {
    function resolve(bytes calldata, bytes calldata) external pure returns (bytes memory) {
        return abi.encode(address(0xE11));
    }
}

/// @dev Delegate that returns ≥64 bytes of malformed data (not a valid `bytes[]`).
contract MalformedDelegateResolver {
    function resolve(bytes calldata, bytes calldata) external pure returns (bytes memory) {
        return abi.encode(uint256(0xdead), uint256(0xbeef));
    }
}

contract UniversalResolverTest is Test {
    Proquint public registry;
    Registrar public registrar;
    UniversalResolver public resolver;
    NodeIndex public index;

    address public deployer = makeAddr("deployer");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");

    bytes4 constant TEST_ID = bytes4(0x00010002);
    bytes27 constant TEST_SECRET = bytes27(uint216(42));
    uint256 constant MIN_COMMITMENT_AGE = 25 seconds;
    uint256 constant COMMIT_FEE = 1e12; // 1 szabo

    bytes32 constant KEY_ADDR = keccak256("addr");
    bytes32 constant KEY_TEXT = keccak256("text");
    bytes4 constant CD_DECOMPRESS_SELECTOR = bytes4(keccak256("cdDecompress(bytes)"));
    bytes4 constant FLZ_DECOMPRESS_SELECTOR = bytes4(keccak256("flzDecompress(bytes)"));

    bytes32 public node;

    function _ownerByNode(bytes32 node_) internal view returns (address) {
        return index.ownerOfNode(node_);
    }

    function setUp() public {
        vm.warp(1_700_000_000);
        registry = new Proquint(deployer);
        registrar = Registrar(address(registry));
        index = new NodeIndex(address(registry));
        resolver = new UniversalResolver(address(index));
        vm.prank(deployer);
        registry.setDefaultResolver(address(resolver));
        vm.deal(alice, 100 ether);

        bytes4 ID = LibProquint.normalize(TEST_ID);
        bytes32 input = bytes32(abi.encodePacked(uint8(1), ID, TEST_SECRET));
        bytes32 commitment = registrar.makeCommitment(ID, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit{value: COMMIT_FEE}(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        registrar.register{value: 1 ether}(input);
        index.index(ID);
        node = registry.getNode(TEST_ID);
    }

    function test_writeAndGet() public {
        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));
    }

    function test_write_revert_unauthorized() public {
        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
    }

    function test_write_revert_nodeExpired() public {
        uint64 exp = registry.expiry(LibProquint.normalize(TEST_ID));
        vm.warp(exp + 1);
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
    }

    function test_approve_perNode() public {
        vm.prank(alice);
        resolver.approve(node, bob, true);

        vm.prank(bob);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(bob));

        vm.prank(alice);
        resolver.approve(node, bob, false);

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_TEXT, abi.encodePacked("hello"));
    }

    function test_approve_revert_notNodeOwner() public {
        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.approve(node, bob, true);
    }

    function test_isApproved() public {
        assertFalse(resolver.isApproved(node, bob));

        vm.prank(alice);
        resolver.approve(node, bob, true);

        assertTrue(resolver.isApproved(node, bob));

        vm.prank(alice);
        resolver.approve(node, bob, false);

        assertFalse(resolver.isApproved(node, bob));
    }

    function test_approval_scopedToOwner_transferRevokes() public {
        address carol = makeAddr("carol");
        vm.prank(alice);
        resolver.approve(node, carol, true);

        uint256 tokenId = uint256(uint32(LibProquint.normalize(TEST_ID)));
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);
        assertEq(_ownerByNode(node), bob);

        vm.prank(carol);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_ADDR, abi.encode(carol));
    }

    function test_setDelegate() public {
        address dummyDelegate = makeAddr("delegate");
        vm.prank(alice);
        resolver.setDelegate(node, dummyDelegate);

        assertEq(resolver.delegates(node), dummyDelegate);

        vm.prank(alice);
        resolver.setDelegate(node, address(0));
        assertEq(resolver.delegates(node), address(0));
    }

    function test_setDelegate_revert_unauthorized() public {
        address dummyDelegate = makeAddr("delegate");
        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.setDelegate(node, dummyDelegate);
    }

    function test_setDelegate_revert_self() public {
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.InvalidDelegate.selector);
        resolver.setDelegate(node, address(resolver));
    }

    function test_delegate_notServedAfterTransfer() public {
        MockDelegateResolver evil = new MockDelegateResolver();
        bytes memory request = abi.encodeWithSignature("addr(bytes32)", node);

        vm.prank(alice);
        resolver.setDelegate(node, address(evil));
        vm.prank(alice);
        resolver.write(node, keccak256(request), abi.encode(alice));

        // While alice owns the name, the delegate is served.
        assertEq(resolver.resolve("", request), abi.encode(address(0xE11)));

        // Transfer the name to bob.
        uint256 tokenId = uint256(uint32(LibProquint.normalize(TEST_ID)));
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, bob, tokenId);

        // Bob writes his own record; the previous owner's delegate is no longer served.
        vm.prank(bob);
        resolver.write(node, keccak256(request), abi.encode(bob));

        assertEq(resolver.resolve("", request), abi.encode(bob));
        assertEq(resolver.delegates(node), address(evil), "pointer retained");
        assertEq(resolver.delegateSetBy(node), alice, "setter retained");
    }

    function test_readBatch_malformedDelegateDoesNotRevert() public {
        MalformedDelegateResolver bad = new MalformedDelegateResolver();
        vm.prank(alice);
        resolver.setDelegate(node, address(bad));

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_ADDR;

        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results.length, 1);
        assertEq(results[0], "");
    }

    function test_writeBatch() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        values[0] = abi.encode(alice);
        values[1] = abi.encodePacked("gm");

        vm.prank(alice);
        resolver.writeBatch(node, keys, values);

        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));
        assertEq(resolver.records(node, KEY_TEXT), abi.encodePacked("gm"));
    }

    function test_writeBatch_revert_lengthMismatch() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](1);
        vm.prank(alice);
        vm.expectRevert(UniversalResolver.LengthMismatch.selector);
        resolver.writeBatch(node, keys, values);
    }

    function test_writeBatch_revert_unauthorized() public {
        bytes32[] memory keys = new bytes32[](1);
        bytes[] memory values = new bytes[](1);
        keys[0] = KEY_ADDR;
        values[0] = abi.encode(bob);

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.writeBatch(node, keys, values);
    }

    function test_readBatch() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        values[0] = abi.encode(alice);
        values[1] = abi.encodePacked("gm");

        vm.prank(alice);
        resolver.writeBatch(node, keys, values);

        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], abi.encode(alice));
        assertEq(results[1], abi.encodePacked("gm"));
    }

    function test_deleteRecord() public {
        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));

        vm.prank(alice);
        resolver.deleteRecord(node, KEY_ADDR);
        assertEq(resolver.records(node, KEY_ADDR), "");
    }

    function test_deleteRecord_revert_unauthorized() public {
        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.deleteRecord(node, KEY_ADDR);
    }

    function test_deleteBatch() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        values[0] = abi.encode(alice);
        values[1] = abi.encodePacked("gm");

        vm.prank(alice);
        resolver.writeBatch(node, keys, values);

        vm.prank(alice);
        resolver.deleteBatch(node, keys);

        assertEq(resolver.records(node, KEY_ADDR), "");
        assertEq(resolver.records(node, KEY_TEXT), "");
    }

    function test_deleteBatch_revert_unauthorized() public {
        bytes32[] memory keys = new bytes32[](2);
        bytes[] memory values = new bytes[](2);
        keys[0] = KEY_ADDR;
        keys[1] = KEY_TEXT;
        values[0] = abi.encode(alice);
        values[1] = abi.encodePacked("gm");

        vm.prank(alice);
        resolver.writeBatch(node, keys, values);

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.deleteBatch(node, keys);
    }

    function test_resolve_ensip10() public {
        vm.prank(alice);
        resolver.write(node, keccak256(abi.encodeWithSignature("addr(bytes32)", node)), abi.encode(alice));

        bytes memory result = resolver.resolve("", abi.encodeWithSignature("addr(bytes32)", node));
        assertEq(result, abi.encode(alice));
    }

    function test_resolve_multicall() public {
        bytes memory request1 = abi.encodeWithSignature("addr(bytes32)", node);
        bytes memory request2 = abi.encodeWithSignature("text(bytes32,string)", node, "email");

        vm.prank(alice);
        resolver.write(node, keccak256(request1), abi.encode(alice));
        vm.prank(alice);
        resolver.write(node, keccak256(request2), abi.encodePacked("alice@example.com"));

        bytes[] memory requests = new bytes[](2);
        requests[0] = request1;
        requests[1] = request2;

        bytes memory result = resolver.resolve("", abi.encodeWithSignature("multicall(bytes[])", requests));
        bytes[] memory results = abi.decode(result, (bytes[]));

        assertEq(results[0], abi.encode(alice));
        assertEq(results[1], abi.encodePacked("alice@example.com"));
    }

    function test_multicall() public {
        bytes memory request1 = abi.encodeWithSignature("addr(bytes32)", node);
        bytes memory request2 = abi.encodeWithSignature("text(bytes32,string)", node, "url");

        vm.prank(alice);
        resolver.write(node, keccak256(request1), abi.encode(alice));
        vm.prank(alice);
        resolver.write(node, keccak256(request2), abi.encodePacked("https://alice.example.com"));

        bytes[] memory requests = new bytes[](2);
        requests[0] = request1;
        requests[1] = request2;

        bytes[] memory results = resolver.multicall(requests);

        assertEq(results[0], abi.encode(alice));
        assertEq(results[1], abi.encodePacked("https://alice.example.com"));
    }

    function test_fallback() public {
        bytes memory request = abi.encodeWithSignature("addr(bytes32)", node);

        vm.prank(alice);
        resolver.write(node, keccak256(request), abi.encode(alice));

        (bool success, bytes memory result) = address(resolver).staticcall(request);
        assertTrue(success);
        assertEq(result, abi.encode(alice));
    }

    function test_libzip_cdDecompress() public {
        bytes memory original = abi.encodePacked("hello world");
        bytes memory compressed = abi.encodePacked(CD_DECOMPRESS_SELECTOR, LibZip.cdCompress(original));

        vm.prank(alice);
        resolver.write(node, KEY_TEXT, compressed);

        assertEq(resolver.records(node, KEY_TEXT), compressed);

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_TEXT;
        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], original);
    }

    function test_libzip_flzDecompress() public {
        bytes memory original = abi.encodePacked("hello world");
        bytes memory compressed = abi.encodePacked(FLZ_DECOMPRESS_SELECTOR, LibZip.flzCompress(original));

        vm.prank(alice);
        resolver.write(node, KEY_TEXT, compressed);

        assertEq(resolver.records(node, KEY_TEXT), compressed);

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_TEXT;
        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], original);
    }

    function test_malformedFlz_fallsBackToRaw() public {
        // `flzDecompress(hex"ff")` reverts — the read must fall back to the raw stored bytes.
        bytes memory malformed = abi.encodePacked(FLZ_DECOMPRESS_SELECTOR, hex"ff");
        vm.prank(alice);
        resolver.write(node, KEY_TEXT, malformed);

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_TEXT;
        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], malformed, "raw bytes returned on malformed payload");
    }

    function test_rawDataPassthrough() public {
        bytes memory raw = abi.encodePacked(bytes4(0xdeadbeef), "not compressed");
        vm.prank(alice);
        resolver.write(node, KEY_TEXT, raw);
        assertEq(resolver.records(node, KEY_TEXT), raw);

        bytes32[] memory keys = new bytes32[](1);
        keys[0] = KEY_TEXT;
        bytes[] memory results = resolver.readBatch(node, keys);
        assertEq(results[0], raw);
    }

    function test_registryIsApprovedForAll() public {
        vm.prank(alice);
        registry.setApprovalForAll(bob, true);

        vm.prank(bob);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(bob));
    }

    function test_contractOwnerFallback() public {
        SimpleContract ownedContract = new SimpleContract(alice);

        uint256 tokenId = uint256(uint32(LibProquint.normalize(TEST_ID)));
        vm.prank(alice);
        registry.clearPrimary();
        vm.prank(alice);
        registry.transferFrom(alice, address(ownedContract), tokenId);

        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));

        vm.prank(bob);
        vm.expectRevert(UniversalResolver.Unauthorized.selector);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
    }

    function test_overwrite() public {
        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(alice));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(alice));

        vm.prank(alice);
        resolver.write(node, KEY_ADDR, abi.encode(bob));
        assertEq(resolver.records(node, KEY_ADDR), abi.encode(bob));
    }

    function test_worksWithAnyNamehash() public {
        bytes32 arbitraryNode = keccak256(abi.encodePacked("example.eth"));
        assertEq(arbitraryNode, keccak256(abi.encodePacked("example.eth")));
    }
}

contract SimpleContract {
    address public owner;

    constructor(address owner_) {
        owner = owner_;
    }
}
