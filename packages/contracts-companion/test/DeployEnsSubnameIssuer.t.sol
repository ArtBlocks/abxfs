// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {DeployEnsSubnameIssuer} from "../script/DeployEnsSubnameIssuer.s.sol";
import {EnsSubnameIssuer} from "../src/EnsSubnameIssuer.sol";
import {MockTextResolver} from "./mocks/MockTextResolver.sol";

/// @dev Pins the issuer's creation code. Its address is a function of that code and of its arguments, so the pin is the
///      code; `runWith` refuses any other build off a local chain. Re-pin deliberately, and only before a deployment.
contract DeployEnsSubnameIssuerTest is Test {
    address constant OWNER = address(0xA11CE);
    address resolver;

    function setUp() public {
        resolver = address(new MockTextResolver());
    }

    function test_creationCodeIsPinned() public {
        assertEq(keccak256(type(EnsSubnameIssuer).creationCode), new DeployEnsSubnameIssuer().pinnedCreationCodeHash());
    }

    function test_deploysAtPredictionOffLocalAndReuses() public {
        vm.chainId(1);
        DeployEnsSubnameIssuer script = new DeployEnsSubnameIssuer();
        address at = script.runWith(OWNER, resolver, "tinyuri");
        assertEq(at, script.predict(OWNER, resolver, "tinyuri"));
        assertEq(EnsSubnameIssuer(at).owner(), OWNER);
        assertEq(address(EnsSubnameIssuer(at).resolver()), resolver);
        assertEq(EnsSubnameIssuer(at).parentLabel(), "tinyuri");
        assertEq(script.runWith(OWNER, resolver, "tinyuri"), at);
    }

    function test_deploysLocally() public {
        DeployEnsSubnameIssuer script = new DeployEnsSubnameIssuer();
        address at = script.runWith(OWNER, resolver, "tinyuri");
        assertEq(at, script.predict(OWNER, resolver, "tinyuri"));
        assertEq(EnsSubnameIssuer(at).owner(), OWNER);
    }

    function test_everyArgumentIsPartOfTheAddress() public {
        DeployEnsSubnameIssuer script = new DeployEnsSubnameIssuer();
        address at = script.predict(OWNER, resolver, "tinyuri");
        assertTrue(at != script.predict(address(0xB0B), resolver, "tinyuri"));
        assertTrue(at != script.predict(OWNER, address(0x1234), "tinyuri"));
        assertTrue(at != script.predict(OWNER, resolver, "other"));
    }

    function test_refusesAZeroOwnerThroughTheConstructor() public {
        DeployEnsSubnameIssuer script = new DeployEnsSubnameIssuer();
        vm.expectRevert("CREATE2 deployment failed");
        script.runWith(address(0), resolver, "tinyuri");
    }

    function test_refusesAnInvalidParentThroughTheConstructor() public {
        DeployEnsSubnameIssuer script = new DeployEnsSubnameIssuer();
        vm.expectRevert("CREATE2 deployment failed");
        script.runWith(OWNER, resolver, "Tiny");
    }

    function test_refusesUnpinnedBuildOffLocal() public {
        DriftedEnsSubnameIssuerDeploy script = new DriftedEnsSubnameIssuerDeploy();
        vm.chainId(1);
        address at = script.predict(OWNER, resolver, "tinyuri");
        bytes32 drifted = keccak256(bytes.concat(type(EnsSubnameIssuer).creationCode, hex"00"));
        vm.expectRevert(
            abi.encodeWithSelector(
                DeployEnsSubnameIssuer.UnexpectedCreationCode.selector, drifted, script.pinnedCreationCodeHash()
            )
        );
        script.runWith(OWNER, resolver, "tinyuri");
        assertEq(at.code.length, 0);
    }

    function test_refusesCodeThatDiffersFromThisBuild() public {
        DeployEnsSubnameIssuer script = new DeployEnsSubnameIssuer();
        address at = script.predict(OWNER, resolver, "tinyuri");
        vm.etch(at, hex"00");
        vm.expectRevert("issuer code differs from this build");
        script.runWith(OWNER, resolver, "tinyuri");
    }

    function test_runReadsTheEnvironmentNames() public {
        // `run` is the three `vm.env*` reads and `runWith`; with nothing set it fails on the first name.
        DeployEnsSubnameIssuer script = new DeployEnsSubnameIssuer();
        vm.expectRevert();
        script.run();
    }
}

contract DriftedEnsSubnameIssuerDeploy is DeployEnsSubnameIssuer {
    function _creationCode() internal pure override returns (bytes memory) {
        return bytes.concat(type(EnsSubnameIssuer).creationCode, hex"00");
    }
}
