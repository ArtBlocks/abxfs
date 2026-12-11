// SPDX-License-Identifier: MIT

// @dev fixed to a specific solidity version for clarity and for more clear source code verification purposes.
pragma solidity 0.8.24;

import {LibString} from "solady/utils/LibString.sol";

import {IEnsSubnameIssuer} from "./interfaces/IEnsSubnameIssuer.sol";

/// @dev The two calls this contract makes on an ENSv2 Permissioned Resolver. It reads records only through ENSIP-10
///      `resolve(name, data)`, as the Universal Resolver does: it has no `text(node, key)` of its own.
interface IEnsTextResolver {
    function setText(bytes calldata name, string calldata key, string calldata value) external;
    function resolve(bytes calldata name, bytes calldata data) external view returns (bytes memory);
}

/// @dev The ENSIP-5 read `resolve` is asked to answer.
interface ITextResolver {
    function text(bytes32 node, string calldata key) external view returns (string memory);
}

/**
 * @title EnsSubnameIssuer
 * @notice Write-once ENS short links under one parent name. An ABX FS gateway that lists the parent redirects
 * `https://<label>.<parent>.<content domain>/` to the project `<label>.<parent>.eth`'s `io.abx.fs` record names. Nothing
 * in ABX FS calls this contract: it is a companion a parent's owner deploys to hand out such links.
 *
 * The parent's resolver (an ENSv2 Permissioned Resolver) grants this contract the setter role for the `io.abx.fs` text
 * key, and no account needs it otherwise. An ISSUER, typically a key on a server, can then write a subname's record
 * only when the name has none, so a stolen issuer key can claim unused labels but cannot change a link anyone was
 * given. The OWNER adds and removes issuers and reserves labels. Neither role can change or clear a record through this
 * contract; whoever holds the resolver's own roles still can, directly on the resolver.
 *
 * A label is what a gateway can serve as one hostname label and ENSIP-15 leaves unchanged: 1-63 bytes of `a-z`, `0-9`
 * and `-`, no hyphen at either end, and not `--` as its 3rd and 4th characters. Only `<label>.<parent>.eth` is ever
 * written: never the parent itself or the resolver's default record.
 */
