// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Test.sol";
import {Proquint} from "src/Proquint.sol";
import {BridgeManager} from "src/bridge/l1/BridgeManager.sol";
import {OPStackAdapter} from "src/bridge/l1/OPStackAdapter.sol";
import {IL2CrossDomainMessenger} from "src/bridge/common/OPStackInterfaces.sol";
import {L2Bridge} from "src/bridge/l2/L2Bridge.sol";
import {L2Registry} from "src/bridge/l2/L2Registry.sol";

/**
 * @title BridgeForkTest
 * @notice Fork tests for the real OP Stack transport — L1 adapter framing through the
 *         canonical `L1CrossDomainMessenger`, and L2 delivery through the canonical
 *         `L2CrossDomainMessenger` predeploy, including the full send → relay → apply path.
 * @dev Skipped unless `L1_RPC_URL` (ethereum mainnet) and `L2_RPC_URL` (OP mainnet) are
 *      set — e.g. via `.env` (see `.env.example`). Plain `forge test` passes without them.
 *      Forks are created with `vm.createFork` (anvil under the hood); for live local
 *      forks use `script/anvil-forks.sh`.
 */
contract BridgeForkTest is Test {
    receive() external payable {}
    /// @dev OP mainnet `L1CrossDomainMessenger` proxy on ethereum mainnet.
    address internal constant L1_MESSENGER = 0x25ace71c97B33Cc4729CF772ae268934F7ab5fA1;
    /// @dev Canonical `L2CrossDomainMessenger` predeploy — same on every OP Stack chain.
    address internal constant L2_MESSENGER = 0x4200000000000000000000000000000000000007;
    /// @dev `event SentMessage(address indexed target, address sender, bytes message, uint256 messageNonce, uint256 gasLimit)`
    bytes32 internal constant SENT_MESSAGE = keccak256("SentMessage(address,address,bytes,uint256,uint256)");
    uint256 internal constant L2_CHAIN_ID = 10; // OP mainnet
    uint256 internal constant L1_CHAIN_ID = 1;
    uint32 internal constant MIN_GAS = 200_000;

    uint256 internal l1Fork;
    uint256 internal l2Fork;
    bool internal configured;

    Proquint internal proquint;
    BridgeManager internal manager;
    OPStackAdapter internal adapter;
    L2Registry internal l2reg;
    L2Bridge internal l2bridge;

    function setUp() public {
        string memory l1 = vm.envOr("L1_RPC_URL", string(""));
        string memory l2 = vm.envOr("L2_RPC_URL", string(""));
        configured = bytes(l1).length != 0 && bytes(l2).length != 0;
        if (!configured) return;

        l1Fork = vm.createFork(l1);
        vm.selectFork(l1Fork);
        proquint = new Proquint(address(this));
        manager = new BridgeManager(address(proquint));
        adapter = new OPStackAdapter(L1_MESSENGER, address(manager));

        l2Fork = vm.createFork(l2);
        vm.selectFork(l2Fork);
        l2reg = new L2Registry(address(this));
        l2bridge = new L2Bridge(address(this), L2_MESSENGER, address(adapter), address(l2reg), L1_CHAIN_ID);
        l2reg.setBridge(address(l2bridge));

        vm.selectFork(l1Fork);
        manager.setChain(L2_CHAIN_ID, address(adapter), address(l2bridge), MIN_GAS);
    }

    modifier onlyFork() {
        vm.skip(!configured, "set L1_RPC_URL and L2_RPC_URL (see .env.example)");
        _;
    }

    /* ─────────────────────── L1 → real messenger ────────────────────── */

    /// The adapter's `send` is only reachable through `BridgeManager.bridge`, and the
    /// real messenger emits `SentMessage` with the `onL1Message`-framed payload.
    function test_fork_L1_bridge_sendsThroughRealMessenger() public onlyFork {
        vm.selectFork(l1Fork);
        bytes4 id = bytes4(uint32(0x01020304));
        address to = address(0xBEEF);

        vm.recordLogs();
        manager.bridge(id, L2_CHAIN_ID, to);

        Vm.Log memory l = _sentMessage();
        (address sender, bytes memory message,, uint256 gasLimit) =
            abi.decode(l.data, (address, bytes, uint256, uint256));
        // The L2 trust anchor: the messenger reports the adapter as the L1 sender.
        assertEq(sender, address(adapter));
        assertEq(l.topics[1], bytes32(uint256(uint160(address(l2bridge)))));
        assertEq(gasLimit, MIN_GAS);
        // Recompute the wire format independently — not via the contracts under test.
        assertEq(message, abi.encodeWithSelector(bytes4(keccak256("onL1Message(bytes)")), abi.encode(uint8(0), id, to)));
    }

    /// A registered name's owner is authorized through `registry.ownerOfId`.
    function test_fork_L1_nameOwner_canBridge() public onlyFork {
        vm.selectFork(l1Fork);
        address alice = address(0xA11CE);
        bytes4 id = bytes4(uint32(0x10203040));
        bytes27 secret = bytes27(uint216(0x5eed));
        bytes32 cmt = proquint.makeCommitment(id, secret, alice);
        vm.deal(alice, 1 ether);

        vm.prank(alice);
        proquint.commit{value: 0.001 ether}(cmt);
        vm.warp(block.timestamp + 30);
        vm.prank(alice);
        proquint.register{value: 0.001 ether}(bytes32(abi.encodePacked(uint8(1), id, secret)));

        vm.recordLogs();
        vm.prank(alice);
        manager.bridge(id, L2_CHAIN_ID, alice);
        _sentMessage();
    }

    function test_fork_L1_bridge_revert_unauthorized() public onlyFork {
        vm.selectFork(l1Fork);
        vm.prank(address(0xBAD));
        vm.expectRevert(BridgeManager.Unauthorized.selector);
        manager.bridge(bytes4(uint32(1)), L2_CHAIN_ID, address(0xBEEF));
    }

    /// The adapter itself rejects direct sends — the L1 sender trust anchor is manager-gated.
    function test_fork_L1_adapter_send_revert_notManager() public onlyFork {
        vm.selectFork(l1Fork);
        vm.expectRevert(OPStackAdapter.Unauthorized.selector);
        adapter.send(L2_CHAIN_ID, address(l2bridge), MIN_GAS, hex"");
    }

    function test_fork_L1_adapter_send_revert_gasOverflow() public onlyFork {
        vm.selectFork(l1Fork);
        vm.expectRevert(OPStackAdapter.GasLimitOverflow.selector);
        vm.prank(address(manager));
        adapter.send(L2_CHAIN_ID, address(l2bridge), uint256(type(uint32).max) + 1, hex"");
    }

    /* ──────────────── L2 → canonical messenger predeploy ─────────────── */

    /// `xDomainMessageSender` is read from the real predeploy; mock it to the adapter.
    function test_fork_L2_onL1Message_appliesViaCanonicalMessenger() public onlyFork {
        vm.selectFork(l2Fork);
        bytes4 id = bytes4(uint32(0x01020304));
        address to = address(0xBEEF);
        _mockL1Sender(address(adapter));

        vm.prank(L2_MESSENGER);
        l2bridge.onL1Message(abi.encode(uint8(0), id, to));

        assertEq(l2reg.ownerOfId(id), to);
        assertEq(l2reg.ownerOfNode(l2reg.getNode(id)), to);
    }

    function test_fork_L2_onL1Message_revert_wrongL1Sender() public onlyFork {
        vm.selectFork(l2Fork);
        _mockL1Sender(address(0xBAD));
        vm.prank(L2_MESSENGER);
        vm.expectRevert(L2Bridge.Unauthorized.selector);
        l2bridge.onL1Message(abi.encode(uint8(0), bytes4(uint32(1)), address(0xBEEF)));
    }

    function test_fork_L2_onL1Message_revert_notMessenger() public onlyFork {
        vm.selectFork(l2Fork);
        vm.expectRevert(L2Bridge.Unauthorized.selector);
        l2bridge.onL1Message(abi.encode(uint8(0), bytes4(uint32(1)), address(0xBEEF)));
    }

    /* ─────────────────── end-to-end: real frame relayed ─────────────── */

    /// L1 captures the exact bytes the real messenger accepts for relay; L2 executes
    /// that same calldata through `onL1Message`. This is the real-transport path end
    /// to end, minus the inter-chain relay itself.
    function test_fork_endToEnd_relayedFrameApplies() public onlyFork {
        vm.selectFork(l1Fork);
        bytes4 id = bytes4(uint32(0x01020304));
        address to = address(0xBEEF);
        vm.recordLogs();
        manager.bridge(id, L2_CHAIN_ID, to);
        (, bytes memory message,,) = abi.decode(_sentMessage().data, (address, bytes, uint256, uint256));

        vm.selectFork(l2Fork);
        _mockL1Sender(address(adapter));
        vm.prank(L2_MESSENGER);
        (bool ok, bytes memory ret) = address(l2bridge).call(message);
        assertTrue(ok, string(ret));

        assertEq(l2reg.ownerOfId(id), to);
    }


    /// A lapsed name reclaimed by a new owner can bridge again; the L2 mirror follows.
    function test_fork_lifecycle_reclaim_mirrorsNewOwner() public onlyFork {
        bytes4 id = bytes4(uint32(0x10203040));
        bytes27 secret = bytes27(uint216(0x5eed));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        // L1: alice registers and bridges; apply the real frame on L2.
        vm.selectFork(l1Fork);
        vm.deal(alice, 1 ether);
        vm.deal(bob, 1 ether);
        bytes32 aliceCommitment = proquint.makeCommitment(id, secret, alice);
        vm.prank(alice);
        proquint.commit{value: 0.001 ether}(aliceCommitment);
        vm.warp(block.timestamp + 30);
        vm.prank(alice);
        proquint.register{value: 0.001 ether}(bytes32(abi.encodePacked(uint8(1), id, secret)));

        vm.recordLogs();
        vm.prank(alice);
        manager.bridge(id, L2_CHAIN_ID, alice);
        (, bytes memory firstFrame,,) = abi.decode(_sentMessage().data, (address, bytes, uint256, uint256));

        vm.selectFork(l2Fork);
        _mockL1Sender(address(adapter));
        vm.prank(L2_MESSENGER);
        (bool ok1, bytes memory ret1) = address(l2bridge).call(firstFrame);
        assertTrue(ok1, string(ret1));
        assertEq(l2reg.ownerOfId(id), alice);

        // L1: let it fully lapse; bob re-registers and bridges himself.
        vm.selectFork(l1Fork);
        uint64 exp = proquint.expiry(uint256(uint32(id)));
        // Track time locally: via_ir may cache TIMESTAMP across `vm.warp`.
        uint256 t = uint256(exp) + 400 days;
        vm.warp(t);
        bytes32 bobCommitment = proquint.makeCommitment(id, secret, bob);
        vm.prank(bob);
        proquint.commit{value: 0.001 ether}(bobCommitment);
        t += 30;
        vm.warp(t);
        vm.prank(bob);
        proquint.register{value: 0.001 ether}(bytes32(abi.encodePacked(uint8(1), id, secret)));
        assertEq(proquint.ownerOfId(id), bob);

        vm.recordLogs();
        vm.prank(bob);
        manager.bridge(id, L2_CHAIN_ID, bob);
        (, bytes memory secondFrame,,) = abi.decode(_sentMessage().data, (address, bytes, uint256, uint256));

        vm.selectFork(l2Fork);
        _mockL1Sender(address(adapter));
        vm.prank(L2_MESSENGER);
        (bool ok2, bytes memory ret2) = address(l2bridge).call(secondFrame);
        assertTrue(ok2, string(ret2));
        assertEq(l2reg.ownerOfId(id), bob, "mirror follows the reclaimed owner");
    }

    /* ────────────────────────────── helpers ─────────────────────────── */

    function _mockL1Sender(address sender) internal {
        vm.mockCall(
            L2_MESSENGER,
            abi.encodeWithSelector(IL2CrossDomainMessenger.xDomainMessageSender.selector),
            abi.encode(sender)
        );
    }

    /// The one `SentMessage` emitted by the canonical L1 messenger during `bridge`.
    function _sentMessage() internal view returns (Vm.Log memory l) {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == L1_MESSENGER && logs[i].topics[0] == SENT_MESSAGE) return logs[i];
        }
        revert("SentMessage not emitted by L1 messenger");
    }
}
