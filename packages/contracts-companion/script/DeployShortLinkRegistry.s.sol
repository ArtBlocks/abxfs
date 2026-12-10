// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {console2} from "forge-std/Script.sol";

import {ShortLinkRegistry} from "../src/ShortLinkRegistry.sol";
import {LocalChain} from "@abxfs/core-script/LocalChain.sol";

/// @title DeployShortLinkRegistry — a short-link registry for one owner
/// @notice Deploys a `ShortLinkRegistry` through the keyless CREATE2 deployer. The owner is the constructor argument, so
///         each owner's registry has its own address, the same on every chain. Off a local chain the build must be the
///         pinned one (`pinnedCreationCodeHash`); source-verify before publishing the address.
///
///         SHORT_LINK_OWNER=<owner> forge script script/DeployShortLinkRegistry.s.sol --rpc-url … --broadcast
contract DeployShortLinkRegistry is LocalChain {
    error UnexpectedCreationCode(bytes32 got, bytes32 expected);

    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    bytes32 internal constant SALT = keccak256("abx-fs/short-link-registry");

    function run() external returns (address registry) {
        return runWith(vm.envAddress("SHORT_LINK_OWNER"));
    }

    /// @notice Deploy for `owner` (what `run` does after reading `SHORT_LINK_OWNER`). Reuses a registry already there.
    function runWith(address owner) public returns (address registry) {
        require(owner != address(0), "no owner");
        if (!_isLocal()) requirePinned(keccak256(_creationCode()));
        registry = predict(owner);

        vm.startBroadcast();
        if (registry.code.length == 0) {
            (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(SALT, _initCode(owner)));
            require(ok && registry.code.length != 0, "CREATE2 deployment failed");
        }
        vm.stopBroadcast();

        // Reused or new, the code at the address must be this build's (the registry has no immutables).
        address local = address(new ShortLinkRegistry(owner));
        require(registry.codehash == local.codehash, "registry code differs from this build");
        console2.log("ShortLinkRegistry", registry);
        console2.log("owner", ShortLinkRegistry(registry).owner());
    }

    /// @notice The reviewed build. `test/DeployShortLinkRegistry.t.sol` fails when the creation code drifts from it, and
    ///         `runWith` refuses to broadcast anything else off a local chain. Re-pin deliberately, before a deployment.
    function pinnedCreationCodeHash() public pure returns (bytes32) {
        return 0xf0f43c00c16dc7ae7584fd047a267b95d01ca1fd4797646c9bfd368de8bc05c9;
    }

    /// @notice Reverts `UnexpectedCreationCode` unless `h` is `pinnedCreationCodeHash()`.
    function requirePinned(bytes32 h) public pure {
        if (h != pinnedCreationCodeHash()) revert UnexpectedCreationCode(h, pinnedCreationCodeHash());
    }

    /// @notice Where `owner`'s registry lands: a function of the creation code, the owner and the salt.
    function predict(address owner) public view returns (address) {
        bytes32 h = keccak256(_initCode(owner));
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), CREATE2_DEPLOYER, SALT, h)))));
    }

    function _creationCode() internal view virtual returns (bytes memory) {
        return type(ShortLinkRegistry).creationCode;
    }

    function _initCode(address owner) internal view returns (bytes memory) {
        return abi.encodePacked(_creationCode(), abi.encode(owner));
    }
}
