// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {console2} from "forge-std/Script.sol";

import {EnsSubnameIssuer} from "../src/EnsSubnameIssuer.sol";
import {LocalChain} from "@abxfs/core-script/LocalChain.sol";

/// @title DeployEnsSubnameIssuer — write-once ENS short links under one parent name
/// @notice Deploys an `EnsSubnameIssuer` through the keyless CREATE2 deployer. The owner, the resolver and the parent are
///         constructor arguments, so each parent's issuer has its own address. Off a local chain the build must be the
///         pinned one (`pinnedCreationCodeHash`); source-verify before publishing the address. Deploying grants nothing:
///         afterwards the parent's resolver admin grants the issuer the `io.abx.fs` setter role (`grantSetterRoles`)
///         and the owner adds issuers (`setIssuer`).
///
///         ENS_ISSUER_OWNER=<owner> ENS_ISSUER_RESOLVER=<parent's resolver> ENS_ISSUER_PARENT=tinyuri \
///           forge script script/DeployEnsSubnameIssuer.s.sol --rpc-url … --broadcast
contract DeployEnsSubnameIssuer is LocalChain {
    error UnexpectedCreationCode(bytes32 got, bytes32 expected);

    address internal constant CREATE2_DEPLOYER = 0x4e59b44847b379578588920cA78FbF26c0B4956C;
    bytes32 internal constant SALT = keccak256("abx-fs/ens-subname-issuer");

    function run() external returns (address issuer) {
        return runWith(
            vm.envAddress("ENS_ISSUER_OWNER"), vm.envAddress("ENS_ISSUER_RESOLVER"), vm.envString("ENS_ISSUER_PARENT")
        );
    }

    /// @notice Deploy for these arguments (what `run` does after reading the environment). Reuses an issuer already there.
    function runWith(address owner, address resolver, string memory parent) public returns (address issuer) {
        if (!_isLocal()) requirePinned(keccak256(_creationCode()));
        issuer = predict(owner, resolver, parent);

        vm.startBroadcast();
        if (issuer.code.length == 0) {
            (bool ok,) = CREATE2_DEPLOYER.call(abi.encodePacked(SALT, _initCode(owner, resolver, parent)));
            require(ok && issuer.code.length != 0, "CREATE2 deployment failed");
        }
        vm.stopBroadcast();

        // Reused or new, the code at the address must be this build's for these arguments (its immutables included).
        address local = address(new EnsSubnameIssuer(owner, resolver, parent));
        require(issuer.codehash == local.codehash, "issuer code differs from this build");
        console2.log("EnsSubnameIssuer", issuer);
        console2.log("owner", EnsSubnameIssuer(issuer).owner());
        console2.log("parent", string.concat(EnsSubnameIssuer(issuer).parentLabel(), ".eth"));
    }

    /// @notice The reviewed build. `test/DeployEnsSubnameIssuer.t.sol` fails when the creation code drifts from it, and
    ///         `runWith` refuses to broadcast anything else off a local chain. Re-pin deliberately, before a deployment.
    function pinnedCreationCodeHash() public pure returns (bytes32) {
        return 0x3caa96cad4bbd668d31ba45b67c9c305184fd028bb120e300138cd83196200ca;
    }

    /// @notice Reverts `UnexpectedCreationCode` unless `h` is `pinnedCreationCodeHash()`.
    function requirePinned(bytes32 h) public pure {
        if (h != pinnedCreationCodeHash()) revert UnexpectedCreationCode(h, pinnedCreationCodeHash());
    }

    /// @notice Where the issuer for these arguments lands: a function of the creation code, the arguments and the salt.
    function predict(address owner, address resolver, string memory parent) public view returns (address) {
        bytes32 h = keccak256(_initCode(owner, resolver, parent));
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), CREATE2_DEPLOYER, SALT, h)))));
    }

    function _creationCode() internal view virtual returns (bytes memory) {
        return type(EnsSubnameIssuer).creationCode;
    }

    function _initCode(address owner, address resolver, string memory parent) internal view returns (bytes memory) {
        return abi.encodePacked(_creationCode(), abi.encode(owner, resolver, parent));
    }
}
