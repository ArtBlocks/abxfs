// SPDX-License-Identifier: MIT

// @dev fixed to a specific solidity version for clarity and for more clear source code verification purposes.
pragma solidity 0.8.24;

/**
 * @title IEnsTextResolver
 * @notice The two calls `EnsSubnameIssuer` makes on an ENSv2 Permissioned Resolver. The resolver reads records only
 * through ENSIP-10 `resolve(name, data)`, as the Universal Resolver does: it has no `text(node, key)` of its own.
 */
interface IEnsTextResolver {
    /**
     * @notice Sets `name`'s text record `key` to `value`. The caller needs the resolver's setter role for `key`.
     * @param name The DNS-encoded name.
     * @param key The text record key.
     * @param value The value.
     */
    function setText(bytes calldata name, string calldata key, string calldata value) external;

    /**
     * @notice Answers a record read (`data`, e.g. an encoded `ITextResolver.text` call) for `name`.
     * @param name The DNS-encoded name.
     * @param data The encoded read.
     * @return result The read's ABI-encoded answer.
     */
    function resolve(bytes calldata name, bytes calldata data) external view returns (bytes memory result);
}
