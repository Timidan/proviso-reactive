// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Script, console } from "forge-std/Script.sol";
import { LentOutVault } from "../test/LentOutVault.sol";

/// Deploys the lent-out vault from test/LentOutVault.sol on Base Sepolia and prints its addresses as KEY=value lines.
contract LentOut is Script, LentOutVault {
    function run() external {
        address me = vm.addr(vm.envUint("PRIVATE_KEY"));
        vm.startBroadcast();
        Built memory x = _build(me, keccak256(abi.encode(block.timestamp)));
        vm.stopBroadcast();
        console.log(string.concat("LENT_VAULT=", vm.toString(x.vault)));
        console.log(string.concat("LENT_ADAPTER=", vm.toString(x.adapter)));
        console.log(string.concat("LENT_USDC=", vm.toString(address(x.usdc))));
        console.log(string.concat("LENT_WETH=", vm.toString(address(x.weth))));
        console.log(string.concat("LENT_CBBTC=", vm.toString(address(x.cbbtc))));
    }
}
