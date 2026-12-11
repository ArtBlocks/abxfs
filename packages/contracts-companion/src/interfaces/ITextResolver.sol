// SPDX-License-Identifier: MIT

// @dev fixed to a specific solidity version for clarity and for more clear source code verification purposes.
pragma solidity 0.8.24;

/**
 * @title ITextResolver
 * @notice The ENSIP-5 text record read, which `EnsSubnameIssuer` encodes for `IEnsTextResolver.resolve` to answer.
 */
interface ITextResolver {
    /**
     * @notice A name's text record.
     * @param node The name's namehash.
     * @param key The text record key.
     * @return value The value, or "" when unset.
     */
    function text(bytes32 node, string calldata key) external view returns (string memory value);
}
