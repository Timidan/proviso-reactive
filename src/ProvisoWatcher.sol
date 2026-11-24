// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import { ISystemContract } from "@reactive/src/interfaces/ISystemContract.sol";
import { IReactive } from "@reactive/src/interfaces/IReactive.sol";
import { AbstractReactive } from "@reactive/src/base/AbstractReactive.sol";

/// @notice Runs on Reactive Network. Watches one Morpho Vault V2 for a queued collateral cap increase and tells the
/// owner's ProvisoExit on the vault's chain which token it is. ProvisoExit decides whether to leave.
contract ProvisoWatcher is AbstractReactive {
    // Submit(bytes4 indexed selector, bytes data, uint256 executableAt)
    uint256 internal constant SUBMIT = uint256(keccak256("Submit(bytes4,bytes,uint256)"));
    bytes4 internal constant INCREASE_ABSOLUTE_CAP = bytes4(keccak256("increaseAbsoluteCap(bytes,uint256)"));
    bytes4 internal constant INCREASE_RELATIVE_CAP = bytes4(keccak256("increaseRelativeCap(bytes,uint256)"));
    bytes32 internal constant COLLATERAL = keccak256("collateralToken");
    uint64 internal constant GAS = 1_000_000;

    uint256 public immutable CHAIN_ID;
    address public immutable VAULT;
    address public immutable OWNER;
    address public exit;

    error NotOwner();

    constructor(uint256 chainId_, address vault_) payable {
        CHAIN_ID = chainId_;
        VAULT = vault_;
        OWNER = msg.sender;
        // Only the two cap-increase selectors reach react(): the node filters on topic1.
        SYSTEM.subscribe(chainId_, vault_, SUBMIT, uint256(bytes32(INCREASE_ABSOLUTE_CAP)), REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(chainId_, vault_, SUBMIT, uint256(bytes32(INCREASE_RELATIVE_CAP)), REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    /// @notice ProvisoExit is deployed after this contract, since it must name this contract as its callback sender.
    function setExit(address exit_) external {
        if (msg.sender != OWNER) revert NotOwner();
        exit = exit_;
    }

    /// @inheritdoc IReactive
    function react(LogRecord calldata log_) external onlySystem {
        // Anything unexpected falls through: a revert is billed the same as a match.
        if (log_.topic0 != SUBMIT || log_.contractAddress != VAULT || log_.chainId != CHAIN_ID || exit == address(0)) return;
        (bytes memory data, uint256 executableAt) = abi.decode(log_.data, (bytes, uint256));
        // data is the queued call: selector, then abi.encode(bytes idData, uint256 cap). Drop the selector in place.
        bytes memory args;
        assembly {
            args := add(data, 4)
            mstore(args, sub(mload(data), 4))
        }
        (bytes memory idData,) = abi.decode(args, (bytes, uint256));
        // A collateral cap id is abi.encode("collateralToken", token). Adapter and market ids also start with a string.
        (string memory kind, address token) = abi.decode(idData, (string, address));
        if (keccak256(bytes(kind)) != COLLATERAL) return;
        SYSTEM.requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0({
            chainId: CHAIN_ID,
            recipient: exit,
            gasLimit: GAS,
            payload: abi.encodeWithSignature("onCapQueued(address,address,uint256)", address(0), token, executableAt)
        }));
    }
}
