// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { MockToken } from "./MockToken.sol";
import { MockOracle } from "./MockOracle.sol";
import { MarketParams } from "../src/ProvisoExit.sol";

interface IMorphoBlue {
    function createMarket(MarketParams memory) external;
    function supplyCollateral(MarketParams memory, uint256 assets, address onBehalf, bytes memory data) external;
    function borrow(MarketParams memory, uint256 assets, uint256 shares, address onBehalf, address receiver)
        external
        returns (uint256, uint256);
}

interface IVaultSetup {
    function setCurator(address) external;
    function submit(bytes calldata) external;
    function addAdapter(address) external;
    function setIsAllocator(address, bool) external;
    function increaseAbsoluteCap(bytes memory, uint256) external;
    function increaseRelativeCap(bytes memory, uint256) external;
    function increaseTimelock(bytes4, uint256) external;
    function setForceDeallocatePenalty(address, uint256) external;
    function setLiquidityAdapterAndData(address, bytes memory) external;
    function allocate(address, bytes memory, uint256) external;
    function deposit(uint256, address) external returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IVaultV2Factory {
    function createVaultV2(address owner, address asset, bytes32 salt) external returns (address);
}

interface IAdapterFactory {
    function createMorphoMarketV1AdapterV2(address parentVault) external returns (address);
}

/// @notice Builds a Morpho Vault V2 on Base Sepolia whose cash is lent out, the case a plain redeem cannot exit:
/// 100 tUSDC deposited, 30 in market A (its liquidity market, then borrowed in full) and 70 in market B, a 1%
/// forceDeallocate penalty, and the vault's 3-day wait on cap increases and new adapters.
/// Used by the fork test and by script/LentOut.s.sol, so the test checks exactly what gets deployed.
abstract contract LentOutVault {
    IMorphoBlue constant MORPHO = IMorphoBlue(0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb);
    address constant IRM = 0x46415998764C29aB2a25CbeA6254146D50D22687;
    IVaultV2Factory constant VAULT_FACTORY = IVaultV2Factory(0xE3a2CEbca662d99D0F279aF13a6bb8c9825D2ea0);
    IAdapterFactory constant ADAPTER_FACTORY = IAdapterFactory(0xa24674Cc2c603FBA8AE6b442E3dB05f3dDaAa3D5);

    struct Built {
        address vault;
        address adapter;
        MockToken usdc;
        MockToken weth;
        MockToken cbbtc;
        MarketParams a;
        MarketParams b;
    }

    /// @param me_ the address calls come from: the test contract, or the deployer when broadcast.
    function _build(address me_, bytes32 salt_) internal returns (Built memory x) {
        x.usdc = new MockToken("Test USD Coin", "tUSDC", 6);
        x.weth = new MockToken("Test Wrapped Ether", "tWETH", 6);
        x.cbbtc = new MockToken("Test Coinbase BTC", "tcbBTC", 6);
        address oracle = address(new MockOracle());
        x.a = MarketParams(address(x.usdc), address(x.weth), oracle, IRM, 0.86e18);
        x.b = MarketParams(address(x.usdc), address(x.cbbtc), oracle, IRM, 0.86e18);
        MORPHO.createMarket(x.a);
        MORPHO.createMarket(x.b);

        IVaultSetup v = IVaultSetup(VAULT_FACTORY.createVaultV2(me_, address(x.usdc), salt_));
        x.vault = address(v);
        x.adapter = ADAPTER_FACTORY.createMorphoMarketV1AdapterV2(x.vault);
        v.setCurator(me_);
        // A new vault has no waits, so each of these is submitted and applied at once.
        _now(v, abi.encodeCall(IVaultSetup.addAdapter, (x.adapter)));
        _now(v, abi.encodeCall(IVaultSetup.setIsAllocator, (me_, true)));
        _now(v, abi.encodeCall(IVaultSetup.setForceDeallocatePenalty, (x.adapter, 0.01e18)));
        _cap(v, abi.encode("this", x.adapter));
        _cap(v, abi.encode("collateralToken", x.weth));
        _cap(v, abi.encode("collateralToken", x.cbbtc));
        _cap(v, abi.encode("this/marketParams", x.adapter, x.a));
        _cap(v, abi.encode("this/marketParams", x.adapter, x.b));
        // Then the waits Steakhouse High Yield USDC has on Base: 3 days.
        _now(v, abi.encodeCall(IVaultSetup.increaseTimelock, (IVaultSetup.increaseAbsoluteCap.selector, 3 days)));
        _now(v, abi.encodeCall(IVaultSetup.increaseTimelock, (IVaultSetup.increaseRelativeCap.selector, 3 days)));
        _now(v, abi.encodeCall(IVaultSetup.increaseTimelock, (IVaultSetup.addAdapter.selector, 3 days)));

        x.usdc.mint(me_, 100e6);
        x.usdc.approve(x.vault, 100e6);
        v.deposit(100e6, me_);
        v.allocate(x.adapter, abi.encode(x.a), 30e6);
        v.allocate(x.adapter, abi.encode(x.b), 70e6);
        v.setLiquidityAdapterAndData(x.adapter, abi.encode(x.a));

        // A borrower takes all of market A.
        x.weth.mint(me_, 100e6);
        x.weth.approve(address(MORPHO), 100e6);
        MORPHO.supplyCollateral(x.a, 100e6, me_, "");
        MORPHO.borrow(x.a, 30e6, 0, me_, me_);
    }

    function _now(IVaultSetup v_, bytes memory call_) private {
        v_.submit(call_);
        (bool ok, bytes memory reason) = address(v_).call(call_);
        if (!ok) assembly { revert(add(reason, 32), mload(reason)) }
    }

    function _cap(IVaultSetup v_, bytes memory id_) private {
        _now(v_, abi.encodeCall(IVaultSetup.increaseAbsoluteCap, (id_, 1_000_000e6)));
        _now(v_, abi.encodeCall(IVaultSetup.increaseRelativeCap, (id_, 1e18)));
    }
}
