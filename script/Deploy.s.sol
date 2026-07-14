// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {Dues} from "../src/Dues.sol";

contract Deploy is Script {
    function run() external {
        vm.startBroadcast();
        Dues dues = new Dues();
        console.log("Dues deployed at:", address(dues));
        vm.stopBroadcast();
    }
}
