// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {LibZip} from "solady/utils/LibZip.sol";
import {IChunkStore} from "@abxfs/core/interfaces/IChunkStore.sol";
import {IFileStore} from "@abxfs/core/interfaces/IFileStore.sol";
import {IDirectoryStore} from "@abxfs/core/interfaces/IDirectoryStore.sol";
import {ContentLayer} from "./fork/ContentLayer.sol";
import {ProjectPresentation} from "../src/ProjectPresentation.sol";
import {IProjectPresentation} from "../src/interfaces/IProjectPresentation.sol";
import {
    PresentationFactoryMock,
    PresentationHookMock,
    PresentationOrgMock,
    PresentationIpfsMock
} from "./ProjectPresentation.t.sol";

/// @dev `ProjectPresentation` is built over a native reader, an immutable constructor argument. Built over
///      `ContentReaderV2` instead of `ContentReader` (both from the companion package's own artifacts, over the same
///      content layer), it previews every target the same: the same status, MIME type and bytes. No deployed
///      presentation changes: a presentation over `ContentReaderV2` would be a new contract, at a new address.
contract PresentationContentV2Test is Test {
    address constant CHUNKS = 0x56317b1F45E4c15310135Ea72Fa4d768ca902BCc;
    address constant RAW = 0x3C3AE36F5d8Aff2Dd60c37cA9103D93803c4c844;
    address constant FASTLZ = 0x80a4Ec4A4F98358022A5a060F7cB467188fb68E1;
    address constant FILES = 0x8b6077a1d6953D96687005B9408D56A655b4d155;
    address constant DIRS = 0x4273E4E078F47303Ca15b11959eeb61F3FC94c11;
    ProjectPresentation overV1;
    ProjectPresentation overV2;
    PresentationHookMock hook;
    PresentationOrgMock org;

    function setUp() public {
        ContentLayer.deploy();
        address v1 =
            deployCode("../contracts-companion/out/ContentReader.sol/ContentReader.json", abi.encode(DIRS, FILES));
        address v2 = deployCode(
            "../contracts-companion/out/ContentReaderV2.sol/ContentReaderV2.json", abi.encode(DIRS, FILES, RAW)
        );
        PresentationFactoryMock factory = new PresentationFactoryMock();
        hook = new PresentationHookMock(address(factory), FILES, DIRS);
        org = new PresentationOrgMock(address(hook), address(this));
        PresentationIpfsMock resolver = new PresentationIpfsMock(FILES, DIRS);
        overV1 = new ProjectPresentation(v1, address(resolver), "https://fs.abx.io");
        overV2 = new ProjectPresentation(v2, address(resolver), "https://fs.abx.io");
        overV1.setMethod(address(org), 0, IProjectPresentation.Method.Embedded);
        overV2.setMethod(address(org), 0, IProjectPresentation.Method.Embedded);
    }

    function _file(bytes memory body, bool compressed, uint256 chunkBytes, bytes32 codec) internal returns (bytes32) {
        bytes memory records = hex"00";
        for (uint256 offset; offset < body.length; offset += chunkBytes) {
            uint256 n = body.length - offset;
            if (n > chunkBytes) n = chunkBytes;
            bytes memory data = new bytes(n);
            assembly ("memory-safe") {
                mcopy(add(data, 32), add(add(body, 32), offset), n)
            }
            bytes32 chunk = IChunkStore(CHUNKS)
                .write(
                    compressed ? FASTLZ : RAW, compressed ? LibZip.flzCompress(data) : data, keccak256(data), uint48(n)
                );
            records = bytes.concat(records, abi.encodePacked(chunk, uint48(n)));
        }
        bytes32 node = IFileStore(FILES).putChunkNode(records);
        return IFileStore(FILES).createFile(node, "text/html", codec, codec == 0 ? bytes32(0) : keccak256(body));
    }

    /// @dev Both presentations preview the published target alike; returns the shared status.
    function _same() internal view returns (IProjectPresentation.Status status, bytes memory data) {
        (bool ok1, bytes memory r1) =
            address(overV1).staticcall(abi.encodeCall(IProjectPresentation.preview, (address(org), 0)));
        (bool ok2, bytes memory r2) =
            address(overV2).staticcall(abi.encodeCall(IProjectPresentation.preview, (address(org), 0)));
        assertTrue(ok1 && ok2, "both preview");
        assertEq(r2, r1, "the same preview");
        (status,, data) = abi.decode(r2, (IProjectPresentation.Status, string, bytes));
    }

    function test_embeddedFilesPreviewAlike() public {
        bytes memory body = new bytes(102_400);
        for (uint256 i; i < body.length; ++i) {
            body[i] = bytes1(uint8(i * 7));
        }
        for (uint256 compressed; compressed <= 1; ++compressed) {
            hook.publish(_file(body, compressed == 1, 2048, bytes32(0)));
            (IProjectPresentation.Status status, bytes memory data) = _same();
            assertEq(uint256(status), uint256(IProjectPresentation.Status.Ready));
            assertEq(data, body);
        }
        hook.publish(_file(body, false, 24_000, bytes32(0)));
        (, bytes memory whole) = _same();
        assertEq(whole, body);
    }

    function test_directoriesCodecsAndMissingTargetsPreviewAlike() public {
        bytes memory index = "<!doctype html><p>index</p>";
        bytes memory other = "<!doctype html><p>selected file</p>";
        bytes32 indexFile = _file(index, true, 2048, bytes32(0));
        bytes32 otherFile = _file(other, false, 2048, bytes32(0));
        bytes memory node = abi.encodePacked(
            hex"00",
            uint16(2),
            uint16(0),
            uint16(40),
            uint8(6),
            "a.html",
            uint8(0),
            otherFile,
            uint8(10),
            "index.html",
            uint8(0),
            indexFile
        );
        hook.publish(IDirectoryStore(DIRS).createDirectory(IDirectoryStore(DIRS).putEntryNode(node)));
        (, bytes memory data) = _same();
        assertEq(data, index);
        overV1.setTarget(address(org), 0, IProjectPresentation.Selection.Latest, 0, "", "a.html");
        overV2.setTarget(address(org), 0, IProjectPresentation.Selection.Latest, 0, "", "a.html");
        (, data) = _same();
        assertEq(data, other);
        overV1.setTarget(address(org), 0, IProjectPresentation.Selection.Latest, 0, "", "missing.html");
        overV2.setTarget(address(org), 0, IProjectPresentation.Selection.Latest, 0, "", "missing.html");
        (IProjectPresentation.Status status,) = _same();
        assertEq(uint256(status), uint256(IProjectPresentation.Status.InvalidTarget));
        overV1.setTarget(address(org), 0, IProjectPresentation.Selection.Latest, 0, "", "");
        overV2.setTarget(address(org), 0, IProjectPresentation.Selection.Latest, 0, "", "");

        hook.publish(IDirectoryStore(DIRS).createDirectory(bytes32(0)));
        (status,) = _same();
        assertEq(uint256(status), uint256(IProjectPresentation.Status.InvalidTarget));
        hook.publish(_file("gzip bytes", false, 2048, bytes32("gzip")));
        (status,) = _same();
        assertEq(uint256(status), uint256(IProjectPresentation.Status.UnsupportedCodec));
    }
}
