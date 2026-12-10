// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Test} from "forge-std/Test.sol";
import {ShortLinkRegistry} from "../src/ShortLinkRegistry.sol";
import {IShortLinkRegistry} from "../src/interfaces/IShortLinkRegistry.sol";

contract ShortLinkRegistryTest is Test {
    ShortLinkRegistry registry;

    address constant OWNER = address(0xA11CE);
    address constant ISSUER = address(0x155E);
    address constant STRANGER = address(0xBAD);
    address constant ORG = 0x2380EcC56B74eccb52F6AeAC7590024C9E7Fe8FE;
    address constant ORG2 = address(0x0726);
    uint64 constant BASE = 8453;

    function setUp() public {
        registry = new ShortLinkRegistry(OWNER);
        vm.prank(OWNER);
        registry.setIssuer(ISSUER, true);
    }

    function _issue(string memory label, address org, uint256 tokenId) internal {
        vm.prank(ISSUER);
        registry.issue(label, BASE, org, tokenId);
    }

    function _assertLink(string memory label, uint64 chainId, address org, uint256 tokenId) internal view {
        (uint64 c, address o, uint256 t) = registry.linkOf(label);
        assertEq(c, chainId);
        assertEq(o, org);
        assertEq(t, tokenId);
    }

    // ---------------------------------------------------------------- construction and roles

    function test_constructorSetsOwnerAndRefusesZero() public {
        assertEq(registry.owner(), OWNER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableInvalidOwner.selector, address(0)));
        new ShortLinkRegistry(address(0));
    }

    function test_onlyOwnerManagesIssuers() public {
        vm.prank(STRANGER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, STRANGER));
        registry.setIssuer(STRANGER, true);
        vm.prank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, ISSUER));
        registry.setIssuer(STRANGER, true);

        vm.prank(OWNER);
        registry.setIssuer(ISSUER, false);
        assertFalse(registry.isIssuer(ISSUER));
        vm.prank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.UnauthorizedIssuer.selector, ISSUER));
        registry.issue("a", BASE, ORG, 1);
    }

    function test_ownerIsNotAnIssuerByDefault() public {
        vm.prank(OWNER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.UnauthorizedIssuer.selector, OWNER));
        registry.issue("a", BASE, ORG, 1);
    }

    function test_ownershipHandoverIsTwoStep() public {
        vm.prank(STRANGER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, STRANGER));
        registry.transferOwnership(STRANGER);

        vm.prank(OWNER);
        registry.transferOwnership(address(0xB0B));
        assertEq(registry.owner(), OWNER);
        vm.prank(STRANGER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, STRANGER));
        registry.acceptOwnership();

        vm.prank(address(0xB0B));
        registry.acceptOwnership();
        assertEq(registry.owner(), address(0xB0B));
        assertEq(registry.pendingOwner(), address(0));
        vm.prank(OWNER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, OWNER));
        registry.revoke("a");
    }

    function test_transferToZeroCancelsAndNobodyCanAccept() public {
        vm.startPrank(OWNER);
        registry.transferOwnership(address(0xB0B));
        registry.transferOwnership(address(0));
        vm.stopPrank();
        vm.prank(address(0xB0B));
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, address(0xB0B)));
        registry.acceptOwnership();
        vm.prank(address(0));
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, address(0)));
        registry.acceptOwnership();
        assertEq(registry.owner(), OWNER);
    }

    // ---------------------------------------------------------------- issue

    function test_issueCreatesLinkAndReverseLabel() public {
        assertTrue(registry.available("my-awesome-project"));
        vm.expectEmit(true, true, false, true, address(registry));
        emit IShortLinkRegistry.LinkIssued(keccak256("my-awesome-project"), "my-awesome-project", BASE, ORG, 1);
        _issue("my-awesome-project", ORG, 1);
        _assertLink("my-awesome-project", BASE, ORG, 1);
        assertEq(registry.labelOf(BASE, ORG, 1), "my-awesome-project");
        assertFalse(registry.available("my-awesome-project"));
    }

    function test_issueRefusesTakenLabel() public {
        _issue("taken", ORG, 1);
        vm.prank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.LabelTaken.selector, "taken"));
        registry.issue("taken", BASE, ORG, 2);
        _assertLink("taken", BASE, ORG, 1);
    }

    /// A retried issue for a project that already has a label reverts instead of handing it a second one.
    function test_issueRefusesSecondLabelForProject() public {
        _issue("first", ORG, 1);
        vm.prank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.ProjectHasLabel.selector, BASE, ORG, 1));
        registry.issue("second", BASE, ORG, 1);
        assertTrue(registry.available("second"));
    }

    /// The same token id in another org, or on another chain, is another project.
    function test_projectsAreChainOrgAndTokenId() public {
        _issue("a", ORG, 1);
        _issue("b", ORG2, 1);
        vm.prank(ISSUER);
        registry.issue("c", 1, ORG, 1);
        assertEq(registry.labelOf(BASE, ORG, 1), "a");
        assertEq(registry.labelOf(BASE, ORG2, 1), "b");
        assertEq(registry.labelOf(1, ORG, 1), "c");
    }

    function test_issueRefusesZeroChainOrOrg() public {
        vm.startPrank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.InvalidProject.selector, 0, ORG, 1));
        registry.issue("a", 0, ORG, 1);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.InvalidProject.selector, BASE, address(0), 1));
        registry.issue("a", BASE, address(0), 1);
        vm.stopPrank();
    }

    function test_tokenIdZeroAndMaxAreProjects() public {
        _issue("zero", ORG, 0);
        _issue("max", ORG, type(uint256).max);
        _assertLink("zero", BASE, ORG, 0);
        _assertLink("max", BASE, ORG, type(uint256).max);
    }

    function test_strangerCannotIssue() public {
        vm.prank(STRANGER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.UnauthorizedIssuer.selector, STRANGER));
        registry.issue("a", BASE, ORG, 1);
    }

    // ---------------------------------------------------------------- revoke

    function test_revokeTakesLinkDownAndKeepsItFromIssuers() public {
        _issue("gone", ORG, 1);
        vm.expectEmit(true, false, false, true, address(registry));
        emit IShortLinkRegistry.LinkRevoked(keccak256("gone"), "gone");
        vm.prank(OWNER);
        registry.revoke("gone");

        _assertLink("gone", 0, address(0), 0);
        assertEq(registry.labelOf(BASE, ORG, 1), "");
        assertFalse(registry.available("gone"));
        vm.startPrank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.LabelTaken.selector, "gone"));
        registry.issue("gone", BASE, ORG2, 9);
        // The revoked project cannot be handed a fresh label by an issuer either.
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.ProjectHasLabel.selector, BASE, ORG, 1));
        registry.issue("other", BASE, ORG, 1);
        vm.stopPrank();
    }

    function test_onlyOwnerRevokes() public {
        _issue("a", ORG, 1);
        vm.prank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, ISSUER));
        registry.revoke("a");
    }

    function test_revokeRefusesUnissuedOrInvalidLabel() public {
        vm.startPrank(OWNER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.LabelNotIssued.selector, "never"));
        registry.revoke("never");
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.InvalidLabel.selector, "Never"));
        registry.revoke("Never");
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- repoint

    function test_repointMovesLabelAndFreesPreviousProject() public {
        _issue("moved", ORG, 1);
        vm.expectEmit(true, true, false, true, address(registry));
        emit IShortLinkRegistry.LinkRepointed(keccak256("moved"), "moved", BASE, ORG2, 7);
        vm.prank(OWNER);
        registry.repoint("moved", BASE, ORG2, 7);

        _assertLink("moved", BASE, ORG2, 7);
        assertEq(registry.labelOf(BASE, ORG2, 7), "moved");
        assertEq(registry.labelOf(BASE, ORG, 1), "");
        _issue("fresh", ORG, 1);
        assertEq(registry.labelOf(BASE, ORG, 1), "fresh");
    }

    function test_repointRevivesRevokedLabel() public {
        _issue("back", ORG, 1);
        vm.startPrank(OWNER);
        registry.revoke("back");
        registry.repoint("back", BASE, ORG, 1);
        vm.stopPrank();
        _assertLink("back", BASE, ORG, 1);
        assertEq(registry.labelOf(BASE, ORG, 1), "back");
    }

    function test_repointRefusesProjectWithAnotherLabel() public {
        _issue("a", ORG, 1);
        _issue("b", ORG, 2);
        vm.prank(OWNER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.ProjectHasLabel.selector, BASE, ORG, 2));
        registry.repoint("a", BASE, ORG, 2);
        _assertLink("a", BASE, ORG, 1);
    }

    function test_repointRefusesUnissuedOrInvalidAndStrangers() public {
        _issue("a", ORG, 1);
        vm.prank(ISSUER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.OwnableUnauthorizedAccount.selector, ISSUER));
        registry.repoint("a", BASE, ORG2, 1);
        vm.startPrank(OWNER);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.LabelNotIssued.selector, "never"));
        registry.repoint("never", BASE, ORG2, 1);
        vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.InvalidProject.selector, BASE, address(0), 1));
        registry.repoint("a", BASE, address(0), 1);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------- labels

    function test_labelRules() public {
        string[8] memory good = ["a", "0", "abc", "a-b", "my-awesome-project", "a1-b2-c3", "123", "ab-c"];
        for (uint256 i; i < good.length; ++i) {
            assertTrue(registry.available(good[i]), good[i]);
        }
        string[11] memory bad = ["", "-a", "a-", "A", "a b", "a.b", "a_b", "xn--a", "ab--c", unicode"café", "\x00"];
        for (uint256 i; i < bad.length; ++i) {
            assertFalse(registry.available(bad[i]), bad[i]);
            vm.prank(ISSUER);
            vm.expectRevert(abi.encodeWithSelector(IShortLinkRegistry.InvalidLabel.selector, bad[i]));
            registry.issue(bad[i], BASE, ORG, i);
        }
    }

    function test_labelLengthLimit() public {
        string memory max = _repeat("a", 63);
        assertTrue(registry.available(max));
        assertFalse(registry.available(_repeat("a", 64)));
        _issue(max, ORG, 1);
        _assertLink(max, BASE, ORG, 1);
    }

    /// `--` is refused only as the 3rd and 4th characters, as ENSIP-15 does.
    function test_doubleHyphenElsewhereIsALabel() public view {
        assertTrue(registry.available("a--b"));
        assertTrue(registry.available("abc--d"));
        assertFalse(registry.available("ab--"));
    }

    function test_linkOfInvalidOrUnissuedIsZero() public view {
        _assertLink("never", 0, address(0), 0);
        _assertLink("NEVER", 0, address(0), 0);
        _assertLink("", 0, address(0), 0);
    }

    function testFuzz_labelRulesMatchReference(bytes memory raw) public view {
        assertEq(registry.available(string(raw)), _referenceIsLabel(raw));
    }

    function testFuzz_labelRulesMatchReferenceNearValid(uint8 len, uint256 seed) public view {
        bytes memory alphabet = "abz09-A.";
        uint256 n = uint256(len) % 66;
        bytes memory b = new bytes(n);
        for (uint256 i; i < n; ++i) {
            b[i] = alphabet[uint256(keccak256(abi.encode(seed, i))) % alphabet.length];
        }
        assertEq(registry.available(string(b)), _referenceIsLabel(b));
    }

    function _referenceIsLabel(bytes memory b) internal pure returns (bool) {
        if (b.length < 1 || b.length > 63) return false;
        for (uint256 i; i < b.length; ++i) {
            uint8 c = uint8(b[i]);
            bool ok = (c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39) || c == 0x2d;
            if (!ok) return false;
        }
        if (b[0] == "-" || b[b.length - 1] == "-") return false;
        if (b.length >= 4 && b[2] == "-" && b[3] == "-") return false;
        return true;
    }

    function _repeat(string memory s, uint256 n) internal pure returns (string memory out) {
        for (uint256 i; i < n; ++i) {
            out = string.concat(out, s);
        }
    }
}
