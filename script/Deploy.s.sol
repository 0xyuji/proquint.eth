// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Script.sol";
import {Proquint} from "src/Proquint.sol";
import {UniversalResolver} from "src/Resolver.sol";

contract ProquintDeploy is Script {
    /// @dev : Deploy
    function run() external {
        vm.startBroadcast();
        Proquint proquint = new Proquint(msg.sender);
        UniversalResolver resolver = new UniversalResolver(address(proquint));
        proquint.setDefaultResolver(address(resolver));

        vm.stopBroadcast();
    }
}
