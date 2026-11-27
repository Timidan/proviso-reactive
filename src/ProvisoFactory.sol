// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ProvisoExit, IVaultV2 } from "./ProvisoExit.sol";

interface IVaultV2Factory {
    function isVaultV2(address) external view returns (bool);
}

/// @notice One per chain. Anyone registers a Morpho Vault V2 they hold here and gets their own ProvisoExit, funded with
/// the ETH they send, which pays for the callbacks it receives. The watcher on Reactive Network listens to these events.
contract ProvisoFactory {
    IVaultV2Factory public immutable MORPHO_FACTORY;
    address public immutable CALLBACK_PROXY;
    address public immutable WATCHER;
    /// @notice The least ETH a registration must bring for its callbacks. Without it, anyone could register empty exits
    /// on a popular vault and make the watcher loop over them on every change.
    uint256 public immutable MIN_FUNDING;
    mapping(address owner => mapping(address vault => address)) public exitOf;
    mapping(address exit => bool) private _closed;

    event WatchTriggers(address indexed vault, address indexed exit, uint8 triggers);
    event Registered(address indexed owner, address indexed vault, address exit);
    event Closed(address indexed owner, address indexed vault, address exit);

    error NotVaultV2();
    error AlreadyRegistered(address exit);
    error NotExit();
    error Underfunded(uint256 minimum);

    constructor(IVaultV2Factory morphoFactory_, address callbackProxy_, address watcher_, uint256 minFunding_) {
        MORPHO_FACTORY = morphoFactory_;
        CALLBACK_PROXY = callbackProxy_;
        WATCHER = watcher_;
        MIN_FUNDING = minFunding_;
    }

    /// @notice After this, approve the returned exit to spend your vault shares.
    function register(address vault_, address[] calldata approved_, uint8 triggers_, uint256 maxPenalty_)
        external
        payable
        returns (address exit)
    {
        // Only vaults Morpho's own factory created: anything else could emit fake changes on demand.
        if (!MORPHO_FACTORY.isVaultV2(vault_)) revert NotVaultV2();
        if (msg.value < MIN_FUNDING) revert Underfunded(MIN_FUNDING);
        if (exitOf[msg.sender][vault_] != address(0)) revert AlreadyRegistered(exitOf[msg.sender][vault_]);
        exit = address(
            new ProvisoExit{ value: msg.value }(
                CALLBACK_PROXY, WATCHER, IVaultV2(vault_), msg.sender, approved_, triggers_, maxPenalty_
            )
        );
        exitOf[msg.sender][vault_] = exit;
        emit Registered(msg.sender, vault_, exit);
        emit WatchTriggers(vault_, exit, triggers_);
    }

    /// @notice Relay a policy update from the owner's current exit to Reactive.
    function publishTriggers(address owner_, address vault_, uint8 triggers_) external {
        if (msg.sender != exitOf[owner_][vault_]) revert NotExit();
        emit WatchTriggers(vault_, msg.sender, triggers_);
    }

    /// @notice A retired exit can repeat its removal notice if the watcher missed it.
    function close(address owner_, address vault_) external {
        if (!_closed[msg.sender]) {
            if (msg.sender != exitOf[owner_][vault_]) revert NotExit();
            delete exitOf[owner_][vault_];
            _closed[msg.sender] = true;
            emit Closed(owner_, vault_, msg.sender);
        }
        emit WatchTriggers(vault_, msg.sender, 0);
    }
}
