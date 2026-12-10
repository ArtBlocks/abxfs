// SPDX-License-Identifier: MIT

// @dev fixed to a specific solidity version for clarity and for more clear source code verification purposes.
pragma solidity 0.8.24;

import {IShortLinkRegistry} from "./interfaces/IShortLinkRegistry.sol";

/**
 * @title ShortLinkRegistry
 * @notice Short labels for ABX FS projects: `my-project` -> (chain id, org, token id). A gateway that lists this
 * registry under a parent name serves `https://my-project.<parent>.<content domain>/` as a redirect to the project's
 * own host. Nothing in ABX FS calls this contract: it is a companion an operator deploys for its own parent name, and a
 * gateway reads it only when configured to.
 *
 * Two roles. The OWNER adds and removes issuers and is the only account that can revoke or repoint a label. An ISSUER
 * can only create labels, and never one that has existed: a revoked label stays out of an issuer's reach, so a stolen
 * issuer key cannot redirect any link that was ever handed out. A project has at most one label, which also makes a
 * retried issue for the same project revert instead of creating a second label.
 *
 * A label is what a gateway can serve as one hostname label and ENSIP-15 leaves unchanged: 1-63 bytes of `a-z`, `0-9`
 * and `-`, no hyphen at either end, and not `--` as its 3rd and 4th characters.
 */
