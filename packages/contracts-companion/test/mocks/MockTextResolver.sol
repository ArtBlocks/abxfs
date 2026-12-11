// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

/// @dev A Permissioned Resolver's text records, as `EnsSubnameIssuer` sees them: `setText` takes a DNS-encoded name
///      and is allowed only to accounts granted the `io.abx.fs` key, and records are read only through ENSIP-10
///      `resolve(name, data)` (the deployed resolver has no `text(node, key)` of its own, so neither does this).
contract MockTextResolver {
    error Unauthorized(address account, string key);
    error UnsupportedRead(bytes4 selector);
    error NameMismatch(bytes32 node, bytes32 nameNode);

    mapping(bytes32 node => mapping(string key => string value)) internal _texts;
    mapping(address account => bool allowed) public canSetAbxfs;
    bytes public lastName;
    uint256 public writes;

    function grant(address account) external {
        canSetAbxfs[account] = true;
    }

    /// @dev What the resolver's admin can do directly: any key, any name.
    function adminSet(bytes32 node, string calldata key, string calldata value) external {
        _texts[node][key] = value;
    }

    function setText(bytes calldata name, string calldata key, string calldata value) external {
        if (!canSetAbxfs[msg.sender] || keccak256(bytes(key)) != keccak256("io.abx.fs")) {
            revert Unauthorized(msg.sender, key);
        }
        _texts[namehash(name)][key] = value;
        lastName = name;
        ++writes;
    }

    /// @dev Hostile modes, to drive `EnsSubnameIssuer`'s fail-closed read.
    bool public revertReads;
    bool public garbleReads;

    function setReadMode(bool revert_, bool garble) external {
        revertReads = revert_;
        garbleReads = garble;
    }

    function resolve(bytes calldata name, bytes calldata data) external view returns (bytes memory) {
        if (revertReads) revert UnsupportedRead(bytes4(0));
        if (garbleReads) return hex"01";
        if (bytes4(data) != bytes4(keccak256("text(bytes32,string)"))) revert UnsupportedRead(bytes4(data));
        (bytes32 node, string memory key) = abi.decode(data[4:], (bytes32, string));
        if (node != namehash(name)) revert NameMismatch(node, namehash(name));
        return abi.encode(_texts[node][key]);
    }

    function textOf(bytes32 node, string calldata key) external view returns (string memory) {
        return _texts[node][key];
    }

    /// @dev ENSIP-1 namehash of a DNS-encoded name.
    function namehash(bytes memory dns) public pure returns (bytes32 node) {
        return _namehash(dns, 0);
    }

    function _namehash(bytes memory dns, uint256 at) internal pure returns (bytes32) {
        uint256 len = uint8(dns[at]);
        if (len == 0) {
            require(at == dns.length - 1, "trailing bytes");
            return bytes32(0);
        }
        bytes memory label = new bytes(len);
        for (uint256 i; i < len; ++i) {
            label[i] = dns[at + 1 + i];
        }
        return keccak256(abi.encodePacked(_namehash(dns, at + 1 + len), keccak256(label)));
    }
}
