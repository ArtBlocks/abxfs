// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @title ShortLinkRegistry
/// @notice Short labels for ABX FS projects: `my-project` -> (chain id, org, token id). A gateway that lists this
///         registry under a parent name serves `https://my-project.<parent>.<content domain>/` as a redirect to the
///         project's own host. Nothing in ABX FS calls this contract: it is a companion an operator deploys for its
///         own parent name, and a gateway reads it only when configured to.
///
///         Two roles. The OWNER adds and removes issuers and is the only account that can revoke or repoint a label.
///         An ISSUER can only create labels, and never one that has existed: a revoked label stays out of an issuer's
///         reach, so a stolen issuer key cannot redirect any link that was ever handed out. A project has at most one
///         label, which also makes a retried issue for the same project revert instead of minting a second label.
///
///         A label is what a gateway can serve as one hostname label and ENSIP-15 leaves unchanged: 1-63 bytes of
///         `a-z`, `0-9` and `-`, no hyphen at either end, and not `--` as its 3rd and 4th characters.
contract ShortLinkRegistry {
    struct Link {
        address org;
        uint64 chainId;
        bool revoked;
        uint256 tokenId;
    }

    error NotOwner();
    error NotPendingOwner();
    error NotIssuer();
    error InvalidLabel();
    error InvalidProject();
    error LabelTaken();
    error LabelNotIssued();
    error ProjectHasLabel();

    event OwnershipTransferStarted(address indexed previousOwner, address indexed newOwner);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event IssuerSet(address indexed issuer, bool allowed);
    event LinkIssued(bytes32 indexed labelHash, string label, uint64 chainId, address indexed org, uint256 tokenId);
    event LinkRepointed(bytes32 indexed labelHash, string label, uint64 chainId, address indexed org, uint256 tokenId);
    event LinkRevoked(bytes32 indexed labelHash, string label);

    address public owner;
    address public pendingOwner;
    mapping(address => bool) public isIssuer;

    mapping(bytes32 labelHash => Link) private _links;
    /// A project's label, kept after a revoke so the project cannot be issued a second one.
    mapping(bytes32 projectKey => string) private _labels;

    constructor(address initialOwner) {
        if (initialOwner == address(0)) revert NotOwner();
        owner = initialOwner;
        emit OwnershipTransferred(address(0), initialOwner);
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    // ---------------------------------------------------------------- roles

    /// @notice Starts handing the owner role to `newOwner`, who takes it with `acceptOwnership`. Zero cancels.
    function transferOwnership(address newOwner) external onlyOwner {
        pendingOwner = newOwner;
        emit OwnershipTransferStarted(owner, newOwner);
    }

    function acceptOwnership() external {
        if (msg.sender != pendingOwner || msg.sender == address(0)) revert NotPendingOwner();
        emit OwnershipTransferred(owner, msg.sender);
        owner = msg.sender;
        pendingOwner = address(0);
    }

    function setIssuer(address issuer, bool allowed) external onlyOwner {
        isIssuer[issuer] = allowed;
        emit IssuerSet(issuer, allowed);
    }

    // ---------------------------------------------------------------- writes

    /// @notice Creates `label` for a project. Reverts `LabelTaken` for a label that has ever been issued, and
    ///         `ProjectHasLabel` for a project that already has one.
    function issue(string calldata label, uint64 chainId, address org, uint256 tokenId) external {
        if (!isIssuer[msg.sender]) revert NotIssuer();
        bytes32 h = _validLabelHash(label);
        if (_links[h].chainId != 0) revert LabelTaken();
        bytes32 key = _projectKey(chainId, org, tokenId);
        if (bytes(_labels[key]).length != 0) revert ProjectHasLabel();
        _links[h] = Link({org: org, chainId: chainId, revoked: false, tokenId: tokenId});
        _labels[key] = label;
        emit LinkIssued(h, label, chainId, org, tokenId);
    }

    /// @notice Points an issued label (revoked or not) at a project, and makes it live. The project must have no other
    ///         label; the project it pointed at before is left with none.
    function repoint(string calldata label, uint64 chainId, address org, uint256 tokenId) external onlyOwner {
        bytes32 h = _validLabelHash(label);
        Link storage link = _links[h];
        if (link.chainId == 0) revert LabelNotIssued();
        bytes32 previous = _projectKey(link.chainId, link.org, link.tokenId);
        bytes32 key = _projectKey(chainId, org, tokenId);
        if (key != previous) {
            if (bytes(_labels[key]).length != 0) revert ProjectHasLabel();
            delete _labels[previous];
            _labels[key] = label;
        }
        link.org = org;
        link.chainId = chainId;
        link.tokenId = tokenId;
        link.revoked = false;
        emit LinkRepointed(h, label, chainId, org, tokenId);
    }

    /// @notice Takes `label` down. It stays issued: no issuer can create it again, and only `repoint` revives it.
    function revoke(string calldata label) external onlyOwner {
        bytes32 h = _validLabelHash(label);
        Link storage link = _links[h];
        if (link.chainId == 0) revert LabelNotIssued();
        link.revoked = true;
        emit LinkRevoked(h, label);
    }

    // ---------------------------------------------------------------- reads

    /// @notice The project `label` points at, or all zeros when it was never issued, is revoked or is not a label.
    function linkOf(string calldata label) external view returns (uint64 chainId, address org, uint256 tokenId) {
        if (!_isLabel(bytes(label))) return (0, address(0), 0);
        Link storage link = _links[keccak256(bytes(label))];
        if (link.revoked) return (0, address(0), 0);
        return (link.chainId, link.org, link.tokenId);
    }

    /// @notice The live label of a project, or "" when it has none or it is revoked.
    function labelOf(uint64 chainId, address org, uint256 tokenId) external view returns (string memory label) {
        label = _labels[keccak256(abi.encode(chainId, org, tokenId))];
        if (bytes(label).length != 0 && _links[keccak256(bytes(label))].revoked) return "";
    }

    /// @notice Whether an issuer could create `label` now: it is a label and has never been issued.
    function available(string calldata label) external view returns (bool) {
        return _isLabel(bytes(label)) && _links[keccak256(bytes(label))].chainId == 0;
    }

    // ---------------------------------------------------------------- internals

    function _validLabelHash(string calldata label) private pure returns (bytes32) {
        if (!_isLabel(bytes(label))) revert InvalidLabel();
        return keccak256(bytes(label));
    }

    function _projectKey(uint64 chainId, address org, uint256 tokenId) private pure returns (bytes32) {
        if (chainId == 0 || org == address(0)) revert InvalidProject();
        return keccak256(abi.encode(chainId, org, tokenId));
    }

    function _isLabel(bytes memory b) private pure returns (bool) {
        uint256 n = b.length;
        if (n == 0 || n > 63 || b[0] == "-" || b[n - 1] == "-") return false;
        if (n >= 4 && b[2] == "-" && b[3] == "-") return false;
        for (uint256 i; i < n; ++i) {
            bytes1 c = b[i];
            if (!((c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "-")) return false;
        }
        return true;
    }
}
