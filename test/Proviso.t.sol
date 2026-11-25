// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { Test, Vm } from "forge-std/Test.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { ProvisoWatcher } from "../src/ProvisoWatcher.sol";
import { ProvisoExit } from "../src/ProvisoExit.sol";
import { ProvisoFactory, IVaultV2Factory } from "../src/ProvisoFactory.sol";
import { LentOutVault, IVaultSetup } from "./LentOutVault.sol";
import { MockToken } from "./MockToken.sol";

/// @notice Stands in for Reactive's system contract and records the callbacks the watcher asks for.
contract MockSystem {
    address[] public recipients;
    bytes public payload;
    function subscribe(uint256, address, uint256, uint256, uint256, uint256) external {}
    function unsubscribe(uint256, address, uint256, uint256, uint256, uint256) external {}
    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory c) external {
        recipients.push(c.recipient);
        payload = c.payload;
    }
    function count() external view returns (uint256) {
        return recipients.length;
    }
}

/// Forks Base Sepolia and uses Morpho's live Vault V2 factory, adapter factory and Morpho Blue.
contract ProvisoTest is Test, LentOutVault {
    address constant SYSTEM = 0x8888888888888888888888888888888888888888;
    address constant PROXY = 0x476F44b11F5C942c58f4c8E3d0300E5710743585;
    address constant AERO = 0x3f5bF3EdAc59d650D8fDf9657a71F2f904A3a4Ee;
    uint256 constant SUBMIT = uint256(keccak256("Submit(bytes4,bytes,uint256)"));
    uint8 constant ALL = 7;
    // The Submit log К3 cbMaxxxing USDC emitted on Base on 2 Nov 2026, queuing a 5,000,000 USDC cap for AERO (tx 0x7177365f…34c9).
    bytes constant K3_SUBMIT = hex"0000000000000000000000000000000000000000000000000000000000000040000000000000000000000000000000000000000000000000000000006aec86f100000000000000000000000000000000000000000000000000000000000000e4f6f98fd500000000000000000000000000000000000000000000000000000000000000400000000000000000000000000000000000000000000000000000048c27395000000000000000000000000000000000000000000000000000000000000000008000000000000000000000000000000000000000000000000000000000000000400000000000000000000000003f5bf3edac59d650d8fdf9657a71f2f904a3a4ee000000000000000000000000000000000000000000000000000000000000000f636f6c6c61746572616c546f6b656e000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000";

    ProvisoWatcher watcher;
    ProvisoFactory factory;

    function setUp() public {
        vm.createSelectFork(vm.envOr("BASE_SEPOLIA_RPC", string("https://sepolia.base.org")));
        vm.etch(SYSTEM, address(new MockSystem()).code);
        watcher = new ProvisoWatcher();
        factory = new ProvisoFactory(IVaultV2Factory(address(VAULT_FACTORY)), PROXY, address(watcher), 0.001 ether);
        watcher.setFactory(84532, address(factory));
    }

    function _register(address vault_, address[] memory approved_, uint256 maxPenalty_) internal returns (ProvisoExit exit) {
        exit = ProvisoExit(payable(factory.register{ value: 0.001 ether }(vault_, approved_, ALL, maxPenalty_)));
        IVaultSetup(vault_).approve(address(exit), type(uint256).max);
        _react(address(factory), uint256(keccak256("Registered(address,address,address)")), uint256(uint160(vault_)), abi.encode(exit));
    }

    function _react(address from_, uint256 topic0_, uint256 topic_, bytes memory data_) internal {
        vm.prank(SYSTEM);
        watcher.react(IReactive.LogRecord(84532, from_, topic0_, 0, topic_, 0, data_, 0, 3, 0, 0, 0));
    }

    /// The whole path on a vault with idle cash: registration, the real К3 log, the callback, the redeem.
    function test_unapprovedCollateralExits() public {
        MockToken usdc = new MockToken("Test USD Coin", "tUSDC", 6);
        address vault = VAULT_FACTORY.createVaultV2(address(this), address(usdc), "idle");
        usdc.mint(address(this), 100e6);
        usdc.approve(vault, 100e6);
        IVaultSetup(vault).deposit(100e6, address(this));
        ProvisoExit exit = _register(vault, new address[](0), 0);

        vm.prank(SYSTEM);
        watcher.react(IReactive.LogRecord(84532, vault, SUBMIT, uint256(bytes32(bytes4(keccak256("increaseAbsoluteCap(bytes,uint256)")))),
            0, 0, K3_SUBMIT, 0, 2, 0, 0, 0));
        (, uint256 executableAt) = abi.decode(K3_SUBMIT, (bytes, uint256));
        assertEq(MockSystem(SYSTEM).recipients(0), address(exit));
        assertEq(MockSystem(SYSTEM).payload(), abi.encodeWithSignature("onChange(address,uint8,address,uint256)", address(0), uint8(1), AERO, executableAt));

        vm.startPrank(PROXY);
        exit.onChange(address(watcher), 1, AERO, executableAt);
        assertEq(usdc.balanceOf(address(this)), 100e6);
        // The matching relative-cap callback finds nothing left and does not revert.
        exit.onChange(address(watcher), 1, AERO, executableAt);
        // Only the watcher's callbacks are accepted.
        vm.expectRevert();
        exit.onChange(address(this), 1, AERO, executableAt);
    }

    /// The decoder against Submit logs emitted by Morpho's deployed vault code.
    function test_decodesVaultSubmits() public {
        Built memory x = _build(address(this), "decode");
        IVaultSetup v = IVaultSetup(x.vault);
        vm.recordLogs();
        v.submit(abi.encodeCall(IVaultSetup.addAdapter, (address(0xdead))));
        v.submit(abi.encodeCall(IVaultSetup.increaseAbsoluteCap, (abi.encode("collateralToken", AERO), 1e12)));
        v.submit(abi.encodeWithSignature("decreaseTimelock(bytes4,uint256)", IVaultSetup.addAdapter.selector, 1 days));
        v.submit(abi.encodeCall(IVaultSetup.increaseAbsoluteCap, (abi.encode("this", x.adapter), 2e12)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint8[4] memory kinds = [2, 1, 4, 0];
        address[4] memory subjects = [address(0xdead), AERO, address(0), address(0)];
        for (uint256 i; i < 4; i++) {
            (uint8 kind, address subject, uint256 executableAt) = watcher.decode(bytes4(logs[i].topics[1]), logs[i].data);
            assertEq(kind, kinds[i]);
            assertEq(subject, subjects[i]);
            if (kind != 4) assertEq(executableAt, block.timestamp + 3 days);
        }
    }

    /// A vault with nothing idle and its liquidity market fully borrowed: the exit pays the 1% penalty to pull cash
    /// from the other market, and a maximum penalty below the vault's leaves the deposit where it is.
    function test_lentOutVaultExitsAtPenalty() public {
        Built memory x = _build(address(this), "lent");
        address[] memory ok = new address[](2);
        (ok[0], ok[1]) = (address(x.weth), address(x.cbbtc));

        // This contract is also the borrower, so it already holds market A's 30.
        uint256 before = x.usdc.balanceOf(address(this));
        ProvisoExit cautious = _register(x.vault, ok, 0.005e18);
        vm.prank(PROXY);
        cautious.onChange(address(watcher), 1, AERO, 0);
        assertEq(x.usdc.balanceOf(address(this)), before);
        vm.prank(address(this));
        cautious.close();

        ProvisoExit exit = _register(x.vault, ok, 0.01e18);
        vm.prank(PROXY);
        uint256 gas = gasleft();
        exit.onChange(address(watcher), 1, AERO, 0);
        emit log_named_uint("penalty exit gas", gas - gasleft());
        // Market B held 70; the exit leaves a 0.1% margin for interest. The 1% penalty is paid in shares, not cash.
        assertEq(x.usdc.balanceOf(address(this)) - before, 69.93e6);

        // 50 more deposited goes to market A, the liquidity market: it now has 50 unborrowed. A shorter wait sets off
        // the exit; it takes those 50 with no penalty, less the 0.1% margin, and pays the penalty only on what is left in B.
        x.usdc.approve(x.vault, 50e6);
        IVaultSetup(x.vault).deposit(50e6, address(this));
        before = x.usdc.balanceOf(address(this));
        vm.prank(PROXY);
        exit.onChange(address(watcher), 4, address(0), 0);
        assertApproxEqAbs(x.usdc.balanceOf(address(this)) - before, 50.02e6, 0.01e6);
        // What stays is market A's borrowed 30 less the first exit's 0.7 penalty: no penalty was paid on market A's 50.
        uint256 left = ProvisoExit(payable(address(exit))).VAULT().previewRedeem(ProvisoExit(payable(address(exit))).VAULT().balanceOf(address(this)));
        assertApproxEqAbs(left, 29.35e6, 0.05e6);
    }
}
