// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployShortLinkRegistry} from "../script/DeployShortLinkRegistry.s.sol";
import {ShortLinkRegistry} from "../src/ShortLinkRegistry.sol";

/// @dev Pins the registry's creation code. Its address is a function of that code and of the owner, so the pin is the
///      code; `runWith` refuses any other build off a local chain. Re-pin deliberately, and only before a deployment.
contract DeployShortLinkRegistryTest is Test {
    address constant OWNER = address(0xA11CE);

    function test_creationCodeIsPinned() public {
        assertEq(
            keccak256(type(ShortLinkRegistry).creationCode), new DeployShortLinkRegistry().pinnedCreationCodeHash()
        );
    }

    function test_deploysAtPredictionOffLocalAndReuses() public {
        vm.chainId(8453);
        DeployShortLinkRegistry script = new DeployShortLinkRegistry();
        address at = script.runWith(OWNER);
        assertEq(at, script.predict(OWNER));
        assertEq(ShortLinkRegistry(at).owner(), OWNER);
        assertEq(script.runWith(OWNER), at);
    }

    function test_ownerIsPartOfTheAddress() public {
        DeployShortLinkRegistry script = new DeployShortLinkRegistry();
        assertTrue(script.predict(OWNER) != script.predict(address(0xB0B)));
    }

    function test_refusesZeroOwner() public {
        DeployShortLinkRegistry script = new DeployShortLinkRegistry();
        vm.expectRevert("no owner");
        script.runWith(address(0));
    }

    function test_refusesUnpinnedBuildOffLocal() public {
        DriftedShortLinkRegistryDeploy script = new DriftedShortLinkRegistryDeploy();
        vm.chainId(8453);
        address at = script.predict(OWNER);
        bytes32 drifted = keccak256(bytes.concat(type(ShortLinkRegistry).creationCode, hex"00"));
        vm.expectRevert(
            abi.encodeWithSelector(
                DeployShortLinkRegistry.UnexpectedCreationCode.selector, drifted, script.pinnedCreationCodeHash()
            )
        );
        script.runWith(OWNER);
        assertEq(at.code.length, 0);
    }
}

contract DriftedShortLinkRegistryDeploy is DeployShortLinkRegistry {
    function _creationCode() internal pure override returns (bytes memory) {
        return bytes.concat(type(ShortLinkRegistry).creationCode, hex"00");
    }
}
