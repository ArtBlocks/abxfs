// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";

import {IFileStore} from "@abxfs/core/interfaces/IFileStore.sol";
import {DeployReader} from "../script/DeployReader.s.sol";
import {DeployReaderV2} from "../script/DeployReaderV2.s.sol";
import {ContentReader} from "../src/ContentReader.sol";
import {Deploy as CoreDeploy} from "@abxfs/core-script/Deploy.s.sol";
import {GasMeter} from "./FileDataReader.t.sol";

/// @dev `ContentReaderV2`, deployed at its pin over the canonical content layer of a live chain, against the
///      `ContentReader` deployed there, on real content: the 13 AB500 libraries (gzip files under one directory root on
///      Ethereum, Sepolia, Base, Base Sepolia, Arbitrum One and Robinhood). Both readers refuse a gzip file alike; to
///      read the real chunks as content, each library's chunk tree is also bound as a file without a codec, in the
///      fork's own state (nothing is sent to the chain). Takes `ABXFS_FORK_RPC_URL`, else `ABXFS_RPC_URL_1`, else
///      `ABXFS_RPC_URL_84532`; skipped without one, or where either reader's chain has no content layer or no
///      `ContentReader`. `setUp` (the deploy script) also requires the code at the pin to be this build's.
contract ContentReaderV2ForkTest is Test {
    bytes32 internal constant AB500_ROOT = 0x60cdc71765dc6954ebc3dcc4545d92a04d5a09ebd891bb02333d95ba0c39fa2d;
    uint256 internal constant MAX = type(uint256).max;

    address internal v1;
    address internal v2;
    IFileStore internal fileStore;

    function setUp() public {
        string memory url = vm.envOr("ABXFS_FORK_RPC_URL", string(""));
        if (bytes(url).length == 0) url = vm.envOr("ABXFS_RPC_URL_1", string(""));
        if (bytes(url).length == 0) url = vm.envOr("ABXFS_RPC_URL_84532", string(""));
        if (bytes(url).length == 0) vm.skip(true);
        vm.createSelectFork(url);
        CoreDeploy.Addresses memory core = new CoreDeploy().pinned();
        DeployReader readerScript = new DeployReader();
        if (core.fileStore.code.length == 0 || readerScript.pinned().code.length == 0) vm.skip(true);
        v1 = readerScript.runWith(core.fileStore, core.directoryStore);
        v2 = new DeployReaderV2().runWith(core.fileStore, core.directoryStore, core.sstore2Backend);
        fileStore = IFileStore(core.fileStore);
    }

    function names() internal pure returns (string[13] memory) {
        return [
            "aframe-1.2.0.min.js",
            "babylon-5.0.0.min.js",
            "p5-1.0.0.min.js",
            "p5-1.9.0.min.js",
            "paper-0.12.15.min.js",
            "processing-1.4.6.min.js",
            "regl-2.1.0.min.js",
            "three-0.124.0.min.js",
            "three-0.160.0.min.js",
            "three-0.167.0.module.min.js",
            "tone-14.8.15.js",
            "twemoji-14.0.2.min.js",
            "zdog-1.1.2.min.js"
        ];
    }

    /// @dev Both readers answer `data` alike; returns the answer.
    function same(bytes memory data) internal view returns (bool ok, bytes memory ret) {
        (bool ok1, bytes memory ret1) = v1.staticcall(data);
        (ok, ret) = v2.staticcall(data);
        assertEq(ok, ok1, "the readers disagree on success");
        assertEq(ret, ret1, "the readers return or revert different bytes");
    }

    function lookup(string memory name) internal view returns (bytes32 cid) {
        (cid,) = ContentReader(v1).resolve(AB500_ROOT, name);
    }

    /// The root and every library resolve alike; every read of a gzip library is refused alike, codec first.
    function test_ab500ResolvesAndRefusesAlike() public view {
        (bool ok, bytes memory ret) = same(abi.encodeCall(ContentReader.resolve, (AB500_ROOT, "")));
        assertTrue(ok);
        assertEq(ret, abi.encode(AB500_ROOT, true));
        bytes memory gzip = abi.encodeWithSelector(ContentReader.CodecNotSupported.selector, bytes32("gzip"));
        string[13] memory n = names();
        for (uint256 i; i < n.length; i++) {
            (ok, ret) = same(abi.encodeCall(ContentReader.resolve, (AB500_ROOT, n[i])));
            assertTrue(ok, n[i]);
            (bytes32 cid,) = abi.decode(ret, (bytes32, bool));
            (, ret) = same(abi.encodeCall(ContentReader.readPath, (AB500_ROOT, n[i], MAX, MAX)));
            assertEq(ret, gzip, n[i]);
            (, ret) = same(abi.encodeCall(ContentReader.readFile, (cid, 0, 0)));
            assertEq(ret, gzip, n[i]);
            (, ret) = same(abi.encodeCall(ContentReader.readFileRange, (cid, MAX, 1, 0, 0)));
            assertEq(ret, gzip, n[i]);
        }
        (ok,) = same(abi.encodeCall(ContentReader.readPath, (AB500_ROOT, "", MAX, MAX)));
        assertFalse(ok, "no index.html");
        (ok,) = same(abi.encodeCall(ContentReader.readPath, (AB500_ROOT, "missing.js", MAX, MAX)));
        assertFalse(ok);
    }

    /// Every library's real chunks, bound without the codec, read whole and in pages of 99,999 bytes (cutting chunks)
    /// alike by both readers, and hash to the uploaded gzip bytes.
    function test_ab500ChunksReadAlikeAsContent() public {
        string[13] memory n = names();
        for (uint256 i; i < n.length; i++) {
            bytes32 cid = asContent(lookup(n[i]));
            this.compareWholeAndPages(cid, n[i]);
        }
    }

    /// @dev External, so each library uses a fresh call frame's memory.
    function compareWholeAndPages(bytes32 cid, string memory name) external view {
        IFileStore.FileInfo memory info = fileStore.getFileInfo(cid);
        (bool ok, bytes memory ret) = same(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)));
        assertTrue(ok, name);
        (, bytes memory whole) = abi.decode(ret, (string, bytes));
        assertEq(whole.length, info.size, name);
        (, ret) = same(abi.encodeCall(ContentReader.readFile, (cid, info.size - 1, MAX)));
        assertEq(ret, abi.encodeWithSelector(ContentReader.ByteLimitExceeded.selector, info.size, info.size - 1));
        for (uint256 start; start < info.size; start += 99_999) {
            uint256 length = start + 99_999 > info.size ? info.size - start : 99_999;
            (ok, ret) = same(abi.encodeCall(ContentReader.readFileRange, (cid, start, length, MAX, MAX)));
            assertTrue(ok, name);
            (, bytes memory part) = abi.decode(ret, (string, bytes));
            assertEq(keccak256(part), keccak256(slice(whole, start, length)), name);
        }
        (, ret) = same(abi.encodeCall(ContentReader.readFileRange, (cid, info.size, 0, 0, 0)));
        assertEq(ret, abi.encode("application/javascript", bytes("")));
    }

    /// Cold gas for Babylon's 904,335 bytes in 42 raw chunks, bound without its codec: one reader per test, so neither
    /// warms the other.
    function test_babylonGasContentReader() public {
        bytes32 cid = asContent(lookup("babylon-5.0.0.min.js"));
        emit log_named_uint(
            "babylon readFile, ContentReader",
            new GasMeter().measure(v1, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)))
        );
    }

    function test_babylonGasContentReaderV2() public {
        bytes32 cid = asContent(lookup("babylon-5.0.0.min.js"));
        emit log_named_uint(
            "babylon readFile, ContentReaderV2",
            new GasMeter().measure(v2, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)))
        );
    }

    /// @dev The same chunk tree and MIME type as `cid`, bound as a file without a codec (in the fork's state only).
    function asContent(bytes32 cid) internal returns (bytes32) {
        IFileStore.FileInfo memory info = fileStore.getFileInfo(cid);
        return fileStore.createFile(info.root, info.mimeType, 0, 0);
    }

    function slice(bytes memory src, uint256 start, uint256 len) internal pure returns (bytes memory out) {
        out = new bytes(len);
        assembly ("memory-safe") {
            mcopy(add(out, 0x20), add(add(src, 0x20), start), len)
        }
    }
}
