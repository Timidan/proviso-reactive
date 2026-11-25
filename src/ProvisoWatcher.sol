// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @notice Runs on Reactive Network and serves every ProvisoFactory it is pointed at, on any chain.
/// When someone registers a vault through a factory, the watcher starts listening to that vault. When the vault's
/// curator queues a change Proviso reads, it sends each registered ProvisoExit what changed. Each exit decides.
contract ProvisoWatcher is AbstractReactive {
    uint256 internal constant SUBMIT = uint256(keccak256("Submit(bytes4,bytes,uint256)"));
    uint256 internal constant REGISTERED = uint256(keccak256("Registered(address,address,address)"));
    uint256 internal constant CLOSED = uint256(keccak256("Closed(address,address,address)"));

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
    // ponytail: one limit for every vault; a vault with many more markets needs a higher one.
    uint64 public constant GAS = 3_000_000;

    address public immutable OWNER;
    mapping(uint256 chainId => address) public factory;
    mapping(uint256 chainId => mapping(address vault => address[])) internal _exits;

    event Watching(uint256 indexed chainId, address indexed vault, address exit);
    event Dropped(uint256 indexed chainId, address indexed vault, address exit);
    event Told(uint256 indexed chainId, address indexed vault, uint8 kind, address subject, uint256 exits);

    error NotOwner();

    constructor() payable {
        OWNER = msg.sender;
    }

    /// @notice Serve a ProvisoFactory on another chain. The factory is deployed after this contract, since every exit
    /// it creates names this contract as the only sender it takes callbacks from.
    function setFactory(uint256 chainId_, address factory_) external {
        if (msg.sender != OWNER) revert NotOwner();
        factory[chainId_] = factory_;
        SYSTEM.subscribe(chainId_, factory_, REGISTERED, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(chainId_, factory_, CLOSED, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function exits(uint256 chainId_, address vault_) external view returns (address[] memory) {
        return _exits[chainId_][vault_];
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log_) external onlySystem {
        // Anything unexpected falls through: a revert is billed the same as a match.
        if (log_.topic0 == SUBMIT) return _submitted(log_);
        if (log_.contractAddress != factory[log_.chainId] || log_.contractAddress == address(0)) return;
        address vault = address(uint160(log_.topic2));
        address exit = abi.decode(log_.data, (address));
        if (log_.topic0 == REGISTERED) _watch(log_.chainId, vault, exit);
        else if (log_.topic0 == CLOSED) _drop(log_.chainId, vault, exit);
    }

    function _watch(uint256 chainId_, address vault_, address exit_) internal {
        address[] storage list = _exits[chainId_][vault_];
        list.push(exit_);
        if (list.length == 1) _subscribeVault(chainId_, vault_, true);
        emit Watching(chainId_, vault_, exit_);
    }

    function _drop(uint256 chainId_, address vault_, address exit_) internal {
        address[] storage list = _exits[chainId_][vault_];
        for (uint256 i; i < list.length; i++) {
            if (list[i] != exit_) continue;
            list[i] = list[list.length - 1];
            list.pop();
            if (list.length == 0) _subscribeVault(chainId_, vault_, false);
            emit Dropped(chainId_, vault_, exit_);
            return;
        }
    }

    /// @dev One subscription per selector: the node filters on topic1, so other queued changes never reach react().
    function _subscribeVault(uint256 chainId_, address vault_, bool on_) internal {
        bytes4[4] memory selectors = [INCREASE_ABSOLUTE_CAP, INCREASE_RELATIVE_CAP, ADD_ADAPTER, DECREASE_TIMELOCK];
        for (uint256 i; i < 4; i++) {
            uint256 topic1 = uint256(bytes32(selectors[i]));
            if (on_) SYSTEM.subscribe(chainId_, vault_, SUBMIT, topic1, REACTIVE_IGNORE, REACTIVE_IGNORE);
            else SYSTEM.unsubscribe(chainId_, vault_, SUBMIT, topic1, REACTIVE_IGNORE, REACTIVE_IGNORE);
        }
    }

    function _submitted(LogRecord calldata log_) internal {
        address[] storage list = _exits[log_.chainId][log_.contractAddress];
        if (list.length == 0) return;
        (uint8 kind, address subject, uint256 executableAt) = decode(bytes4(bytes32(log_.topic1)), log_.data);
        if (kind == 0) return;
        bytes memory payload =
            abi.encodeWithSignature("onChange(address,uint8,address,uint256)", address(0), kind, subject, executableAt);
        for (uint256 i; i < list.length; i++) {
            SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({
                chainId: log_.chainId, recipient: list[i], gasLimit: GAS, payload: payload
            }));
        }
        emit Told(log_.chainId, log_.contractAddress, kind, subject, list.length);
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
