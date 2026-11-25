// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test } from "forge-std/Test.sol";
import { ProvisoWatcher } from "../src/ProvisoWatcher.sol";
import { ProvisoExit, IVaultV2, IERC20 } from "../src/ProvisoExit.sol";
import { ProvisoFactory, IVaultV2Factory } from "../src/ProvisoFactory.sol";
import { MockSystem } from "./Proviso.t.sol";

interface IDeposit {
    function deposit(uint256, address) external returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// Forks Base mainnet: the exit against Steakhouse High Yield USDC, the vault it will watch for real, with its one
/// market adapter across 22 markets.
contract MainnetTest is Test {
    address constant VAULT = 0xbeeff7aE5E00Aae3Db302e4B0d8C883810a58100;
    address constant USDC = 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913;
    address constant PROXY = 0xCc780DdE33f56f55dE778D42c930959374a4a068;
    address constant OWNER = address(0xB0B);

    ProvisoWatcher watcher;
    ProvisoExit exit;

    function setUp() public {
        vm.createSelectFork(vm.envOr("BASE_RPC", string("https://mainnet.base.org")));
        vm.etch(0x8888888888888888888888888888888888888888, address(new MockSystem()).code);
        watcher = new ProvisoWatcher();
        ProvisoFactory factory =
            new ProvisoFactory(IVaultV2Factory(0x4501125508079A99ebBebCE205DeC9593C2b5857), PROXY, address(watcher), 0.001 ether);
        deal(USDC, OWNER, 1000e6);
        vm.deal(OWNER, 1 ether);
        vm.startPrank(OWNER);
        IDeposit(USDC).approve(VAULT, 1000e6);
        IDeposit(VAULT).deposit(1000e6, OWNER);
        exit = ProvisoExit(payable(factory.register{ value: 0.001 ether }(VAULT, new address[](0), 7, 0.01e18)));
        IDeposit(VAULT).approve(address(exit), type(uint256).max);
        vm.stopPrank();
    }

    function test_redeemsFromSteakhouse() public {
        vm.prank(PROXY);
        uint256 gas = gasleft();
        exit.onChange(address(watcher), 1, address(0xA), 0);
        emit log_named_uint("redeem gas", gas - gasleft());
        assertApproxEqAbs(IERC20(USDC).balanceOf(OWNER), 1000e6, 1);
    }

    /// With the plain redeem failing and no liquidity market to take from, the exit pulls from Steakhouse's real
    /// markets at its 0.001% penalty.
    function test_penaltyExitThroughSteakhouseMarkets() public {
        vm.mockCallRevert(VAULT, abi.encodeWithSelector(IVaultV2.redeem.selector), "");
        vm.mockCall(VAULT, abi.encodeWithSelector(IVaultV2.liquidityAdapter.selector), abi.encode(address(0)));
        vm.prank(PROXY);
        uint256 gas = gasleft();
        exit.onChange(address(watcher), 1, address(0xA), 0);
        emit log_named_uint("penalty exit gas", gas - gasleft());
        assertApproxEqRel(IERC20(USDC).balanceOf(OWNER), 1000e6, 0.002e18);
    }
}
