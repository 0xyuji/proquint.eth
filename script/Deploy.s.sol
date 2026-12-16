// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Script.sol";
import {Proquint} from "src/Proquint.sol";
import {NodeIndex} from "src/NodeIndex.sol";
import {UniversalResolver} from "src/Resolver.sol";

contract ProquintDeploy is Script {
    /// @dev : Deploy
    function run() external {
        vm.startBroadcast();
        Proquint proquint = new Proquint(msg.sender);
        // Dynamic difficulty is opt-in: equal base/max keeps the static 12-bit policy.
        proquint.setCommitmentDifficulty(12, 12);
        NodeIndex index = new NodeIndex(address(proquint));
        UniversalResolver resolver = new UniversalResolver(address(index));
        proquint.setDefaultResolver(address(resolver));

        vm.stopBroadcast();
    }
}
