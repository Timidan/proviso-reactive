// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { ProvisoWatcher } from "../src/ProvisoWatcher.sol";
import { ProvisoExit, IVaultV2 } from "../src/ProvisoExit.sol";
import { MockToken } from "./MockToken.sol";

interface IVault {
    function deposit(uint256 assets, address onBehalf) external returns (uint256);
    function approve(address spender, uint256 shares) external returns (bool);
    function balanceOf(address) external view returns (uint256);
}

interface IFactory {
    function createVaultV2(address owner, address asset, bytes32 salt) external returns (address);
}

/// @notice Records what the watcher asks Reactive Network for, in place of the system contract.
contract MockSystem {
    bytes public payload;
    address public recipient;
    function subscribe(uint256, address, uint256, uint256, uint256, uint256) external {}
    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory c) external {
        (payload, recipient) = (c.payload, c.recipient);
    }
}

/// Forks Base Sepolia and uses Morpho's live VaultV2Factory. The Submit log is the real one K3 Capital's vault emitted
/// on Base on 2 Nov 2026 when it queued a 5,000,000 USDC cap for AERO (tx 0x7177365f…34c9).
contract ProvisoTest is Test {
    address constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address constant PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    address constant AERO = 0x3f5bF3EdAc59d650D8fDf9657a71F2f904A3a4Ee;
    bytes constant K3_SUBMIT = hex"0000000000000000000000000000000000000000000000000000000000000040000000000000000000000000000000000000000000000000000000006aec86f100000000000000000000000000000000000000000000000000000000000000e4f6f98fd500000000000000000000000000000000000000000000000000000000000000400000000000000000000000000000000000000000000000000000048c27395000000000000000000000000000000000000000000000000000000000000000008000000000000000000000000000000000000000000000000000000000000000400000000000000000000000003f5bf3edac59d650d8fdf9657a71f2f904a3a4ee000000000000000000000000000000000000000000000000000000000000000f636f6c6c61746572616c546f6b656e000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000";

    function test_unapprovedCollateralCapExitsOwner() public {
        vm.createSelectFork("https://sepolia.base.org");
        vm.etch(SYSTEM, address(new MockSystem()).code);
        MockToken usdc = new MockToken("USD Coin", "USDC", 6);
        IVault vault = IVault(IFactory(0xE3a2CEbca662d99D0F279aF13a6bb8c9825D2ea0).createVaultV2(address(this), address(usdc), "test"));
        usdc.mint(address(this), 100e6);
        usdc.approve(address(vault), 100e6);
        vault.deposit(100e6, address(this));

        ProvisoWatcher watcher = new ProvisoWatcher(84532, address(vault));
        ProvisoExit exit = new ProvisoExit(PROXY, address(watcher), IVaultV2(address(vault)), new address[](0));
        watcher.setExit(address(exit));
        vault.approve(address(exit), type(uint256).max);

        vm.prank(SYSTEM);
        watcher.react(IReactive.LogRecord({
            chainId: 84532, contractAddress: address(vault), topic0: uint256(keccak256("Submit(bytes4,bytes,uint256)")),
            topic1: uint256(bytes32(bytes4(keccak256("increaseAbsoluteCap(bytes,uint256)")))), topic2: 0, topic3: 0,
            data: K3_SUBMIT, blockNumber: 0, opCode: 2, blockHash: 0, txHash: 0, logIndex: 0
        }));
        (, uint256 executableAt) = abi.decode(K3_SUBMIT, (bytes, uint256));
        assertEq(MockSystem(SYSTEM).recipient(), address(exit));
        assertEq(MockSystem(SYSTEM).payload(), abi.encodeWithSignature("onCapQueued(address,address,uint256)", address(0), AERO, executableAt));

        // Reactive Network fills in the watcher as the first argument.
        vm.startPrank(PROXY);
        exit.onCapQueued(address(watcher), AERO, executableAt);
        assertEq(vault.balanceOf(address(this)), 0);
        assertEq(usdc.balanceOf(address(this)), 100e6);
        // The matching relative-cap callback finds nothing left and does not revert.
        exit.onCapQueued(address(watcher), AERO, executableAt);
        // Only the watcher's callbacks are accepted.
        vm.expectRevert();
        exit.onCapQueued(address(this), AERO, executableAt);
    }
}
