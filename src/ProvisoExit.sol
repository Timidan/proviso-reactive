// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { IPayable } from "@reactive/src/interfaces/IPayable.sol";
import { AbstractCallback } from "@reactive/src/base/AbstractCallback.sol";

interface IVaultV2 {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function redeem(uint256 shares, address receiver, address onBehalf) external returns (uint256);
}

/// @notice Lives on the vault's chain. Holds the owner's approved collateral list. When the watcher reports a queued
/// cap increase on a token not on the list, it redeems the owner's shares to the owner's own wallet.
/// The owner approves this contract to spend their vault shares; it never holds them or the assets.
contract ProvisoExit is AbstractCallback {
    IVaultV2 public immutable VAULT;
    address public immutable OWNER;
    mapping(address => bool) public approved;

    event Approved(address indexed token, bool approved);
    event Allowed(address indexed token, uint256 executableAt);
    event Exited(address indexed token, uint256 shares, uint256 assets, uint256 executableAt, uint256 exitedAt);
    event ExitFailed(address indexed token, uint256 shares, uint256 executableAt, bytes reason);

    error NotOwner();

    constructor(address callbackProxy_, address watcher_, IVaultV2 vault_, address[] memory approved_)
        payable
        AbstractCallback(IPayable(payable(callbackProxy_)), watcher_)
    {
        VAULT = vault_;
        OWNER = msg.sender;
        for (uint256 i; i < approved_.length; i++) _approve(approved_[i], true);
    }

    function setApproved(address token_, bool approved_) external {
        if (msg.sender != OWNER) revert NotOwner();
        _approve(token_, approved_);
    }

    /// @notice Called by the callback proxy; the first argument is the requesting watcher, filled in by Reactive Network.
    function onCapQueued(address sender_, address token_, uint256 executableAt_)
        external
        onlyServiceProvider
        onlyCallbackSender(sender_)
    {
        if (approved[token_]) {
            emit Allowed(token_, executableAt_);
            return;
        }
        uint256 shares = VAULT.balanceOf(OWNER);
        uint256 allowed = VAULT.allowance(OWNER, address(this));
        if (allowed < shares) shares = allowed;
        // An absolute and a relative cap queued together arrive as two callbacks; the second finds nothing left.
        if (shares == 0) return;
        try VAULT.redeem(shares, OWNER, OWNER) returns (uint256 assets) {
            emit Exited(token_, shares, assets, executableAt_, block.timestamp);
        } catch (bytes memory reason) {
            // ponytail: a vault with too little idle liquidity lands here; forceDeallocate would get out at a penalty.
            emit ExitFailed(token_, shares, executableAt_, reason);
        }
    }

    /// @notice Settles callback debt from this contract's balance; anyone may pay to keep it running.
    function coverDebt() external {
        _coverDebt();
    }

    function _approve(address token_, bool approved_) internal {
        approved[token_] = approved_;
        emit Approved(token_, approved_);
    }
}