contract EnsSubnameIssuer is IEnsSubnameIssuer {
    /// @notice The text record a short link lives in.
    string public constant RECORD_KEY = "io.abx.fs";

    /// @dev `namehash("eth")`.
    bytes32 internal constant ETH_NODE = 0x93cdeb708b7545dc668eb9280176169d1c33cfd8ed6f04690a0bcc88a93fc4ae;
    /// @dev The largest chain id an `io.abx.fs` record can carry (10 digits).
    uint64 internal constant MAX_CHAIN_ID = 9_999_999_999;

    /// @inheritdoc IEnsSubnameIssuer
    address public immutable resolver;
    /// @inheritdoc IEnsSubnameIssuer
    bytes32 public immutable parentNode;

    /// @inheritdoc IEnsSubnameIssuer
    address public owner;
    /// @inheritdoc IEnsSubnameIssuer
    address public pendingOwner;
    /// @inheritdoc IEnsSubnameIssuer
    mapping(address account => bool allowed) public isIssuer;
    /// @inheritdoc IEnsSubnameIssuer
    mapping(bytes32 labelHash => bool reserved) public isReserved;

    /// @inheritdoc IEnsSubnameIssuer
    string public parentLabel;
    /// @dev `<parent>.eth` DNS-encoded (`\x07tinyuri\x03eth\x00`), the tail of every name written.
    bytes internal _parentDnsName;

    /**
     * @notice Creates the issuer.
     * @param owner_ The initial owner. Must be non-zero.
     * @param resolver_ The parent's resolver. Must have code.
     * @param parentLabel_ The parent's label (`tinyuri` for `tinyuri.eth`). Must be a valid label.
     */
    constructor(address owner_, address resolver_, string memory parentLabel_) {
        // input validation
        if (owner_ == address(0)) revert OwnableInvalidOwner({owner: address(0)});
        if (resolver_.code.length == 0) revert InvalidResolver({resolver: resolver_});
        if (!_isLabel(bytes(parentLabel_))) revert InvalidLabel({label: parentLabel_});

        resolver = resolver_;
        parentNode = keccak256(abi.encodePacked(ETH_NODE, keccak256(bytes(parentLabel_))));
        parentLabel = parentLabel_;
        _parentDnsName = abi.encodePacked(uint8(bytes(parentLabel_).length), parentLabel_, uint8(3), "eth", uint8(0));
        owner = owner_;
        emit OwnershipTransferred({previousOwner: address(0), newOwner: owner_});
    }

    /// @inheritdoc IEnsSubnameIssuer
    function transferOwnership(address newOwner) external {
        _onlyOwner();
        pendingOwner = newOwner;
        emit OwnershipTransferStarted({previousOwner: owner, newOwner: newOwner});
    }

    /// @inheritdoc IEnsSubnameIssuer
    function acceptOwnership() external {
        if (msg.sender != pendingOwner || msg.sender == address(0)) {
            revert OwnableUnauthorizedAccount({account: msg.sender});
        }
        emit OwnershipTransferred({previousOwner: owner, newOwner: msg.sender});
        owner = msg.sender;
        pendingOwner = address(0);
    }

    /// @inheritdoc IEnsSubnameIssuer
    function setIssuer(address issuer, bool allowed) external {
        _onlyOwner();
        isIssuer[issuer] = allowed;
        emit IssuerSet({issuer: issuer, allowed: allowed});
    }

    /// @inheritdoc IEnsSubnameIssuer
    function setReserved(string[] calldata labels, bool reserved) external {
        _onlyOwner();
        uint256 count = labels.length;
        for (uint256 i; i < count; ++i) {
            bytes32 labelHash = _validLabelHash(labels[i]);
            isReserved[labelHash] = reserved;
            emit ReservedSet({labelHash: labelHash, label: labels[i], reserved: reserved});
        }
    }

    /// @inheritdoc IEnsSubnameIssuer
    function issue(string calldata label, uint64 chainId, address org, uint256 tokenId) external {
        _onlyIssuer();
        // input validation
        bytes32 labelHash = _validLabelHash(label);
        if (isReserved[labelHash]) revert LabelReserved({label: label});
        string memory value = recordValue({chainId: chainId, org: org, tokenId: tokenId});
        bytes memory name = abi.encodePacked(uint8(bytes(label).length), label, _parentDnsName);
        bytes32 node = keccak256(abi.encodePacked(parentNode, labelHash));
        if (_hasRecord({name: name, node: node})) revert LabelTaken({label: label});

        IEnsTextResolver(resolver).setText({name: name, key: RECORD_KEY, value: value});
        emit SubnameIssued({node: node, label: label, chainId: chainId, org: org, tokenId: tokenId, issuer: msg.sender});
    }

    /// @inheritdoc IEnsSubnameIssuer
    function nodeOf(string calldata label) external view returns (bytes32 node) {
        return keccak256(abi.encodePacked(parentNode, keccak256(bytes(label))));
    }

    /// @inheritdoc IEnsSubnameIssuer
    function available(string calldata label) external view returns (bool isAvailable) {
        if (!_isLabel(bytes(label))) return false;
        bytes32 labelHash = keccak256(bytes(label));
        if (isReserved[labelHash]) return false;
        bytes memory name = abi.encodePacked(uint8(bytes(label).length), label, _parentDnsName);
        return !_hasRecord({name: name, node: keccak256(abi.encodePacked(parentNode, labelHash))});
    }

    /// @inheritdoc IEnsSubnameIssuer
    function recordValue(uint64 chainId, address org, uint256 tokenId) public pure returns (string memory value) {
        if (chainId == 0 || chainId > MAX_CHAIN_ID || org == address(0)) {
            revert InvalidProject({chainId: chainId, org: org, tokenId: tokenId});
        }
        return string.concat(
            "eip155:",
            LibString.toString(chainId),
            "/erc721:",
            LibString.toHexString(org),
            "/",
            LibString.toString(tokenId)
        );
    }

    /// @dev Whether `name` (DNS-encoded, with namehash `node`) has an `io.abx.fs` record on the resolver. A resolver
    ///      that reverts or answers something other than an ABI-encoded string makes the caller revert: issuing fails
    ///      closed rather than writing over a record it could not read.
    function _hasRecord(bytes memory name, bytes32 node) internal view returns (bool hasRecord) {
        bytes memory answer = IEnsTextResolver(resolver)
            .resolve({name: name, data: abi.encodeCall(ITextResolver.text, (node, RECORD_KEY))});
        return bytes(abi.decode(answer, (string))).length != 0;
    }

    /// @dev Reverts `OwnableUnauthorizedAccount` unless the caller is the owner.
    function _onlyOwner() internal view {
        if (msg.sender != owner) revert OwnableUnauthorizedAccount({account: msg.sender});
    }

    /// @dev Reverts `UnauthorizedIssuer` unless the caller is an issuer.
    function _onlyIssuer() internal view {
        if (!isIssuer[msg.sender]) revert UnauthorizedIssuer({account: msg.sender});
    }

    /// @dev `keccak256(bytes(label))`. Reverts `InvalidLabel` for anything that is not a label.
    function _validLabelHash(string calldata label) internal pure returns (bytes32 labelHash) {
        if (!_isLabel(bytes(label))) revert InvalidLabel({label: label});
        return keccak256(bytes(label));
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
