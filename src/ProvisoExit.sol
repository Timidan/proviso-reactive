// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
}

interface IVaultV2 {
    function asset() external view returns (address);
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function previewRedeem(uint256 shares) external view returns (uint256);
    function redeem(uint256 shares, address receiver, address onBehalf) external returns (uint256);
    function withdraw(uint256 assets, address receiver, address onBehalf) external returns (uint256);
    function adaptersLength() external view returns (uint256);
    function adapters(uint256 index) external view returns (address);
    function forceDeallocatePenalty(address adapter) external view returns (uint256);
    function forceDeallocate(address adapter, bytes memory data, uint256 assets, address onBehalf)
        external
        returns (uint256);
}

interface IMarketAdapter {
    function morpho() external view returns (address);
    function marketIdsLength() external view returns (uint256);
    function marketIds(uint256 index) external view returns (bytes32);
    function expectedSupplyAssets(bytes32 marketId) external view returns (uint256);
}

struct MarketParams {
    address loanToken;
    address collateralToken;
    address oracle;
    address irm;
    uint256 lltv;
}

interface IMorpho {
    function idToMarketParams(bytes32 id) external view returns (MarketParams memory);
    function market(bytes32 id)
        external
        view
        returns (uint128 totalSupplyAssets, uint128, uint128 totalBorrowAssets, uint128, uint128, uint128);
}

interface IProvisoFactory {
    function close(address owner, address vault) external;
}

