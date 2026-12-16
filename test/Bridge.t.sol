// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Proquint} from "src/Proquint.sol";
import {Registrar} from "src/Registrar.sol";
import {LibProquint} from "src/utils/LibProquint.sol";
import {BridgeManager} from "src/bridge/l1/BridgeManager.sol";
import {OPStackAdapter} from "src/bridge/l1/OPStackAdapter.sol";
import {GenericMessengerAdapter} from "src/bridge/l1/GenericMessengerAdapter.sol";
import {L2Registry} from "src/bridge/l2/L2Registry.sol";
import {L2Bridge} from "src/bridge/l2/L2Bridge.sol";
import {IMessenger} from "src/bridge/common/IMessenger.sol";

/// @dev L2Registry's id/node owner lookups.
interface IL2OwnerById {
    function ownerOfId(bytes4 id) external view returns (address);
}

interface IL2OwnerByNode {
    function ownerOfNode(bytes32 node) external view returns (address);
}

/// @dev Records OP Stack `sendMessage` calls.
contract MockL1Messenger {
    address public lastTarget;
    bytes public lastMessage;
    uint32 public lastGasLimit;
    uint256 public lastValue;

    function sendMessage(address target, bytes calldata message, uint32 minGasLimit) external payable {
        lastTarget = target;
        lastMessage = message;
        lastGasLimit = minGasLimit;
        lastValue = msg.value;
    }
}

/// @dev Reports an arbitrary `xDomainMessageSender` and relays into an `L2Bridge`.
contract MockL2Messenger {
    address public sender;

    function setSender(address s) external {
        sender = s;
    }

    function xDomainMessageSender() external view returns (address) {
        return sender;
    }

    function relay(L2Bridge b, bytes calldata payload) external {
        b.onL1Message(payload);
    }
}

/// @dev Generic messenger: records sends and relays into an `L2Bridge`.
contract MockGenericMessenger is IMessenger {
    uint256 public lastDestChainId;
    address public lastTarget;
    bytes public lastPayload;
    uint256 public lastValue;

    function sendMessage(uint256 destChainId, address target, bytes calldata payload) external payable {
        lastDestChainId = destChainId;
        lastTarget = target;
        lastPayload = payload;
        lastValue = msg.value;
    }

    function relay(L2Bridge b, uint256 srcChainId, address srcSender, bytes calldata payload) external {
        b.onBridgeMessage(srcChainId, srcSender, payload);
    }
}

