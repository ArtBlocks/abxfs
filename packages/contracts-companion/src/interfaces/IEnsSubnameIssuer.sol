// SPDX-License-Identifier: MIT

// @dev fixed to a specific solidity version for clarity and for more clear source code verification purposes.
pragma solidity 0.8.24;

import {IEnsTextResolver} from "./IEnsTextResolver.sol";

/**
 * @title IEnsSubnameIssuer
 * @notice Write-once ENS short links: `<label>.<parent>.eth` gets an `io.abx.fs` text record naming a project, and
 * once a name has one, nothing this contract does can change or clear it.
 */
interface IEnsSubnameIssuer {
    /// @notice `account` is not the owner (or, for `acceptOwnership`, not the pending owner).
    error OwnableUnauthorizedAccount(address account);
    /// @notice `owner` cannot own the issuer (the zero address).
    error OwnableInvalidOwner(address owner);
    /// @notice `resolver` has no code.
    error InvalidResolver(address resolver);
    /// @notice `account` is not an issuer.
    error UnauthorizedIssuer(address account);
    /// @notice `label` is not 1-63 bytes of `a-z0-9-`, with no hyphen at either end and no `--` as bytes 3 and 4.
    error InvalidLabel(string label);
    /// @notice A record needs a chain id of 1 to 10 digits and a non-zero org.
    error InvalidProject(uint64 chainId, address org, uint256 tokenId);
    /// @notice The owner has reserved `label`.
    error LabelReserved(string label);
    /// @notice `label`'s name already has an `io.abx.fs` record.
    error LabelTaken(string label);

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event IssuerSet(address indexed issuer, bool allowed);
    event ReservedSet(bytes32 indexed labelHash, string label, bool reserved);
    event SubnameIssued(
        bytes32 indexed node, string label, uint64 chainId, address indexed org, uint256 tokenId, address indexed issuer
    );

    /**
     * @notice Starts handing the owner role to `newOwner`, who takes it with `acceptOwnership`. The zero address
     * cancels a pending handover. Only callable by the owner.
     * @param newOwner The account that may accept the owner role.
     */
    function transferOwnership(address newOwner) external;

    /// @notice Takes the owner role. Only callable by the pending owner.
    function acceptOwnership() external;

    /**
     * @notice Allows or disallows `issuer` to issue names. Only callable by the owner.
     * @param issuer The account to update.
     * @param allowed Whether it may issue.
     */
    function setIssuer(address issuer, bool allowed) external;

    /**
     * @notice Reserves or releases labels, so that no issuer can issue them. Reserving does not touch a name that
     * already has a record. Only callable by the owner.
     * @param labels The labels to update; each must be a valid label.
     * @param reserved Whether they are reserved.
     */
    function setReserved(string[] calldata labels, bool reserved) external;

    /**
     * @notice Writes `<label>.<parent>.eth`'s `io.abx.fs` record, `eip155:<chainId>/erc721:<org>/<tokenId>` with the
     * org in lowercase hex. Only callable by an issuer. Reverts `LabelTaken` when the name already has a record, so
     * no issue can change a link, and a retried issue for a label it already wrote reverts instead of writing twice.
     * @param label The subname's label.
     * @param chainId The project's chain id.
     * @param org The project's org (its ABX collection).
     * @param tokenId The project's token id.
     */
    function issue(string calldata label, uint64 chainId, address org, uint256 tokenId) external;

    /// @notice The owner.
    function owner() external view returns (address);

    /// @notice The account that may accept the owner role, or the zero address.
    function pendingOwner() external view returns (address);

    /// @notice Whether `account` may issue names.
    function isIssuer(address account) external view returns (bool);

    /// @notice Whether `labelHash` (`keccak256(bytes(label))`) is reserved.
    function isReserved(bytes32 labelHash) external view returns (bool);

    /// @notice The resolver records are written to (the parent's).
    function resolver() external view returns (IEnsTextResolver);

    /// @notice The parent's namehash, `namehash("<parent>.eth")`.
    function parentNode() external view returns (bytes32);

    /// @notice The parent's label (`tinyuri` for `tinyuri.eth`).
    function parentLabel() external view returns (string memory);

    /**
     * @notice The namehash of `<label>.<parent>.eth`.
     * @param label The subname's label; not validated.
     * @return node The namehash.
     */
    function nodeOf(string calldata label) external view returns (bytes32 node);

    /**
     * @notice Whether an issuer could issue `label` now.
     * @param label The label to check.
     * @return isAvailable True when `label` is a valid, unreserved label whose name has no `io.abx.fs` record.
     */
    function available(string calldata label) external view returns (bool isAvailable);

    /**
     * @notice The record value `issue` writes for a project.
     * @param chainId The project's chain id.
     * @param org The project's org.
     * @param tokenId The project's token id.
     * @return value `eip155:<chainId>/erc721:<org>/<tokenId>`, the org in lowercase hex.
     */
    function recordValue(uint64 chainId, address org, uint256 tokenId) external pure returns (string memory value);
}
