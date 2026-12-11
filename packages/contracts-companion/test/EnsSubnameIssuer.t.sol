// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";

import {EnsSubnameIssuer} from "../src/EnsSubnameIssuer.sol";
import {IEnsSubnameIssuer} from "../src/interfaces/IEnsSubnameIssuer.sol";
import {MockTextResolver} from "./mocks/MockTextResolver.sol";

contract EnsSubnameIssuerTest is Test {
    address constant OWNER = address(0xA11CE);
    address constant ISSUER = address(0x155);
    address constant STRANGER = address(0xBAD);
    address constant ORG = 0x2380EcC56B74eccb52F6AeAC7590024C9E7Fe8FE;
    /// @dev namehash("tinyuri.eth")
    bytes32 constant TINYURI_NODE = keccak256(
        abi.encodePacked(
            bytes32(0x93cdeb708b7545dc668eb9280176169d1c33cfd8ed6f04690a0bcc88a93fc4ae), keccak256("tinyuri")
        )
    );

    MockTextResolver resolver;
    EnsSubnameIssuer issuer;

    function setUp() public {
        resolver = new MockTextResolver();
        issuer = new EnsSubnameIssuer(OWNER, address(resolver), "tinyuri");
        resolver.grant(address(issuer));
        vm.prank(OWNER);
        issuer.setIssuer(ISSUER, true);
    }

    function _issue(string memory label) internal {
        vm.prank(ISSUER);
        issuer.issue(label, 8453, ORG, 1);
    }

    // ---- construction ----

    function test_constructor() public view {
        assertEq(issuer.owner(), OWNER);
        assertEq(issuer.pendingOwner(), address(0));
        assertEq(address(issuer.resolver()), address(resolver));
        assertEq(issuer.parentNode(), TINYURI_NODE);
        assertEq(issuer.parentLabel(), "tinyuri");
        assertEq(issuer.RECORD_KEY(), "io.abx.fs");
    }

    function test_constructorEmitsOwnership() public {
        vm.expectEmit(true, true, true, true);
        emit IEnsSubnameIssuer.OwnershipTransferred(address(0), OWNER);
        new EnsSubnameIssuer(OWNER, address(resolver), "tinyuri");
    }

    function test_constructorRefusesZeroOwner() public {
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.OwnableInvalidOwner.selector, address(0)));
        new EnsSubnameIssuer(address(0), address(resolver), "tinyuri");
    }

    function test_constructorRefusesResolverWithoutCode() public {
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.InvalidResolver.selector, address(0x1234)));
        new EnsSubnameIssuer(OWNER, address(0x1234), "tinyuri");
    }

    function test_constructorRefusesInvalidParent() public {
        string[4] memory bad = ["", "tinyuri.eth", "Tiny", "-a"];
        for (uint256 i; i < bad.length; ++i) {
            vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.InvalidLabel.selector, bad[i]));
            new EnsSubnameIssuer(OWNER, address(resolver), bad[i]);
        }
    }

    // ---- ownership ----

    function test_twoStepOwnership() public {
        address next = address(0xB0B);
        vm.expectEmit(true, true, true, true);
        emit IEnsSubnameIssuer.OwnershipTransferStarted(OWNER, next);
        vm.prank(OWNER);
        issuer.transferOwnership(next);
        assertEq(issuer.pendingOwner(), next);
        assertEq(issuer.owner(), OWNER);

        vm.expectEmit(true, true, true, true);
        emit IEnsSubnameIssuer.OwnershipTransferred(OWNER, next);
        vm.prank(next);
        issuer.acceptOwnership();
        assertEq(issuer.owner(), next);
        assertEq(issuer.pendingOwner(), address(0));
    }

    function test_onlyOwnerTransfers() public {
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.OwnableUnauthorizedAccount.selector, STRANGER));
        vm.prank(STRANGER);
        issuer.transferOwnership(STRANGER);
    }

    function test_onlyPendingOwnerAccepts() public {
        vm.prank(OWNER);
        issuer.transferOwnership(address(0xB0B));
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.OwnableUnauthorizedAccount.selector, STRANGER));
        vm.prank(STRANGER);
        issuer.acceptOwnership();
    }

    function test_noPendingOwnerMeansNobodyAccepts() public {
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.OwnableUnauthorizedAccount.selector, address(0)));
        vm.prank(address(0));
        issuer.acceptOwnership();
    }

    // ---- issuers and reserved labels ----

    function test_setIssuer() public {
        vm.expectEmit(true, true, true, true);
        emit IEnsSubnameIssuer.IssuerSet(ISSUER, false);
        vm.prank(OWNER);
        issuer.setIssuer(ISSUER, false);
        assertFalse(issuer.isIssuer(ISSUER));
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.UnauthorizedIssuer.selector, ISSUER));
        _issue("my-project");
    }

    function test_onlyOwnerSetsIssuers() public {
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.OwnableUnauthorizedAccount.selector, ISSUER));
        vm.prank(ISSUER);
        issuer.setIssuer(STRANGER, true);
    }

    function test_setReserved() public {
        string[] memory labels = new string[](2);
        labels[0] = "www";
        labels[1] = "admin";
        vm.expectEmit(true, true, true, true);
        emit IEnsSubnameIssuer.ReservedSet(keccak256("www"), "www", true);
        vm.expectEmit(true, true, true, true);
        emit IEnsSubnameIssuer.ReservedSet(keccak256("admin"), "admin", true);
        vm.prank(OWNER);
        issuer.setReserved(labels, true);
        assertTrue(issuer.isReserved(keccak256("www")));
        assertFalse(issuer.available("www"));
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.LabelReserved.selector, "www"));
        _issue("www");

        vm.prank(OWNER);
        issuer.setReserved(labels, false);
        assertFalse(issuer.isReserved(keccak256("www")));
        _issue("www");
    }

    function test_setReservedRefusesInvalidLabel() public {
        string[] memory labels = new string[](1);
        labels[0] = "WWW";
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.InvalidLabel.selector, "WWW"));
        vm.prank(OWNER);
        issuer.setReserved(labels, true);
    }

    function test_onlyOwnerReserves() public {
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.OwnableUnauthorizedAccount.selector, ISSUER));
        vm.prank(ISSUER);
        issuer.setReserved(new string[](0), true);
    }

    function test_reservingLeavesAnIssuedNameAlone() public {
        _issue("my-project");
        string[] memory labels = new string[](1);
        labels[0] = "my-project";
        vm.prank(OWNER);
        issuer.setReserved(labels, true);
        assertEq(resolver.textOf(issuer.nodeOf("my-project"), "io.abx.fs"), _value(8453, ORG, 1));
    }

    // ---- issuing ----

    function test_issueWritesTheRecordForTheSubname() public {
        bytes32 node = issuer.nodeOf("my-project");
        assertEq(node, keccak256(abi.encodePacked(TINYURI_NODE, keccak256("my-project"))));
        assertTrue(issuer.available("my-project"));

        vm.expectEmit(true, true, true, true);
        emit IEnsSubnameIssuer.SubnameIssued(node, "my-project", 8453, ORG, 1, ISSUER);
        _issue("my-project");

        assertEq(resolver.lastName(), hex"0a6d792d70726f6a6563740774696e797572690365746800");
        assertEq(resolver.namehash(resolver.lastName()), node);
        assertEq(resolver.textOf(node, "io.abx.fs"), "eip155:8453/erc721:0x2380ecc56b74eccb52f6aeac7590024c9e7fe8fe/1");
        assertFalse(issuer.available("my-project"));
    }

    function test_issueNeverOverwrites() public {
        _issue("my-project");
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.LabelTaken.selector, "my-project"));
        vm.prank(ISSUER);
        issuer.issue("my-project", 1, address(0xE71), 2);
        assertEq(resolver.textOf(issuer.nodeOf("my-project"), "io.abx.fs"), _value(8453, ORG, 1));
        assertEq(resolver.writes(), 1);
    }

    function test_issueRefusesANameTheAdminAlreadySet() public {
        resolver.adminSet(issuer.nodeOf("taken"), "io.abx.fs", "anything");
        assertFalse(issuer.available("taken"));
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.LabelTaken.selector, "taken"));
        _issue("taken");
    }

    function test_aClearedNameCanBeIssuedAgain() public {
        _issue("my-project");
        resolver.adminSet(issuer.nodeOf("my-project"), "io.abx.fs", "");
        assertTrue(issuer.available("my-project"));
        vm.prank(ISSUER);
        issuer.issue("my-project", 1, ORG, 9);
        assertEq(resolver.textOf(issuer.nodeOf("my-project"), "io.abx.fs"), _value(1, ORG, 9));
    }

    function test_onlyIssuersIssue() public {
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.UnauthorizedIssuer.selector, OWNER));
        vm.prank(OWNER);
        issuer.issue("my-project", 8453, ORG, 1);
    }

    function test_issueRefusesInvalidLabels() public {
        string[12] memory bad = [
            "",
            "-a",
            "a-",
            "ab--c",
            "xn--abc",
            "My-Project",
            "a.b",
            "a_b",
            "caf\xc3\xa9",
            "a b",
            "a/b",
            "0123456789012345678901234567890123456789012345678901234567890123"
        ];
        for (uint256 i; i < bad.length; ++i) {
            assertFalse(issuer.available(bad[i]));
            vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.InvalidLabel.selector, bad[i]));
            _issue(bad[i]);
        }
    }

    function test_issueAcceptsEdgeLabels() public {
        string[5] memory good =
            ["a", "0", "a-b", "ab-c", "012345678901234567890123456789012345678901234567890123456789012"];
        for (uint256 i; i < good.length; ++i) {
            assertTrue(issuer.available(good[i]));
            _issue(good[i]);
        }
    }

    function test_issueRefusesInvalidProjects() public {
        vm.startPrank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.InvalidProject.selector, 0, ORG, 1));
        issuer.issue("a", 0, ORG, 1);
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.InvalidProject.selector, 10_000_000_000, ORG, 1));
        issuer.issue("a", 10_000_000_000, ORG, 1);
        vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.InvalidProject.selector, 8453, address(0), 1));
        issuer.issue("a", 8453, address(0), 1);
        vm.stopPrank();
        assertEq(resolver.writes(), 0);
    }

    function test_issueFailsWithoutTheResolverRole() public {
        EnsSubnameIssuer ungranted = new EnsSubnameIssuer(OWNER, address(resolver), "tinyuri");
        vm.prank(OWNER);
        ungranted.setIssuer(ISSUER, true);
        vm.expectRevert(abi.encodeWithSelector(MockTextResolver.Unauthorized.selector, address(ungranted), "io.abx.fs"));
        vm.prank(ISSUER);
        ungranted.issue("my-project", 8453, ORG, 1);
    }

    function test_issueFailsClosedWhenTheRecordCannotBeRead() public {
        resolver.setReadMode(true, false);
        vm.expectRevert(abi.encodeWithSelector(MockTextResolver.UnsupportedRead.selector, bytes4(0)));
        _issue("my-project");
        vm.expectRevert(abi.encodeWithSelector(MockTextResolver.UnsupportedRead.selector, bytes4(0)));
        issuer.available("my-project");

        resolver.setReadMode(false, true);
        vm.expectRevert();
        _issue("my-project");
        assertEq(resolver.writes(), 0);
    }

    // ---- record values ----

    function test_recordValue() public view {
        assertEq(issuer.recordValue(1, address(1), 0), "eip155:1/erc721:0x0000000000000000000000000000000000000001/0");
        assertEq(
            issuer.recordValue(9_999_999_999, ORG, type(uint256).max),
            string.concat(
                "eip155:9999999999/erc721:0x2380ecc56b74eccb52f6aeac7590024c9e7fe8fe/",
                "115792089237316195423570985008687907853269984665640564039457584007913129639935"
            )
        );
    }

    function testFuzz_issueWritesWhatRecordValueSays(uint64 chainId, address org, uint256 tokenId) public {
        chainId = uint64(bound(chainId, 1, 9_999_999_999));
        vm.assume(org != address(0));
        vm.prank(ISSUER);
        issuer.issue("fuzz", chainId, org, tokenId);
        assertEq(resolver.textOf(issuer.nodeOf("fuzz"), "io.abx.fs"), issuer.recordValue(chainId, org, tokenId));
    }

    /// @dev Every byte a label may not hold is refused in every position.
    function testFuzz_labelBytes(bytes1 c) public {
        bool ok = (c >= "a" && c <= "z") || (c >= "0" && c <= "9");
        string memory label = string(abi.encodePacked("a", c, "b"));
        assertEq(issuer.available(label), ok || c == "-");
        if (!ok && c != "-") {
            vm.expectRevert(abi.encodeWithSelector(IEnsSubnameIssuer.InvalidLabel.selector, label));
            _issue(label);
        }
    }

    function _value(uint64 chainId, address org, uint256 tokenId) internal view returns (string memory) {
        return issuer.recordValue(chainId, org, tokenId);
    }
}
