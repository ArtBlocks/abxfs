// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseCompanionTest} from "./Base.t.sol";
import {GasMeter} from "./FileDataReader.t.sol";
import {ContentReader} from "../src/ContentReader.sol";
import {ContentReaderV2} from "../src/ContentReaderV2.sol";

/// @notice What `ContentReaderV2` costs against `ContentReader` for the same calls. Each call is measured by `GasMeter`,
///         a raw static call whose return data is never copied, so the size of what a reader returns costs the test
///         nothing. "Warm" measures after both readers have read the file once (every account and slot warm); "cold"
///         after `vm.cool` on the stores, the backends, every chunk contract and both readers, which cools their storage
///         slots but leaves the accounts themselves warm. So "cold" understates the saving: each account `ContentReader`
///         touches and `ContentReaderV2` does not would cost another 2,500 gas on a fully cold call (the fork test's
///         Babylon figures are fully cold). Every read is also checked for the same return bytes from both readers.
contract ContentReaderV2GasTest is BaseCompanionTest {
    ContentReader internal v1;
    ContentReaderV2 internal v2;
    GasMeter internal meter;

    uint256 internal constant MAX = type(uint256).max;

    function setUp() public override {
        super.setUp();
        v1 = new ContentReader(address(directoryStore), address(fileStore));
        v2 = new ContentReaderV2(address(directoryStore), address(fileStore), address(raw));
        meter = new GasMeter();
    }

    /// @dev Both readers' gas for `data`, warm or cold, after checking they return the same bytes.
    function gasOf(bytes memory data, bytes32 cid, bool cold) internal returns (uint256 g1, uint256 g2) {
        (bool ok1, bytes memory r1) = address(v1).staticcall(data);
        (bool ok2, bytes memory r2) = address(v2).staticcall(data);
        assertTrue(ok1 && ok2, "both read");
        assertEq(r2, r1, "the same bytes");
        if (cold) coolFile(cid);
        g1 = meter.measure(address(v1), data);
        if (cold) coolFile(cid);
        g2 = meter.measure(address(v2), data);
    }

    function coolFile(bytes32 cid) internal {
        bytes32[] memory ids = fileStore.getChunkIds(cid, 0, fileStore.chunkCount(cid));
        for (uint256 i; i < ids.length; i++) {
            (,, bytes32 pointer,) = chunkStore.recordOf(ids[i]);
            if (uint256(pointer) >> 160 == 0) vm.cool(address(uint160(uint256(pointer))));
        }
        vm.cool(address(chunkStore));
        vm.cool(address(fileStore));
        vm.cool(address(directoryStore));
        vm.cool(address(raw));
        vm.cool(address(flz));
        vm.cool(address(v1));
        vm.cool(address(v2));
    }

    function report(string memory label, uint256 g1, uint256 g2) internal {
        emit log_named_string("read", label);
        emit log_named_uint("  ContentReader  ", g1);
        emit log_named_uint("  ContentReaderV2", g2);
        if (g2 <= g1) emit log_named_uint("  saved, percent ", (g1 - g2) * 100 / g1);
        else emit log_named_uint("  MORE GAS       ", g2 - g1);
    }

    function rawFile(uint256 size) internal returns (bytes32) {
        return writeFile(deterministicBytes(size, "gas v2"), "application/octet-stream");
    }

    /// @dev A file of FastLZ chunks of 24,000 bytes, or alternately raw and FastLZ when `mixed`.
    function flzFile(uint256 size, bool mixed) internal returns (bytes32) {
        bytes memory content =
            mixed ? bytes.concat(runBytes(size / 2), deterministicBytes(size - size / 2, "gas mixed")) : runBytes(size);
        uint256 n = (size + 23_999) / 24_000;
        bytes32[] memory ids = new bytes32[](n);
        uint256[] memory sizes = new uint256[](n);
        for (uint256 i; i < n; i++) {
            sizes[i] = i + 1 == n ? size - i * 24_000 : 24_000;
            bytes memory piece = slice(content, i * 24_000, sizes[i]);
            ids[i] = mixed && i % 2 == 1 ? rawChunk(piece) : flzChunk(piece);
        }
        return createFileFromChunks(ids, sizes, "text/plain");
    }

    /// Raw SSTORE2 files of 50 KB, 300 KB and 900 KB, read whole, warm.
    function test_gasWholeRawFilesWarm() public {
        uint256[3] memory sizes = [uint256(50_000), 300_000, 900_000];
        string[3] memory labels =
            ["readFile, 50 KB raw, warm", "readFile, 300 KB raw, warm", "readFile, 900 KB raw, warm"];
        for (uint256 i; i < sizes.length; i++) {
            bytes32 cid = rawFile(sizes[i]);
            (uint256 g1, uint256 g2) = gasOf(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)), cid, false);
            report(labels[i], g1, g2);
            assertLt(g2 * 15, g1, "at least 15 times cheaper");
        }
    }

    /// The same files, cold.
    function test_gasWholeRawFilesCold() public {
        uint256[3] memory sizes = [uint256(50_000), 300_000, 900_000];
        string[3] memory labels =
            ["readFile, 50 KB raw, cold", "readFile, 300 KB raw, cold", "readFile, 900 KB raw, cold"];
        for (uint256 i; i < sizes.length; i++) {
            bytes32 cid = rawFile(sizes[i]);
            (uint256 g1, uint256 g2) = gasOf(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)), cid, true);
            report(labels[i], g1, g2);
            assertLt(g2 * 8, g1, "at least 8 times cheaper");
        }
    }

    /// FastLZ chunks still go through `ChunkStore.read`, where inflating dominates: the saving is the copies and the
    /// memory around it. Mixed files save the raw half in full.
    function test_gasFastLzAndMixedFiles() public {
        bytes32 cid = flzFile(300_000, false);
        (uint256 g1, uint256 g2) = gasOf(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)), cid, false);
        report("readFile, 300 KB FastLZ, warm", g1, g2);
        assertLt(g2 * 10, g1 * 9, "at least 10% cheaper");
        cid = flzFile(300_000, true);
        (g1, g2) = gasOf(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)), cid, false);
        report("readFile, 300 KB alternating raw and FastLZ, warm", g1, g2);
        assertLt(g2 * 10, g1 * 8, "at least 20% cheaper");
    }

    /// None of these reads costs more: the smallest files, single chunks of each kind, the most chunks, ranges, paths
    /// and resolution, warm and cold. Not every read is cheaper: a small file of tiny chunks that are not raw can cost
    /// slightly more (`ContentReaderV2Hostile.t.sol`, `test_aSmallFastLzFileMayCostV2SlightlyMore`).
    function test_theseReadsAreNeverWorse() public {
        bytes32 one = writeFile("x", "text/plain");
        bytes memory content = deterministicBytes(700 * 16, "gas tiny");
        uint256[] memory sizes = new uint256[](700);
        for (uint256 i; i < 700; i++) {
            sizes[i] = 16;
        }
        uint256[] memory oneSize = new uint256[](1);
        oneSize[0] = 1;
        uint256[] memory hundred = new uint256[](1);
        hundred[0] = 100;
        bytes32 big = rawFile(100_000);
        string[] memory names = new string[](1);
        bytes32[] memory cids = new bytes32[](1);
        bool[] memory dirs = new bool[](1);
        (names[0], cids[0]) = ("index.html", one);
        bytes32 site = writeDir(names, cids, dirs);

        uint256 worse;
        worse += check("readFile, 1 byte, raw", one, abi.encodeCall(ContentReader.readFile, (one, MAX, MAX)));
        bytes32 cid = writeFileSized("y", oneSize, true, "text/plain");
        worse += check("readFile, 1 byte, FastLZ", cid, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)));
        cid = writeFileSized(runBytes(100), hundred, true, "text/plain");
        worse += check("readFile, 100 bytes, FastLZ", cid, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)));
        cid = writeFileChunked("ab", 1, "text/plain");
        worse += check(
            "readFile, two raw chunks of 1 byte", cid, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX))
        );
        cid = writeFile(deterministicBytes(32, "word"), "text/plain");
        worse += check("readFile, 32 bytes, raw", cid, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)));
        cid = writeFile("", "text/plain");
        worse += check("readFile, empty file", cid, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)));
        cid = writeFileChunked(content, 16, "text/plain");
        worse += check(
            "readFile, 700 raw chunks of 16 bytes", cid, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX))
        );
        cid = writeFileSized(content, sizes, true, "text/plain");
        worse += check(
            "readFile, 700 FastLZ chunks of 16 bytes", cid, abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX))
        );
        worse += check(
            "readFileRange, the whole of a 1-byte file",
            one,
            abi.encodeCall(ContentReader.readFileRange, (one, 0, 1, MAX, MAX))
        );
        worse += check(
            "readFileRange, 100 bytes inside one chunk",
            big,
            abi.encodeCall(ContentReader.readFileRange, (big, 30_000, 100, MAX, MAX))
        );
        worse += check(
            "readFileRange, 1,000 bytes across two chunks",
            big,
            abi.encodeCall(ContentReader.readFileRange, (big, 24_000, 1_000, MAX, MAX))
        );
        worse += check(
            "readFileRange, zero length", big, abi.encodeCall(ContentReader.readFileRange, (big, 50_000, 0, MAX, MAX))
        );
        worse += check(
            "readPath, a directory's index.html", one, abi.encodeCall(ContentReader.readPath, (site, "", MAX, MAX))
        );
        worse += check(
            "readPath, an exact path", one, abi.encodeCall(ContentReader.readPath, (site, "index.html", MAX, MAX))
        );
        worse += check("resolve", one, abi.encodeCall(ContentReader.resolve, (site, "index.html")));
        assertEq(worse, 0, "reads that cost more");
    }

    /// Small pages stored as one FastLZ chunk, and raw files on both sides of the 256-byte direct-copy line.
    function test_gasIsNeverWorseForSmallPages() public {
        uint256 worse;
        bytes32 cid;
        bytes memory page = bytes(
            "<!doctype html><html><head><meta charset=utf-8><title>t</title></head><body><p>hello hello world</p>"
            "<p>hello hello world</p><p>hello hello world</p><p>hello hello world</p><p>hello hello world</p></body></html>"
        );
        uint256[2] memory pageSizes = [uint256(150), 230];
        for (uint256 i; i < pageSizes.length; i++) {
            uint256[] memory ps = new uint256[](1);
            ps[0] = pageSizes[i];
            cid = writeFileSized(slice(page, 0, pageSizes[i]), ps, true, "text/html");
            worse += check(
                string.concat("readFile, ", vm.toString(pageSizes[i]), "-byte HTML page, one FastLZ chunk"),
                cid,
                abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX))
            );
        }
        uint256[3] memory edges = [uint256(255), 256, 257];
        for (uint256 i; i < edges.length; i++) {
            cid = writeFile(deterministicBytes(edges[i], "edge"), "text/plain");
            worse += check(
                string.concat("readFile, ", vm.toString(edges[i]), " bytes, raw"),
                cid,
                abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX))
            );
        }
        assertEq(worse, 0, "reads that cost more");
    }

    /// @dev Reports both readers' gas for `data`, warm and cold; returns how many of the two cost more in v2.
    function check(string memory label, bytes32 cid, bytes memory data) internal returns (uint256 worse) {
        (uint256 w1, uint256 w2) = gasOf(data, cid, false);
        (uint256 c1, uint256 c2) = gasOf(data, cid, true);
        report(string.concat(label, ", warm"), w1, w2);
        report(string.concat(label, ", cold"), c1, c2);
        if (w2 > w1) ++worse;
        if (c2 > c1) ++worse;
        if (worse != 0) emit log_named_string("COSTS MORE", label);
    }
}
