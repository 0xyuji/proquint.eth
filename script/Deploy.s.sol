// SPDX-License-Identifier: WTFPL.ETH
pragma solidity ^0.8.30;

import "forge-std/Script.sol";
import {Registry} from "src/Registry.sol";
import {Registrar} from "src/Registrar.sol";
import {UniversalResolver} from "src/Resolver.sol";

contract ProquintDeploy is Script {
    /// @dev : Deploy
    function run() external {
        vm.startBroadcast();
        Registry registry = new Registry(msg.sender);
        Registrar registrar = new Registrar(msg.sender, address(registry));
        UniversalResolver resolver = new UniversalResolver(address(registry));
        registry.setRegistrar(address(registrar));
        registry.setDefaultResolver(address(resolver));
        resolver;
        vm.stopBroadcast();
    }
}