contract BridgeTest is Test {
    Proquint public registry;
    Registrar public registrar;

    address public deployer = makeAddr("deployer");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");

    bytes4 constant TEST_ID = bytes4(0x00010002);
    bytes27 constant TEST_SECRET = bytes27(uint216(42));
    uint256 constant MIN_COMMITMENT_AGE = 25 seconds;

    uint256 constant L2_CHAIN_ID = 10;
    uint32 constant MIN_GAS_LIMIT = 200_000;
    address constant L2_TARGET = address(0x1234);

    BridgeManager public manager;
    MockL1Messenger public l1Messenger;
    OPStackAdapter public opAdapter;

    function setUp() public {
        vm.warp(1_700_000_000);
        registry = new Proquint(deployer);
        registrar = Registrar(address(registry));

        vm.deal(alice, 100 ether);

        // Register TEST_ID to alice.
        bytes4 id = LibProquint.normalize(TEST_ID);
        bytes32 input = bytes32(abi.encodePacked(uint8(1), id, TEST_SECRET));
        bytes32 commitment = registrar.makeCommitment(id, TEST_SECRET, alice);
        vm.prank(alice);
        registrar.commit(commitment);
        vm.warp(block.timestamp + MIN_COMMITMENT_AGE + 1);
        vm.prank(alice);
        registrar.register{value: 1 ether}(input);

        // L1 bridge stack.
        manager = new BridgeManager(address(registry));
        l1Messenger = new MockL1Messenger();
        opAdapter = new OPStackAdapter(address(l1Messenger), address(manager));
        manager.setChain(L2_CHAIN_ID, address(opAdapter), L2_TARGET, MIN_GAS_LIMIT);
    }


    function _deployL2() internal returns (L2Registry l2Registry, MockL2Messenger l2Messenger, L2Bridge l2Bridge) {
        l2Registry = new L2Registry(deployer);
        l2Messenger = new MockL2Messenger();
        l2Bridge = new L2Bridge(deployer, address(l2Messenger), address(manager), address(l2Registry), 1);
        vm.prank(deployer);
        l2Registry.setBridge(address(l2Bridge));
    }

    // ── L1 manager ──────────────────────────────────────────────────

    function test_bridge_ownerPushesSetOwner() public {
        address recipient = address(0xBEEF);
        vm.deal(alice, 1 ether);

        // OP Stack forwards msg.value to the non-payable L2 entry point: value must be rejected.
        vm.prank(alice);
        vm.expectRevert(bytes4(keccak256("NonZeroValue()")));
        manager.bridge{value: 0.1 ether}(TEST_ID, L2_CHAIN_ID, recipient);

        vm.prank(alice);
        manager.bridge(TEST_ID, L2_CHAIN_ID, recipient);

        assertEq(l1Messenger.lastTarget(), L2_TARGET);
        assertEq(l1Messenger.lastGasLimit(), MIN_GAS_LIMIT);
        assertEq(l1Messenger.lastValue(), 0);

        // The adapter frames the payload for the L2 receiver entry point.
        assertEq(
            l1Messenger.lastMessage(),
            abi.encodeWithSelector(
                bytes4(keccak256("onL1Message(bytes)")), abi.encode(uint8(0), LibProquint.normalize(TEST_ID), recipient)
            )
        );
    }

    function test_opAdapter_revert_notManager() public {
        vm.prank(bob);
        vm.expectRevert(OPStackAdapter.Unauthorized.selector);
        opAdapter.send(L2_CHAIN_ID, L2_TARGET, MIN_GAS_LIMIT, abi.encode(uint8(0), TEST_ID, bob));
    }

    function test_genericAdapter_revert_notManager() public {
        MockGenericMessenger generic = new MockGenericMessenger();
        GenericMessengerAdapter adapter = new GenericMessengerAdapter(address(generic), address(manager));
        vm.prank(bob);
        vm.expectRevert(GenericMessengerAdapter.Unauthorized.selector);
        adapter.send(42161, L2_TARGET, 0, abi.encode(uint8(0), TEST_ID, bob));
    }

    function test_bridge_revert_notOwner() public {
        vm.prank(bob);
        vm.expectRevert(BridgeManager.Unauthorized.selector);
        manager.bridge(TEST_ID, L2_CHAIN_ID, bob);
    }

    function test_bridge_managerOwnerCanBridge() public {
        // `deployer` owns the manager but not the ID.
        assertEq(manager.owner(), address(this));
        manager.bridge(TEST_ID, L2_CHAIN_ID, alice);
    }

    function test_bridge_revert_unknownChain() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(BridgeManager.UnknownChain.selector, 999));
        manager.bridge(TEST_ID, 999, alice);
    }

    function test_bridge_revert_zeroRecipient() public {
        vm.prank(alice);
        vm.expectRevert(BridgeManager.ZeroAddress.selector);
        manager.bridge(TEST_ID, L2_CHAIN_ID, address(0));
    }

    function test_setChain_onlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(BridgeManager.Unauthorized.selector);
        manager.setChain(L2_CHAIN_ID, address(opAdapter), L2_TARGET, MIN_GAS_LIMIT);
    }

    function test_quoteBridge() public view {
        assertEq(manager.quoteBridge(TEST_ID, L2_CHAIN_ID, alice), 0);
    }

    // ── L2 receiver + registry (OP Stack) ───────────────────────────

    function test_l2_applySetOwner() public {
        L2Registry l2Registry = new L2Registry(deployer);
        MockL2Messenger l2Messenger = new MockL2Messenger();
        L2Bridge l2Bridge = new L2Bridge(deployer, address(l2Messenger), address(manager), address(l2Registry), 1);
        vm.prank(deployer);
        l2Registry.setBridge(address(l2Bridge));
        l2Messenger.setSender(address(manager));

        address recipient = address(0xCAFE);
        bytes memory payload = abi.encode(uint8(0), TEST_ID, recipient);
        l2Messenger.relay(l2Bridge, payload);

        assertEq(IL2OwnerById(address(l2Registry)).ownerOfId(TEST_ID), recipient);
        assertEq(IL2OwnerByNode(address(l2Registry)).ownerOfNode(registry.getNode(TEST_ID)), recipient);
    }

    function test_l2_revert_wrongSender() public {
        L2Registry l2Registry = new L2Registry(deployer);
        MockL2Messenger l2Messenger = new MockL2Messenger();
        L2Bridge l2Bridge = new L2Bridge(deployer, address(l2Messenger), address(manager), address(l2Registry), 1);
        vm.prank(deployer);
        l2Registry.setBridge(address(l2Bridge));
        l2Messenger.setSender(bob); // not the trusted L1 manager

        vm.expectRevert(L2Bridge.Unauthorized.selector);
        l2Messenger.relay(l2Bridge, abi.encode(uint8(0), TEST_ID, alice));
    }

    function test_l2_revert_onlyMessenger() public {
        L2Registry l2Registry = new L2Registry(deployer);
        MockL2Messenger l2Messenger = new MockL2Messenger();
        L2Bridge l2Bridge = new L2Bridge(deployer, address(l2Messenger), address(manager), address(l2Registry), 1);
        vm.prank(deployer);
        l2Registry.setBridge(address(l2Bridge));

        vm.expectRevert(L2Bridge.Unauthorized.selector);
        l2Bridge.onL1Message(abi.encode(uint8(0), TEST_ID, alice));
    }

    function test_l2_revert_badOp() public {
        L2Registry l2Registry = new L2Registry(deployer);
        MockL2Messenger l2Messenger = new MockL2Messenger();
        L2Bridge l2Bridge = new L2Bridge(deployer, address(l2Messenger), address(manager), address(l2Registry), 1);
        vm.prank(deployer);
        l2Registry.setBridge(address(l2Bridge));
        l2Messenger.setSender(address(manager));

        vm.expectRevert(L2Bridge.BadOp.selector);
        l2Messenger.relay(l2Bridge, abi.encode(uint8(7), TEST_ID, alice));
    }

    function test_l2Registry_setOwner_onlyBridge() public {
        L2Registry l2Registry = new L2Registry(deployer);
        vm.expectRevert(L2Registry.Unauthorized.selector);
        l2Registry.setOwner(TEST_ID, alice);
    }

    function test_l2Registry_setOwner_revert_zeroId() public {
        L2Registry l2Registry = new L2Registry(deployer);
        vm.prank(deployer);
        l2Registry.setBridge(address(this));
        vm.expectRevert(L2Registry.InvalidId.selector);
        l2Registry.setOwner(bytes4(0), alice);
    }

    function test_l2Registry_setOwner_revert_controlId() public {
        L2Registry l2Registry = new L2Registry(deployer);
        vm.prank(deployer);
        l2Registry.setBridge(address(this));
        vm.expectRevert(L2Registry.InvalidId.selector);
        l2Registry.setOwner(bytes4(0xffffffff), alice);
    }

    // ── Generic messenger transport ─────────────────────────────────

    function test_genericAdapter_forwardsToMessenger() public {
        MockGenericMessenger generic = new MockGenericMessenger();
        GenericMessengerAdapter adapter = new GenericMessengerAdapter(address(generic), address(manager));
        manager.setChain(42161, address(adapter), L2_TARGET, 0);

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        manager.bridge{value: 0.2 ether}(TEST_ID, 42161, alice);

        assertEq(generic.lastDestChainId(), 42161);
        assertEq(generic.lastTarget(), L2_TARGET);
        assertEq(generic.lastValue(), 0.2 ether);
        (uint8 op, bytes4 id, address to) = abi.decode(generic.lastPayload(), (uint8, bytes4, address));
        assertEq(op, 0);
        assertEq(id, LibProquint.normalize(TEST_ID));
        assertEq(to, alice);
    }

    function test_genericL2_onBridgeMessage() public {
        MockGenericMessenger generic = new MockGenericMessenger();
        L2Registry l2Registry = new L2Registry(deployer);
        L2Bridge l2Bridge = new L2Bridge(deployer, address(generic), address(manager), address(l2Registry), 1);
        vm.prank(deployer);
        l2Registry.setBridge(address(l2Bridge));

        address recipient = address(0xD00D);
        generic.relay(l2Bridge, 1, address(manager), abi.encode(uint8(0), TEST_ID, recipient));
        assertEq(IL2OwnerById(address(l2Registry)).ownerOfId(TEST_ID), recipient);

        vm.expectRevert(L2Bridge.Unauthorized.selector);
        generic.relay(l2Bridge, 1, bob, abi.encode(uint8(0), TEST_ID, bob));
    }

    function test_managerConstructor_reverts() public {
        vm.expectRevert(BridgeManager.ZeroAddress.selector);
        new BridgeManager(address(0));
        vm.expectRevert(BridgeManager.NotAContract.selector);
        new BridgeManager(alice);
    }

    function test_setChain_revert_zeroAndInvalidAdapter() public {
        vm.expectRevert(BridgeManager.ZeroAddress.selector);
        manager.setChain(1, address(0), L2_TARGET, 0);
        vm.expectRevert(BridgeManager.ZeroAddress.selector);
        manager.setChain(1, address(opAdapter), address(0), 0);
        vm.expectRevert(BridgeManager.NotAContract.selector);
        manager.setChain(1, alice, L2_TARGET, 0);
        vm.expectRevert(BridgeManager.ExtraOverflow.selector);
        manager.setChain(1, address(opAdapter), L2_TARGET, uint256(type(uint96).max) + 1);
    }

    function test_removeChain_successAndOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(BridgeManager.Unauthorized.selector);
        manager.removeChain(L2_CHAIN_ID);
        manager.removeChain(L2_CHAIN_ID);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(BridgeManager.UnknownChain.selector, L2_CHAIN_ID));
        manager.bridge(TEST_ID, L2_CHAIN_ID, alice);
        vm.expectRevert(abi.encodeWithSelector(BridgeManager.UnknownChain.selector, L2_CHAIN_ID));
        manager.quoteBridge(TEST_ID, L2_CHAIN_ID, alice);
    }

    function test_transferOwnership_successZeroAndOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert(BridgeManager.Unauthorized.selector);
        manager.transferOwnership(alice);
        vm.expectRevert(BridgeManager.ZeroAddress.selector);
        manager.transferOwnership(address(0));
        manager.transferOwnership(alice);
        assertEq(manager.owner(), alice);

        // New owner can bridge, old owner cannot.
        vm.prank(alice);
        manager.bridge(TEST_ID, L2_CHAIN_ID, alice);
        vm.expectRevert(BridgeManager.Unauthorized.selector);
        manager.bridge(TEST_ID, L2_CHAIN_ID, alice);
    }

    function test_quoteBridge_revert_zeroAndUnknown() public {
        vm.expectRevert(BridgeManager.ZeroAddress.selector);
        manager.quoteBridge(TEST_ID, L2_CHAIN_ID, address(0));
        vm.expectRevert(abi.encodeWithSelector(BridgeManager.UnknownChain.selector, 999));
        manager.quoteBridge(TEST_ID, 999, alice);
    }

    function test_bridge_normalizesCanonicalId() public {
        bytes4 raw = bytes4(0x00020001);
        bytes4 canonical = LibProquint.normalize(raw);
        manager.bridge(raw, L2_CHAIN_ID, alice);
        assertEq(
            l1Messenger.lastMessage(),
            abi.encodeWithSelector(
                bytes4(keccak256("onL1Message(bytes)")), abi.encode(uint8(0), canonical, alice)
            )
        );
    }

    function test_opAdapter_constructorAndSendEdges() public {
        vm.expectRevert(OPStackAdapter.ZeroAddress.selector);
        new OPStackAdapter(address(0), address(manager));
        vm.expectRevert(OPStackAdapter.ZeroAddress.selector);
        new OPStackAdapter(address(l1Messenger), address(0));
        vm.expectRevert(OPStackAdapter.NotAContract.selector);
        new OPStackAdapter(alice, address(manager));

        vm.deal(address(manager), 1 ether);
        vm.prank(address(manager));
        vm.expectRevert(OPStackAdapter.NonZeroValue.selector);
        opAdapter.send{value: 1}(L2_CHAIN_ID, L2_TARGET, MIN_GAS_LIMIT, "");
        vm.prank(address(manager));
        vm.expectRevert(OPStackAdapter.GasLimitOverflow.selector);
        opAdapter.send(L2_CHAIN_ID, L2_TARGET, uint256(type(uint32).max) + 1, "");
        assertEq(opAdapter.quote(L2_CHAIN_ID, L2_TARGET, MIN_GAS_LIMIT, ""), 0);
    }

    function test_genericAdapter_constructorAndQuote() public {
        MockGenericMessenger generic = new MockGenericMessenger();
        vm.expectRevert(GenericMessengerAdapter.ZeroAddress.selector);
        new GenericMessengerAdapter(address(0), address(manager));
        vm.expectRevert(GenericMessengerAdapter.ZeroAddress.selector);
        new GenericMessengerAdapter(address(generic), address(0));
        vm.expectRevert(GenericMessengerAdapter.NotAContract.selector);
        new GenericMessengerAdapter(alice, address(manager));
        GenericMessengerAdapter adapter = new GenericMessengerAdapter(address(generic), address(manager));
        assertEq(adapter.quote(1, L2_TARGET, 0, ""), 0);
    }

    function test_l2Bridge_constructorAndAdminEdges() public {
        L2Registry l2Registry = new L2Registry(deployer);
        MockL2Messenger l2Messenger = new MockL2Messenger();
        vm.expectRevert(L2Bridge.ZeroAddress.selector);
        new L2Bridge(address(0), address(l2Messenger), address(manager), address(l2Registry), 1);
        vm.expectRevert(L2Bridge.ChainIdOverflow.selector);
        new L2Bridge(deployer, address(l2Messenger), address(manager), address(l2Registry), uint256(type(uint64).max) + 1);
        vm.expectRevert(L2Bridge.NotAContract.selector);
        new L2Bridge(deployer, alice, address(manager), address(l2Registry), 1);

        L2Bridge bridge = new L2Bridge(deployer, address(l2Messenger), address(manager), address(l2Registry), 1);
        vm.prank(alice);
        vm.expectRevert(L2Bridge.Unauthorized.selector);
        bridge.setMessenger(address(l2Messenger));
        vm.startPrank(deployer);
        vm.expectRevert(L2Bridge.ZeroAddress.selector);
        bridge.setMessenger(address(0));
        vm.expectRevert(L2Bridge.NotAContract.selector);
        bridge.setMessenger(alice);
        vm.expectRevert(L2Bridge.ZeroAddress.selector);
        bridge.setL1Sender(address(0));
        vm.expectRevert(L2Bridge.ChainIdOverflow.selector);
        bridge.setL1ChainId(uint256(type(uint64).max) + 1);
        vm.expectRevert(L2Bridge.ZeroAddress.selector);
        bridge.setRegistry(address(0));
        vm.expectRevert(L2Bridge.NotAContract.selector);
        bridge.setRegistry(alice);
        vm.expectRevert(L2Bridge.ZeroAddress.selector);
        bridge.transferOwnership(address(0));
        L2Registry nextRegistry = new L2Registry(deployer);
        bridge.setRegistry(address(nextRegistry));
        assertEq(address(bridge.registry()), address(nextRegistry));
        bridge.setMessenger(address(new MockL2Messenger()));
        bridge.setL1Sender(alice);
        bridge.setL1ChainId(2);
        bridge.transferOwnership(alice);
        vm.stopPrank();
        assertEq(bridge.l1ChainId(), 2);
        assertEq(bridge.owner(), alice);
    }

    function test_l2Bridge_onBridgeMessage_reverts() public {
        MockGenericMessenger generic = new MockGenericMessenger();
        L2Registry l2Registry = new L2Registry(deployer);
        L2Bridge l2Bridge = new L2Bridge(deployer, address(generic), address(manager), address(l2Registry), 1);
        vm.prank(deployer);
        l2Registry.setBridge(address(l2Bridge));
        bytes memory payload = abi.encode(uint8(0), TEST_ID, alice);

        vm.expectRevert(L2Bridge.Unauthorized.selector);
        l2Bridge.onBridgeMessage(1, address(manager), payload); // not messenger
        vm.expectRevert(L2Bridge.Unauthorized.selector);
        generic.relay(l2Bridge, 2, address(manager), payload); // wrong chain
        vm.expectRevert(L2Bridge.Unauthorized.selector);
        generic.relay(l2Bridge, 1, alice, payload); // wrong sender

        // Correct call applies; unnormalized id is normalized at apply.
        bytes4 raw = bytes4(0x00020001);
        generic.relay(l2Bridge, 1, address(manager), abi.encode(uint8(0), raw, alice));
        assertEq(IL2OwnerById(address(l2Registry)).ownerOfId(LibProquint.normalize(raw)), alice);
    }

    function test_l2Registry_constructorAndAdminEdges() public {
        vm.expectRevert(L2Registry.ZeroAddress.selector);
        new L2Registry(address(0));
        L2Registry l2Registry = new L2Registry(deployer);
        vm.prank(alice);
        vm.expectRevert(L2Registry.Unauthorized.selector);
        l2Registry.setBridge(alice);
        vm.startPrank(deployer);
        vm.expectRevert(L2Registry.ZeroAddress.selector);
        l2Registry.setBridge(address(0));
        l2Registry.setBridge(alice);
        assertEq(l2Registry.bridge(), alice);
        vm.expectRevert(L2Registry.ZeroAddress.selector);
        l2Registry.transferOwnership(address(0));
        l2Registry.transferOwnership(bob);
        vm.stopPrank();
        assertEq(l2Registry.admin(), bob);
    }

    function test_l2Registry_setOwner_zeroAddressAndTwin() public {
        L2Registry l2Registry = new L2Registry(deployer);
        vm.prank(deployer);
        l2Registry.setBridge(address(this));
        vm.expectRevert(L2Registry.ZeroAddress.selector);
        l2Registry.setOwner(LibProquint.normalize(TEST_ID), address(0));
        vm.expectRevert(L2Registry.InvalidId.selector);
        l2Registry.setOwner(bytes4(0x00010001), alice);
        l2Registry.setOwner(TEST_ID, alice);
        assertEq(l2Registry.ownerOfId(LibProquint.normalize(TEST_ID)), alice);
        // Unknown node reads zero; ownerOfId normalizes unnormalized input.
        assertEq(l2Registry.ownerOfNode(keccak256("missing")), address(0));
        assertEq(l2Registry.ownerOfId(bytes4(0x00020001)), alice);
        assertEq(l2Registry.getNode(TEST_ID), registry.getNode(TEST_ID));
    }
}
