// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @notice Runs on Reactive Network and serves every ProvisoFactory it is pointed at, on any chain.
/// Watches each selector while a depositor wants it, and requests callbacks only for exits with that trigger enabled.
contract ProvisoWatcher is AbstractReactive {
    uint256 internal constant SUBMIT = uint256(keccak256("Submit(bytes4,bytes,uint256)"));
    uint256 internal constant WATCH_TRIGGERS = uint256(keccak256("WatchTriggers(address,address,uint8)"));

    bytes4 internal constant INCREASE_ABSOLUTE_CAP = bytes4(keccak256("increaseAbsoluteCap(bytes,uint256)"));
    bytes4 internal constant INCREASE_RELATIVE_CAP = bytes4(keccak256("increaseRelativeCap(bytes,uint256)"));
    bytes4 internal constant ADD_ADAPTER = bytes4(keccak256("addAdapter(address)"));
    bytes4 internal constant DECREASE_TIMELOCK = bytes4(keccak256("decreaseTimelock(bytes4,uint256)"));
    bytes32 internal constant COLLATERAL_ID = keccak256("collateralToken");

    // What an exit is told about. Matches ProvisoExit.
    uint8 internal constant COLLATERAL = 1;
    uint8 internal constant ADAPTER = 2;
    uint8 internal constant SHORTER_WAIT = 4;

    // Measured on Steakhouse High Yield USDC (Base, 22 markets): a redeem uses about 660k, a penalty exit about 1.9M.
    // One limit serves every vault; a vault with many more markets needs a higher one.
    uint64 public constant GAS = 3_000_000;

    address public immutable OWNER;
    mapping(uint256 chainId => address) public factory;
    mapping(uint256 chainId => mapping(address vault => address[])) internal _exits;

    mapping(uint256 chainId => mapping(address exit => uint8)) public triggerMask;
    mapping(uint256 chainId => mapping(address exit => uint256)) private _lastUpdate;
    mapping(uint256 chainId => mapping(address exit => mapping(uint8 kind => uint256))) private _enabledSince;
    mapping(uint256 chainId => mapping(address vault => mapping(uint8 kind => uint256))) private _listeners;

    event Watching(uint256 indexed chainId, address indexed vault, address exit);
    event Dropped(uint256 indexed chainId, address indexed vault, address exit);
    event Told(uint256 indexed chainId, address indexed vault, uint8 kind, address subject, uint256 exits);

    error NotOwner();
    error InvalidFactory();

    constructor() payable {
        OWNER = msg.sender;
    }

    /// @notice Anyone can settle watcher debt from its lREACT balance. The system contract receives the payment.
    function coverDebt() external {
        _coverDebt();
    }

    /// @notice Serve a ProvisoFactory on another chain. The factory is deployed after this contract, since every exit
    /// it creates names this contract as the only sender it takes callbacks from.
    function setFactory(uint256 chainId_, address factory_) external {
        if (msg.sender != OWNER) revert NotOwner();
        // Replacing a factory would orphan its exits' future policy and close events.
        if (chainId_ == 0 || factory_ == address(0)) revert InvalidFactory();
        if (factory[chainId_] == factory_) return;
        if (factory[chainId_] != address(0)) revert InvalidFactory();
        factory[chainId_] = factory_;
        SYSTEM.subscribe(chainId_, factory_, WATCH_TRIGGERS, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function exits(uint256 chainId_, address vault_) external view returns (address[] memory) {
        return _exits[chainId_][vault_];
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log_) external onlySystem {
        // Anything unexpected falls through: a revert is billed the same as a match.
        if (log_.topic0 == SUBMIT) return _submitted(log_);
        if (log_.topic0 != WATCH_TRIGGERS || log_.opCode != 3) return;
        uint256 chainId = log_.chainId;
        if (log_.contractAddress != factory[chainId] || log_.contractAddress == address(0)) return;
        address vault = address(uint160(log_.topic1));
        address exit = address(uint160(log_.topic2));
        // A delayed policy log must never undo a later pause or close.
        uint256 position = _position(log_);
        if (position <= _lastUpdate[chainId][exit]) return;
        _lastUpdate[chainId][exit] = position;
        uint8 mask = abi.decode(log_.data, (uint8)) & (COLLATERAL | ADAPTER | SHORTER_WAIT);
        uint8 old = triggerMask[chainId][exit];
        if (old == mask) return;
        triggerMask[chainId][exit] = mask;
        if (old == 0) _watch(chainId, vault, exit);
        if (mask == 0) _drop(chainId, vault, exit);

        for (uint8 kind = COLLATERAL; kind <= SHORTER_WAIT; kind <<= 1) {
            if ((old ^ mask) & kind == 0) continue;
            bool enabled = mask & kind != 0;
            _enabledSince[chainId][exit][kind] = enabled ? position : 0;
            if (enabled) {
                if (++_listeners[chainId][vault][kind] != 1) continue;
            } else if (--_listeners[chainId][vault][kind] != 0) continue;
            if (kind == COLLATERAL) {
                _subscribeSelector(chainId, vault, INCREASE_ABSOLUTE_CAP, enabled);
                _subscribeSelector(chainId, vault, INCREASE_RELATIVE_CAP, enabled);
            } else {
                _subscribeSelector(chainId, vault, kind == ADAPTER ? ADD_ADAPTER : DECREASE_TIMELOCK, enabled);
            }
        }
    }

    function _position(LogRecord calldata log_) internal pure returns (uint256) {
        return (log_.blockNumber << 64) | log_.logIndex;
    }

    function _watch(uint256 chainId_, address vault_, address exit_) internal {
        _exits[chainId_][vault_].push(exit_);
        emit Watching(chainId_, vault_, exit_);
    }

    function _drop(uint256 chainId_, address vault_, address exit_) internal {
        address[] storage list = _exits[chainId_][vault_];
        for (uint256 i; i < list.length; i++) {
            if (list[i] != exit_) continue;
            list[i] = list[list.length - 1];
            list.pop();
            emit Dropped(chainId_, vault_, exit_);
            return;
        }
    }

    /// @dev One subscription per selector: the node filters on topic1, so other queued changes never reach react().
    function _subscribeSelector(uint256 chainId_, address vault_, bytes4 selector_, bool on_) internal {
        uint256 topic = uint256(bytes32(selector_));
        if (on_) SYSTEM.subscribe(chainId_, vault_, SUBMIT, topic, REACTIVE_IGNORE, REACTIVE_IGNORE);
        else SYSTEM.unsubscribe(chainId_, vault_, SUBMIT, topic, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function _submitted(LogRecord calldata log_) internal {
        address[] storage list = _exits[log_.chainId][log_.contractAddress];
        if (list.length == 0) return;
        (uint8 kind, address subject, uint256 executableAt) = decode(bytes4(bytes32(log_.topic1)), log_.data);
        if (kind == 0) return;
        bytes memory payload =
            abi.encodeWithSignature("onChange(address,uint8,address,uint256)", address(0), kind, subject, executableAt);
        uint256 position = _position(log_);
        uint256 told;
        for (uint256 i; i < list.length; i++) {
            // Another depositor may already have subscribed when this exit enabled the trigger.
            uint256 since = _enabledSince[log_.chainId][list[i]][kind];
            if (since == 0 || position <= since) continue;
            ++told;
            SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({
                chainId: log_.chainId, recipient: list[i], gasLimit: GAS, payload: payload
            }));
        }
        emit Told(log_.chainId, log_.contractAddress, kind, subject, told);
    }

    /// @notice Reads a vault's Submit(selector, data, executableAt) log. Returns kind 0 for a change Proviso ignores.
    /// subject is the collateral token or the adapter; for a shorter wait it is zero.
    function decode(bytes4 selector_, bytes memory logData_)
        public
        pure
        returns (uint8 kind, address subject, uint256 executableAt)
    {
        bytes memory data;
        (data, executableAt) = abi.decode(logData_, (bytes, uint256));
        // data is the queued call. Drop its selector in place; the log's topic already carries it.
        bytes memory args;
        assembly {
            args := add(data, 4)
            mstore(args, sub(mload(data), 4))
        }
        if (selector_ == INCREASE_ABSOLUTE_CAP || selector_ == INCREASE_RELATIVE_CAP) {
            (bytes memory idData,) = abi.decode(args, (bytes, uint256));
            // A collateral cap id is abi.encode("collateralToken", token). Adapter and market ids also start with a string.
            (string memory id, address token) = abi.decode(idData, (string, address));
            if (keccak256(bytes(id)) == COLLATERAL_ID) return (COLLATERAL, token, executableAt);
        } else if (selector_ == ADD_ADAPTER) {
            return (ADAPTER, abi.decode(args, (address)), executableAt);
        } else if (selector_ == DECREASE_TIMELOCK) {
            (bytes4 target,) = abi.decode(args, (bytes4, uint256));
            if (target == INCREASE_ABSOLUTE_CAP || target == INCREASE_RELATIVE_CAP || target == ADD_ADAPTER) {
                return (SHORTER_WAIT, address(0), executableAt);
            }
        }
    }
}
