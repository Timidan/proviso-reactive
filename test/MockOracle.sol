// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @notice Test-only Morpho oracle: one collateral token is worth one loan token when both have the same decimals.
contract MockOracle {
    function price() external pure returns (uint256) {
        return 1e36;
    }
}