/// @notice One owner's guard on one Morpho Vault V2, created by ProvisoFactory on the vault's chain.
/// The watcher on Reactive Network tells it what the curator queued. If the owner's policy says so, it redeems the
/// owner's shares to the owner's own wallet. The owner approves it to spend their shares; it never holds them.
contract ProvisoExit is AbstractCallback {
    uint8 public constant COLLATERAL = 1; // a cap on a collateral token not on the approved list
    uint8 public constant ADAPTER = 2; // a new adapter not on the approved list
    uint8 public constant SHORTER_WAIT = 4; // a shorter wait on cap increases or new adapters
    uint256 internal constant WAD = 1e18;

    IVaultV2 public immutable VAULT;
    address public immutable OWNER;
    address public immutable FACTORY;
    mapping(address => bool) public approved;
    uint8 public triggers;
    uint256 public maxPenalty;

    event Approved(address indexed subject, bool approved);
    event Policy(uint8 triggers, uint256 maxPenalty);
    event Allowed(uint8 kind, address indexed subject, uint256 executableAt);
    event Exited(
        uint8 kind,
        address indexed subject,
        uint256 shares,
        uint256 assets,
        uint256 penaltyShares,
        uint256 executableAt,
        uint256 exitedAt
    );
    event ExitFailed(uint8 kind, address indexed subject, uint256 shares, uint256 executableAt, bytes reason);

    error NotOwner();

    modifier onlyOwner() {
        if (msg.sender != OWNER) revert NotOwner();
        _;
    }

    constructor(
        address callbackProxy_,
        address watcher_,
        IVaultV2 vault_,
        address owner_,
        address[] memory approved_,
        uint8 triggers_,
        uint256 maxPenalty_
    ) payable AbstractCallback(IPayable(payable(callbackProxy_)), watcher_) {
        VAULT = vault_;
        OWNER = owner_;
        FACTORY = msg.sender;
        for (uint256 i; i < approved_.length; i++) _approve(approved_[i], true);
        _policy(triggers_, maxPenalty_);
    }

    function setApproved(address subject_, bool approved_) external onlyOwner {
        _approve(subject_, approved_);
    }

    /// @param maxPenalty_ the largest forceDeallocate penalty to pay when the vault is short of cash, 1e18 = 100%.
    /// Zero still uses markets with no penalty.
    function setPolicy(uint8 triggers_, uint256 maxPenalty_) external onlyOwner {
        _policy(triggers_, maxPenalty_);
    }

    /// @notice Stop watching: the watcher drops this exit. Withdraw the ETH and revoke the share approval separately.
    function close() external onlyOwner {
        IProvisoFactory(FACTORY).close(OWNER, address(VAULT));
    }

    function withdrawEth(uint256 amount_) external onlyOwner {
        _pay(payable(OWNER), amount_);
    }

    /// @notice Settles callback debt from this contract's balance; anyone may pay to keep it running.
    function coverDebt() external {
        _coverDebt();
    }

    /// @notice Called by the callback proxy; the first argument is the requesting watcher, filled in by Reactive Network.
    function onChange(address sender_, uint8 kind_, address subject_, uint256 executableAt_)
        external
        onlyServiceProvider
        onlyCallbackSender(sender_)
    {
        if (triggers & kind_ == 0 || (kind_ != SHORTER_WAIT && approved[subject_])) {
            emit Allowed(kind_, subject_, executableAt_);
            return;
        }
        uint256 shares = _shares();
        // An absolute and a relative cap queued together arrive as two callbacks; the second finds nothing left.
        if (shares == 0) return;
        try VAULT.redeem(shares, OWNER, OWNER) returns (uint256 assets) {
            emit Exited(kind_, subject_, shares, assets, 0, executableAt_, block.timestamp);
            return;
        } catch { }
        // The vault could not pay out of idle cash or its liquidity market. Take the rest out of its other markets at
        // the vault's penalty, then withdraw what is now idle.
        uint256 penaltyShares = _forceDeallocate(VAULT.previewRedeem(shares));
        shares = _shares();
        uint256 assets = VAULT.previewRedeem(shares);
        uint256 idle = IERC20(VAULT.asset()).balanceOf(address(VAULT));
        if (assets > idle) assets = idle;
        if (assets == 0) {
            emit ExitFailed(kind_, subject_, shares, executableAt_, "");
            return;
        }
        try VAULT.withdraw(assets, OWNER, OWNER) returns (uint256 burned) {
            emit Exited(kind_, subject_, burned, assets, penaltyShares, executableAt_, block.timestamp);
        } catch (bytes memory reason) {
            emit ExitFailed(kind_, subject_, shares, executableAt_, reason);
        }
    }

    function _shares() internal view returns (uint256 shares) {
        shares = VAULT.balanceOf(OWNER);
        uint256 allowed = VAULT.allowance(OWNER, address(this));
        if (allowed < shares) shares = allowed;
    }

    /// @dev Moves up to `need_` assets, less what is already idle, from Morpho market adapters into the vault.
    /// Skips adapters whose penalty is above the owner's maximum and adapters that are not market adapters.
    function _forceDeallocate(uint256 need_) internal returns (uint256 penaltyShares) {
        uint256 idle = IERC20(VAULT.asset()).balanceOf(address(VAULT));
        if (need_ <= idle) return 0;
        need_ -= idle;
        for (uint256 i; i < VAULT.adaptersLength() && need_ > 0; i++) {
            address adapter = VAULT.adapters(i);
            uint256 penalty = VAULT.forceDeallocatePenalty(adapter);
            if (penalty > maxPenalty) continue;
            uint256 n;
            try IMarketAdapter(adapter).marketIdsLength() returns (uint256 length) {
                n = length;
            } catch {
                continue;
            }
            IMorpho morpho = IMorpho(IMarketAdapter(adapter).morpho());
            // Backwards: a market emptied by this loop is swapped out of the adapter's list.
            for (uint256 j = n; j > 0 && need_ > 0; j--) {
                bytes32 id = IMarketAdapter(adapter).marketIds(j - 1);
                (uint128 supplied,, uint128 borrowed,,,) = morpho.market(id);
                // The market's figures are from before interest accrues in this call, so leave a little margin.
                uint256 amount = supplied > borrowed ? (uint256(supplied) - borrowed) * 999 / 1000 : 0;
                uint256 held = IMarketAdapter(adapter).expectedSupplyAssets(id);
                if (amount > held) amount = held;
                // The penalty is taken from the owner's shares on top of the amount moved.
                uint256 wanted = need_ * WAD / (WAD + penalty);
                if (amount > wanted) amount = wanted;
                if (amount == 0) continue;
                try VAULT.forceDeallocate(adapter, abi.encode(morpho.idToMarketParams(id)), amount, OWNER) returns (
                    uint256 burned
                ) {
                    penaltyShares += burned;
                    need_ = need_ > amount ? need_ - amount : 0;
                } catch { }
            }
        }
    }

    function _approve(address subject_, bool approved_) internal {
        approved[subject_] = approved_;
        emit Approved(subject_, approved_);
    }

    function _policy(uint8 triggers_, uint256 maxPenalty_) internal {
        (triggers, maxPenalty) = (triggers_, maxPenalty_);
        emit Policy(triggers_, maxPenalty_);
    }
}