contract ShortLinkRegistry is IShortLinkRegistry {
    /**
     * Where a label points.
     * @dev slot 0: org (20 bytes) | chainId (8 bytes) | revoked (1 byte); slot 1: tokenId. A zero `chainId` means the
     * label was never issued (`_projectKey` refuses a zero chain id).
     */
    struct Link {
        address org;
        uint64 chainId;
        bool revoked;
        uint256 tokenId;
    }

    /// @inheritdoc IShortLinkRegistry
    address public owner;
    /// @inheritdoc IShortLinkRegistry
    address public pendingOwner;
    /// @inheritdoc IShortLinkRegistry
    mapping(address account => bool allowed) public isIssuer;

    mapping(bytes32 labelHash => Link link) private _links;
    /// @dev A project's label, kept after a revoke so the project cannot be issued a second one.
    mapping(bytes32 projectKey => string label) private _labels;

    /**
     * @notice Creates the registry.
     * @param owner_ The initial owner. Must be non-zero.
     */
    constructor(address owner_) {
        // input validation
        if (owner_ == address(0)) revert OwnableInvalidOwner({owner: address(0)});
        owner = owner_;
        emit OwnershipTransferred({previousOwner: address(0), newOwner: owner_});
    }

    /// @inheritdoc IShortLinkRegistry
    function transferOwnership(address newOwner) external {
        _onlyOwner();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted({previousOwner: owner, newOwner: newOwner});
    }

    /// @inheritdoc IShortLinkRegistry
    function acceptOwnership() external {
        if (msg.sender != pendingOwner || msg.sender == address(0)) {
            revert OwnableUnauthorizedAccount({account: msg.sender});
        }
        emit OwnershipTransferred({previousOwner: owner, newOwner: msg.sender});
        owner = msg.sender;
        pendingOwner = address(0);
    }

    /// @inheritdoc IShortLinkRegistry
    function setIssuer(address issuer, bool allowed) external {
        _onlyOwner();
        isIssuer[issuer] = allowed;
        emit IssuerSet({issuer: issuer, allowed: allowed});
    }

    /// @inheritdoc IShortLinkRegistry
    function issue(string calldata label, uint64 chainId, address org, uint256 tokenId) external {
        _onlyIssuer();
        // input validation
        bytes32 labelHash = _validLabelHash(label);
        if (_links[labelHash].chainId != 0) revert LabelTaken({label: label});
        bytes32 key = _projectKey({chainId: chainId, org: org, tokenId: tokenId});
        if (bytes(_labels[key]).length != 0) {
            revert ProjectHasLabel({chainId: chainId, org: org, tokenId: tokenId});
        }

        _links[labelHash] = Link({org: org, chainId: chainId, revoked: false, tokenId: tokenId});
        _labels[key] = label;
        emit LinkIssued({labelHash: labelHash, label: label, chainId: chainId, org: org, tokenId: tokenId});
    }

    /// @inheritdoc IShortLinkRegistry
    function repoint(string calldata label, uint64 chainId, address org, uint256 tokenId) external {
        _onlyOwner();
        // input validation
        bytes32 labelHash = _validLabelHash(label);
        Link storage link = _links[labelHash];
        if (link.chainId == 0) revert LabelNotIssued({label: label});
        bytes32 previousKey = _projectKey({chainId: link.chainId, org: link.org, tokenId: link.tokenId});
        bytes32 key = _projectKey({chainId: chainId, org: org, tokenId: tokenId});

        if (key != previousKey) {
            if (bytes(_labels[key]).length != 0) {
                revert ProjectHasLabel({chainId: chainId, org: org, tokenId: tokenId});
            }
            delete _labels[previousKey];
            _labels[key] = label;
        }
        link.org = org;
        link.chainId = chainId;
        link.tokenId = tokenId;
        link.revoked = false;
        emit LinkRepointed({labelHash: labelHash, label: label, chainId: chainId, org: org, tokenId: tokenId});
    }

    /// @inheritdoc IShortLinkRegistry
    function revoke(string calldata label) external {
        _onlyOwner();
        // input validation
        bytes32 labelHash = _validLabelHash(label);
        Link storage link = _links[labelHash];
        if (link.chainId == 0) revert LabelNotIssued({label: label});

        link.revoked = true;
        emit LinkRevoked({labelHash: labelHash, label: label});
    }

    /// @inheritdoc IShortLinkRegistry
    function linkOf(string calldata label) external view returns (uint64 chainId, address org, uint256 tokenId) {
        if (!_isLabel(bytes(label))) return (0, address(0), 0);
        Link storage link = _links[keccak256(bytes(label))];
        if (link.revoked) return (0, address(0), 0);
        return (link.chainId, link.org, link.tokenId);
    }

    /// @inheritdoc IShortLinkRegistry
    function labelOf(uint64 chainId, address org, uint256 tokenId) external view returns (string memory label) {
        label = _labels[keccak256(abi.encode(chainId, org, tokenId))];
        if (bytes(label).length != 0 && _links[keccak256(bytes(label))].revoked) return "";
    }

    /// @inheritdoc IShortLinkRegistry
    function available(string calldata label) external view returns (bool isAvailable) {
        return _isLabel(bytes(label)) && _links[keccak256(bytes(label))].chainId == 0;
    }

    /// @dev Reverts `OwnableUnauthorizedAccount` unless the caller is the owner.
    function _onlyOwner() internal view {
        if (msg.sender != owner) revert OwnableUnauthorizedAccount({account: msg.sender});
    }

    /// @dev Reverts `UnauthorizedIssuer` unless the caller is an issuer.
    function _onlyIssuer() internal view {
        if (!isIssuer[msg.sender]) revert UnauthorizedIssuer({account: msg.sender});
    }

    /// @dev The hash `label` is stored under. Reverts `InvalidLabel` for anything that is not a label.
    function _validLabelHash(string calldata label) internal pure returns (bytes32 labelHash) {
        if (!_isLabel(bytes(label))) revert InvalidLabel({label: label});
        return keccak256(bytes(label));
    }

    /// @dev The key a project's label is stored under. Reverts `InvalidProject` for a zero chain id or org.
    function _projectKey(uint64 chainId, address org, uint256 tokenId) internal pure returns (bytes32 key) {
        if (chainId == 0 || org == address(0)) {
            revert InvalidProject({chainId: chainId, org: org, tokenId: tokenId});
        }
        return keccak256(abi.encode(chainId, org, tokenId));
    }

    /// @dev Whether `b` is 1-63 bytes of `a-z0-9-`, with no hyphen at either end and no `--` as bytes 3 and 4.
    function _isLabel(bytes memory b) internal pure returns (bool isLabel) {
        uint256 length = b.length;
        if (length == 0 || length > 63 || b[0] == "-" || b[length - 1] == "-") return false;
        if (length >= 4 && b[2] == "-" && b[3] == "-") return false;
        for (uint256 i; i < length; ++i) {
            bytes1 c = b[i];
            if (!((c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "-")) return false;
        }
        return true;
    }
}
