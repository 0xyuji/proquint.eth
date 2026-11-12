// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Script.sol";
import {Proquint} from "src/Proquint.sol";
import {UniversalResolver} from "src/Resolver.sol";
import {StakeVault} from "src/stake/StakeVault.sol";

contract ProquintDeploy is Script {
    /// @dev : Deploy
    function run() external {
        vm.startBroadcast();
        Proquint proquint = new Proquint(msg.sender);
        UniversalResolver resolver = new UniversalResolver(address(proquint));
        proquint.setDefaultResolver(address(resolver));

        // Optional stake module: set STETH_ADDRESS (and optionally STAKE_TREASURY) to enable.
        // Left unset/empty, the core runs with the feature off (`stakeVault == 0`).
        string memory stethStr = vm.envOr("STETH_ADDRESS", string(""));
        string memory treasuryStr = vm.envOr("STAKE_TREASURY", string(""));
        if (bytes(stethStr).length != 0) {
            address steth = vm.parseAddress(stethStr);
            address treasury = bytes(treasuryStr).length == 0 ? msg.sender : vm.parseAddress(treasuryStr);
            StakeVault vault = new StakeVault(steth, address(proquint), treasury);
            proquint.setStakeVault(address(vault));
        }
        vm.stopBroadcast();
    }
}
