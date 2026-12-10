// SPDX-License-Identifier: MIT

// @dev fixed to a specific solidity version for clarity and for more clear source code verification purposes.
pragma solidity 0.8.24;

/**
 * @title IShortLinkRegistry
 * @notice Short labels for ABX FS projects: `my-project` -> (chain id, org, token id).
 * An owner manages issuers and can revoke or repoint a label; an issuer can only create labels that have never existed.
 */
interface IShortLinkRegistry {
    /// @notice `account` is not the owner (or, for `acceptOwnership`, not the pending owner).
    error OwnableUnauthorizedAccount(address account);
    /// @notice `owner` cannot own the registry (the zero address).
    error OwnableInvalidOwner(address owner);
    /// @notice `account` is not an issuer.
    error UnauthorizedIssuer(address account);
    /// @notice `label` is not 1-63 bytes of `a-z0-9-`, with no hyphen at either end and no `--` as bytes 3 and 4.
    error InvalidLabel(string label);
    /// @notice A project needs a non-zero chain id and org.
    error InvalidProject(uint64 chainId, address org, uint256 tokenId);
    /// @notice `label` has been issued before (it may since have been revoked).
    error LabelTaken(string label);
    /// @notice `label` has never been issued.
    error LabelNotIssued(string label);
    /// @notice The project already has a label (it may since have been revoked).
    error ProjectHasLabel(uint64 chainId, address org, uint256 tokenId);

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event IssuerSet(address indexed issuer, bool allowed);
    event LinkIssued(bytes32 indexed labelHash, string label, uint64 chainId, address indexed org, uint256 tokenId);
    event LinkRepointed(bytes32 indexed labelHash, string label, uint64 chainId, address indexed org, uint256 tokenId);
    event LinkRevoked(bytes32 indexed labelHash, string label);

    /**
     * @notice Starts handing the owner role to `newOwner`, who takes it with `acceptOwnership`. The zero address
     * cancels a pending handover. Only callable by the owner.
     * @param newOwner The account that may accept the owner role.
     */
    function transferOwnership(address newOwner) external;

    /// @notice Takes the owner role. Only callable by the pending owner.
    function acceptOwnership() external;

    /**
     * @notice Allows or disallows `issuer` to create labels. Only callable by the owner.
     * @param issuer The account to update.
     * @param allowed Whether it may issue.
     */
    function setIssuer(address issuer, bool allowed) external;

    /**
     * @notice Creates `label` for a project. Only callable by an issuer.
     * Reverts `LabelTaken` for a label that has ever been issued, and `ProjectHasLabel` for a project that already
     * has one, so a retried issue never creates a second label.
     * @param label The label to create.
     * @param chainId The project's chain id.
     * @param org The project's org (its ABX collection).
     * @param tokenId The project's token id.
     */
    function issue(string calldata label, uint64 chainId, address org, uint256 tokenId) external;

    /**
     * @notice Points an issued label, revoked or not, at a project and makes it live. The project must have no other
     * label; the project the label pointed at before is left with none. Only callable by the owner.
     * @param label The issued label.
     * @param chainId The project's chain id.
     * @param org The project's org.
     * @param tokenId The project's token id.
     */
    function repoint(string calldata label, uint64 chainId, address org, uint256 tokenId) external;

    /**
     * @notice Takes `label` down. It stays issued: no issuer can create it again, and only `repoint` revives it.
     * Only callable by the owner.
     * @param label The issued label.
     */
    function revoke(string calldata label) external;

    /// @notice The owner.
    function owner() external view returns (address);

    /// @notice The account that may accept the owner role, or the zero address.
    function pendingOwner() external view returns (address);

    /// @notice Whether `account` may issue labels.
    function isIssuer(address account) external view returns (bool);

    /**
     * @notice The project `label` points at.
     * @param label The label to look up.
     * @return chainId The project's chain id, or zero when the label was never issued, is revoked or is not a label.
     * @return org The project's org, or the zero address in the same cases.
     * @return tokenId The project's token id, or zero in the same cases.
     */
    function linkOf(string calldata label) external view returns (uint64 chainId, address org, uint256 tokenId);

    /**
     * @notice A project's live label.
     * @param chainId The project's chain id.
     * @param org The project's org.
     * @param tokenId The project's token id.
     * @return label The label, or "" when the project has none or it is revoked.
     */
    function labelOf(uint64 chainId, address org, uint256 tokenId) external view returns (string memory label);

    /**
     * @notice Whether an issuer could create `label` now.
     * @param label The label to check.
     * @return isAvailable True when `label` is a valid label that has never been issued.
     */
    function available(string calldata label) external view returns (bool isAvailable);
}
