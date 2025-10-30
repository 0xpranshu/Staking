// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import "forge-std/Script.sol";
import "../src/Staking.sol";
import "../src/TestToken.sol";

contract DeployStaking is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        
        vm.startBroadcast(deployerPrivateKey);
        
        console.log("Deploying contracts...");
        console.log("Deployer address:", vm.addr(deployerPrivateKey));
        
        // Deploy TestToken
        uint256 initialSupply = 1_000_000 ether;
        TestToken testToken = new TestToken(initialSupply);
        console.log("TestToken deployed at:", address(testToken));
        
        // Deploy Staking contract
        Staking staking = new Staking(address(testToken));
        console.log("Staking deployed at:", address(staking));
        
        // Fund staking contract with rewards
        uint256 rewardAmount = 100_000 ether;
        testToken.approve(address(staking), rewardAmount);
        staking.depositRewards(rewardAmount);
        console.log("Staking contract funded with rewards:", rewardAmount / 1 ether, "tokens");
        
        vm.stopBroadcast();
    }
}
