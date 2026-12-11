// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";

import {DeployEnsSubnameIssuer} from "../script/DeployEnsSubnameIssuer.s.sol";
import {EnsSubnameIssuer} from "../src/EnsSubnameIssuer.sol";
import {IEnsSubnameIssuer} from "../src/interfaces/IEnsSubnameIssuer.sol";

interface IPermissionedResolver {
    function grantSetterRoles(bytes calldata setter, address account) external returns (bool);
    function setText(bytes calldata name, string calldata key, string calldata value) external;
}

interface IUniversalResolver {
    function resolve(bytes calldata name, bytes calldata data) external view returns (bytes memory, address);
}

/// @dev The whole flow against `tinyuri.eth` on an Ethereum fork: deploy through the script (the pinned build), the
///      name's admin grants the issuer the `io.abx.fs` setter role, a server key issues, and the record resolves
///      through the ENS Universal Resolver as a gateway reads it. Takes `ABXFS_RPC_URL_1` (or `ABXFS_FORK_RPC_URL`
///      pointing at Ethereum); skipped without one.
contract EnsSubnameIssuerForkTest is Test {
    address constant ADMIN = 0x00df4E8d293d57718aac0B18cBfBE128c5d484Ef;
    address constant RESOLVER = 0xc27F79a899d7119cfd9d678aB197eC53A25e01df;
    address constant UNIVERSAL_RESOLVER = 0xeEeEEEeE14D718C2B47D9923Deab1335E144EeEe;
    address constant SERVER = address(0x5E57);
    address constant ORG = 0x2380EcC56B74eccb52F6AeAC7590024C9E7Fe8FE;
    string constant LABEL = "abxfs-issuer-fork-test";

    EnsSubnameIssuer issuer;

    function setUp() public {
        string memory url = vm.envOr("ABXFS_FORK_RPC_URL", string(""));
        if (bytes(url).length == 0) url = vm.envOr("ABXFS_RPC_URL_1", string(""));
        if (bytes(url).length == 0) vm.skip(true);
        vm.createSelectFork(url);
        if (block.chainid != 1 || RESOLVER.code.length == 0) vm.skip(true);

        issuer = EnsSubnameIssuer(new DeployEnsSubnameIssuer().runWith(ADMIN, RESOLVER, "tinyuri"));
        vm.startPrank(ADMIN);
        IPermissionedResolver(RESOLVER)
            .grantSetterRoles(
                abi.encodeWithSignature("setText(bytes,string,string)", "", "io.abx.fs", ""), address(issuer)
            );
        issuer.setIssuer(SERVER, true);
        vm.stopPrank();
    }

    function _resolveText(string memory label) internal view returns (string memory) {
        bytes memory name = abi.encodePacked(uint8(bytes(label).length), label, hex"0774696e797572690365746800");
        bytes memory call = abi.encodeWithSignature("text(bytes32,string)", issuer.nodeOf(label), "io.abx.fs");
        (bytes memory result,) = IUniversalResolver(UNIVERSAL_RESOLVER).resolve(name, call);
        return abi.decode(result, (string));
    }

    function test_issuesAWriteOnceRecordThatResolves() public {
        assertTrue(issuer.available(LABEL));
        assertEq(_resolveText(LABEL), "");

        vm.prank(SERVER);
        issuer.issue(LABEL, 8453, ORG, 1);
        assertEq(_resolveText(LABEL), "eip155:8453/erc721:0x2380ecc56b74eccb52f6aeac7590024c9e7fe8fe/1");
        assertFalse(issuer.available(LABEL));

        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.LabelTaken.selector, LABEL));
        vm.prank(SERVER);
        issuer.issue(LABEL, 8453, ORG, 2);

        assertEq(_resolveText("abxfs-issuer-fork-other"), "");
        assertEq(_resolveText("tinyuri-parent-untouched"), "");
    }

    function test_theServerKeyHasNoRoleOnTheResolver() public {
        bytes memory name = abi.encodePacked(uint8(bytes(LABEL).length), LABEL, hex"0774696e797572690365746800");
        vm.expectRevert();
        vm.prank(SERVER);
        IPermissionedResolver(RESOLVER)
            .setText(name, "io.abx.fs", "eip155:1/erc721:0x0000000000000000000000000000000000000001/0");
    }

    function test_adminCanStillFixALinkDirectly() public {
        vm.prank(SERVER);
        issuer.issue(LABEL, 8453, ORG, 1);
        bytes memory name = abi.encodePacked(uint8(bytes(LABEL).length), LABEL, hex"0774696e797572690365746800");
        vm.prank(ADMIN);
        IPermissionedResolver(RESOLVER).setText(name, "io.abx.fs", "");
        assertEq(_resolveText(LABEL), "");
        assertTrue(issuer.available(LABEL));
    }
}
