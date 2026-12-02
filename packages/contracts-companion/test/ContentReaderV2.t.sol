// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseCompanionTest, UnreadableBackend} from "./Base.t.sol";
import {ReaderHook, ReaderOrg} from "./ContentReader.t.sol";
import {HighBitsBackend} from "./FileDataReader.t.sol";
import {ContentReader} from "../src/ContentReader.sol";
import {ContentReaderV2} from "../src/ContentReaderV2.sol";
import {AbxContentReader} from "../src/AbxContentReader.sol";
import {FileStore} from "@abxfs/core/FileStore.sol";
import {DirectoryStore} from "@abxfs/core/DirectoryStore.sol";
import {IChunkStore} from "@abxfs/core/interfaces/IChunkStore.sol";
import {IFileStore} from "@abxfs/core/interfaces/IFileStore.sol";
import {IStorageBackend} from "@abxfs/core/interfaces/IStorageBackend.sol";
import {LibZip} from "solady/utils/LibZip.sol";
import {SSTORE2} from "solady/utils/SSTORE2.sol";

/// @dev A readable backend that serves each input honestly while ChunkStore records it, then misbehaves however a test
///      sets. A backend may change its behaviour at any time; ChunkStore is what must contain it, for both readers.
contract MisbehavingBackend is IStorageBackend {
    error Refused(bytes32 pointer);

    uint256 internal constant HONEST = 0;

    mapping(bytes32 => bytes) internal held;
    uint256 public mode;

    function setMode(uint256 m) external {
        mode = m;
    }

    function store(bytes calldata input, address) external returns (bytes32 pointer) {
        pointer = keccak256(input);
        held[pointer] = input;
    }

    function readable() external pure returns (bool) {
        return true;
    }

    function retrieve(bytes32 pointer) external view returns (bytes memory) {
        bytes memory d = held[pointer];
        uint256 m = mode;
        if (m == HONEST) return d;
        if (m == 1) revert Refused(pointer);
        if (m == 2) revert();
        if (m == 3) {
            assembly ("memory-safe") {
                invalid() // spends all the gas it was given
            }
        }
        bytes memory r = abi.encode(d);
        if (m == 4) {
            assembly ("memory-safe") {
                mstore(add(r, 0x20), 0x40) // a wrong offset
                return(add(r, 0x20), mload(r))
            }
        }
        if (m == 5) {
            assembly ("memory-safe") {
                return(add(r, 0x20), sub(mload(r), 0x21)) // too short for the recorded size
            }
        }
        if (m == 6) {
            assembly ("memory-safe") {
                mstore(add(add(r, 0x20), mload(r)), 0)
                return(add(r, 0x20), add(mload(r), 0x20)) // a word too long
            }
        }
        if (m == 7) {
            assembly ("memory-safe") {
                mstore(add(r, 0x40), add(mload(add(r, 0x40)), 1)) // a wrong length field
                return(add(r, 0x20), mload(r))
            }
        }
        if (m == 8) {
            d[0] = d[0] ^ 0x01; // the right shape, the wrong bytes
            return d;
        }
        if (m == 9) {
            assembly ("memory-safe") {
                return(0, 0x100000) // a megabyte of return data
            }
        }
        if (m == 10) {
            assembly ("memory-safe") {
                return(0, 0)
            }
        }
        // 11: the right bytes, with junk in the encoding's padding.
        assembly ("memory-safe") {
            let end := add(add(r, 0x20), mload(r))
            mstore8(sub(end, 1), 0xff)
            return(add(r, 0x20), mload(r))
        }
    }

    function retrieval() external pure returns (bytes32, string memory) {
        return ("evm", "");
    }

    function maxInputSize() external pure returns (uint256) {
        return type(uint256).max;
    }
}

/// @dev A file store, chunk store and directory store in one, answering whatever records a test sets, so both readers'
///      own checks can be driven with records the real stores never hold. It answers `ContentReader`'s questions
///      (`readChunk`) and `ContentReaderV2`'s (`getChunkId`, `getChunkIds`, `recordOf`, `read`) from the same table:
///      chunk `i` has id `i + 1`, and both reads of it return the same bytes, as the real stores' do.
contract HostileReaderStores {
    IFileStore.FileInfo internal _info;
    bytes[] internal _chunks;
    uint48[] internal _recorded;
    address internal _backend;
    bytes32 internal _pointer;
    mapping(uint256 => uint256[3]) internal _located;

    function set(uint256 size, uint256 count, bytes[] memory chunks, uint48[] memory recorded) external {
        _info.size = size;
        _info.chunkCount = count;
        _info.mimeType = "text/plain";
        delete _chunks;
        delete _recorded;
        for (uint256 i; i < chunks.length; i++) {
            _chunks.push(chunks[i]);
            _recorded.push(recorded[i]);
        }
    }

    /// The backend and pointer every record names (backend zero by default: never a reader's raw backend).
    function setRecordBackend(address backend, bytes32 pointer) external {
        (_backend, _pointer) = (backend, pointer);
    }

    function setLocate(uint256 offset, uint256 index, uint256 chunkStart, uint256 chunkSize) external {
        _located[offset] = [index, chunkStart, chunkSize];
    }

    function fileStore() external view returns (address) {
        return address(this);
    }

    function chunkStore() external view returns (address) {
        return address(this);
    }

    function getFileInfo(bytes32) external view returns (IFileStore.FileInfo memory) {
        return _info;
    }

    function readChunk(bytes32, uint256 index) external view returns (bytes memory) {
        return _chunks[index];
    }

    function getChunkId(bytes32, uint256 index) external pure returns (bytes32) {
        return bytes32(index + 1);
    }

    function getChunkIds(bytes32, uint256 start, uint256 end) external pure returns (bytes32[] memory ids) {
        ids = new bytes32[](end - start);
        for (uint256 i; i < ids.length; i++) {
            ids[i] = bytes32(start + i + 1);
        }
    }

    function recordOf(bytes32 id) external view returns (address, uint48, bytes32, bytes32) {
        uint256 i = uint256(id) - 1;
        return (_backend, _recorded[i], _pointer, keccak256(_chunks[i]));
    }

    function read(bytes32 id) external view returns (bytes memory) {
        return _chunks[uint256(id) - 1];
    }

    function locateByte(bytes32, uint256 offset) external view returns (uint256, uint256, bytes32, uint256) {
        uint256[3] memory l = _located[offset];
        return (l[0], l[1], bytes32(l[0] + 1), l[2]);
    }
}

/// @dev A backend that keeps each input as SSTORE2 code, as the raw backend does, but says it is not EVM-readable: so
///      ChunkStore records its chunks without checking them and refuses to read them, and each pointer's code is exactly
///      its chunk's data, as a raw chunk's is.
contract UnreadableSstore2Backend is IStorageBackend {
    function store(bytes calldata input, address) external returns (bytes32) {
        return bytes32(uint256(uint160(SSTORE2.write(input))));
    }

    function readable() external pure returns (bool) {
        return false;
    }

    function retrieve(bytes32) external pure returns (bytes memory) {
        revert NotEvmReadable();
    }

    function retrieval() external pure returns (bytes32, string memory) {
        return ("evm-log", "");
    }

    function maxInputSize() external pure returns (uint256) {
        return 24_575;
    }
}

/// @dev A readable backend that answers honestly while ChunkStore records a chunk, then refuses whenever it is given more
///      than `ceiling` gas: a backend whose answer depends on the gas it is given.
contract GasDependentBackend is IStorageBackend {
    mapping(bytes32 => bytes) internal held;
    uint256 public ceiling;

    function setCeiling(uint256 c) external {
        ceiling = c;
    }

    function store(bytes calldata input, address) external returns (bytes32 pointer) {
        pointer = keccak256(input);
        held[pointer] = input;
    }

    function readable() external pure returns (bool) {
        return true;
    }

    function retrieve(bytes32 pointer) external view returns (bytes memory) {
        uint256 c = ceiling;
        if (c != 0 && gasleft() > c) revert();
        return held[pointer];
    }

    function retrieval() external pure returns (bytes32, string memory) {
        return ("evm", "");
    }

    function maxInputSize() external pure returns (uint256) {
        return type(uint256).max;
    }
}

/// @dev An org whose configure hook answers with too little return data.
contract ShortHook {
    function latestVersion(address, uint256) external pure returns (uint256) {
        return 1;
    }
}

/// @notice `ContentReaderV2` against `ContentReader`, call by call: every case sends the same calldata to both readers
///         over the same stores and requires the same success flag and the same return or revert bytes, and each also
///         checks that outcome against what it should be, so no case passes because both readers fail alike for some
///         other reason. Raw, FastLZ and mixed files; one- and two-level chunk trees; every range edge; limits; codecs;
///         paths and directories; projects; unreadable, tampered and misbehaving backends; inconsistent stores; and
///         fuzzing of all of it.
contract ContentReaderV2Test is BaseCompanionTest {
    ContentReader internal v1;
    ContentReaderV2 internal v2;

    uint256 internal constant MAX = type(uint256).max;
    bytes32 internal constant GZIP = "gzip";

    function setUp() public override {
        super.setUp();
        v1 = new ContentReader(address(directoryStore), address(fileStore));
        v2 = new ContentReaderV2(address(directoryStore), address(fileStore), address(raw));
    }

    // ---- the differential ----------------------------------------------

    /// @dev Sends `data` to `reference_` and `candidate` and requires the same answer, byte for byte. Returns it.
    function same(address reference_, address candidate, bytes memory data, uint256 gas)
        internal
        view
        returns (bool ok, bytes memory ret)
    {
        (bool okRef, bytes memory retRef) = reference_.staticcall{gas: gas}(data);
        (ok, ret) = candidate.staticcall{gas: gas}(data);
        assertEq(ok, okRef, "the readers disagree on success");
        assertEq(ret, retRef, "the readers return or revert different bytes");
    }

    function both(bytes memory data) internal view returns (bool, bytes memory) {
        return same(address(v1), address(v2), data, gasleft() - 100_000);
    }

    function bothReturn(bytes memory data, bytes memory expected) internal view {
        (bool ok, bytes memory ret) = both(data);
        assertTrue(ok, "expected both to succeed");
        assertEq(ret, expected, "return data");
    }

    function bothRevert(bytes memory data, bytes memory expected) internal view {
        (bool ok, bytes memory ret) = both(data);
        assertFalse(ok, "expected both to revert");
        assertEq(ret, expected, "revert data");
    }

    function fileCall(bytes32 cid, uint256 maxBytes, uint256 maxChunks) internal pure returns (bytes memory) {
        return abi.encodeCall(ContentReader.readFile, (cid, maxBytes, maxChunks));
    }

    function pathCall(bytes32 root, string memory path, uint256 maxBytes, uint256 maxChunks)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(ContentReader.readPath, (root, path, maxBytes, maxChunks));
    }

    function rangeCall(bytes32 cid, uint256 start, uint256 length, uint256 maxBytes, uint256 maxChunks)
        internal
        pure
        returns (bytes memory)
    {
        return abi.encodeCall(ContentReader.readFileRange, (cid, start, length, maxBytes, maxChunks));
    }

    function resolveCall(bytes32 root, string memory path) internal pure returns (bytes memory) {
        return abi.encodeCall(ContentReader.resolve, (root, path));
    }

    function err(bytes4 selector) internal pure returns (bytes memory) {
        return abi.encodeWithSelector(selector);
    }

    // ---- fixtures ------------------------------------------------------

    /// @dev Raw and FastLZ chunks of 9,000 / 15,000 / 15,000 / 4 bytes, so files and ranges mix both kinds.
    function mixedFile() internal returns (bytes32 cid, bytes memory content) {
        content = bytes.concat(deterministicBytes(9_000, "v2 mixed"), runBytes(30_000), bytes("tail"));
        bytes32[] memory ids = new bytes32[](4);
        uint256[] memory sizes = new uint256[](4);
        (sizes[0], sizes[1], sizes[2], sizes[3]) = (9_000, 15_000, 15_000, 4);
        ids[0] = rawChunk(slice(content, 0, 9_000));
        ids[1] = flzChunk(slice(content, 9_000, 15_000));
        ids[2] = rawChunk(slice(content, 24_000, 15_000));
        ids[3] = flzChunk(slice(content, 39_000, 4));
        cid = createFileFromChunks(ids, sizes, "text/plain");
    }

    function withCodec(bytes32 cid, bytes32 codec, bytes32 outputHash) internal returns (bytes32) {
        IFileStore.FileInfo memory info = fileStore.getFileInfo(cid);
        return fileStore.createFile(info.root, info.mimeType, codec, outputHash);
    }

    function mimeOfLength(uint256 n) internal pure returns (string memory) {
        bytes memory m = new bytes(n);
        for (uint256 i; i < n; i++) {
            m[i] = bytes1(uint8(0x61 + i % 26));
        }
        return string(m);
    }

    function one(string memory name, bytes32 cid, bool isDir) internal returns (bytes32) {
        string[] memory names = new string[](1);
        bytes32[] memory cids = new bytes32[](1);
        bool[] memory dirs = new bool[](1);
        (names[0], cids[0], dirs[0]) = (name, cid, isDir);
        return writeDir(names, cids, dirs);
    }

    /// @dev root/{index.html, libs/{a.js}, site/{index.html}, deep/a/.../a/x}, with 31 directories named `a`.
    function tree() internal returns (bytes32 root, bytes32 libs, bytes32 site, bytes32 index, bytes32 lib) {
        index = writeFile("<!doctype html><p>index</p>", "text/html");
        lib = writeFile(bytes.concat(deterministicBytes(30_000, "lib"), "end"), "text/javascript");
        libs = one("a.js", lib, false);
        site = one("index.html", writeFile("<p>site</p>", "text/html"), false);
        bytes32 deep = one("x", writeFile("deep", "text/plain"), false);
        for (uint256 i; i < 31; i++) {
            deep = one("a", deep, true);
        }
        string[] memory names = new string[](4);
        bytes32[] memory cids = new bytes32[](4);
        bool[] memory dirs = new bool[](4);
        (names[0], cids[0], dirs[0]) = ("deep", deep, true);
        (names[1], cids[1], dirs[1]) = ("index.html", index, false);
        (names[2], cids[2], dirs[2]) = ("libs", libs, true);
        (names[3], cids[3], dirs[3]) = ("site", site, true);
        root = writeDir(names, cids, dirs);
    }

    function repeat(string memory s, uint256 n, string memory sep) internal pure returns (string memory out) {
        for (uint256 i; i < n; i++) {
            out = i == 0 ? s : string.concat(out, sep, s);
        }
    }

    // ---- interface and wiring ----------------------------------------------

    /// The two readers' ABIs, constructors aside, are identical entry by entry: every function, getter and error, with
    /// its parameter names, internal types, outputs and mutability.
    function test_abiIsExactlyContentReaders() public view {
        string memory a = vm.readFile("out/ContentReader.sol/ContentReader.json");
        string memory b = vm.readFile("out/ContentReaderV2.sol/ContentReaderV2.json");
        string[] memory ea = abiEntries(a);
        string[] memory eb = abiEntries(b);
        assertEq(ea.length, 19, "ContentReader's ABI: 8 functions and 11 errors");
        assertEq(eb.length, ea.length, "entry count");
        for (uint256 i; i < ea.length; i++) {
            assertEq(eb[i], ea[i]);
        }
        string[] memory ma = vm.parseJsonKeys(a, ".methodIdentifiers");
        string[] memory mb = vm.parseJsonKeys(b, ".methodIdentifiers");
        assertEq(mb.length, ma.length, "selector count");
        for (uint256 i; i < ma.length; i++) {
            assertEq(mb[i], ma[i]);
        }
    }

    function abiEntries(string memory artifact) internal view returns (string[] memory out) {
        uint256 n;
        while (vm.keyExistsJson(artifact, string.concat(".abi[", vm.toString(n), "]"))) n++;
        out = new string[](n);
        uint256 k;
        for (uint256 i; i < n; i++) {
            string memory at = string.concat(".abi[", vm.toString(i), "]");
            string memory kind = vm.parseJsonString(artifact, string.concat(at, ".type"));
            if (keccak256(bytes(kind)) == keccak256("constructor")) continue;
            string memory e = string.concat(
                kind,
                " ",
                vm.parseJsonString(artifact, string.concat(at, ".name")),
                "(",
                params(artifact, string.concat(at, ".inputs")),
                ")"
            );
            if (vm.keyExistsJson(artifact, string.concat(at, ".outputs"))) {
                e = string.concat(e, " returns (", params(artifact, string.concat(at, ".outputs")), ")");
            }
            if (vm.keyExistsJson(artifact, string.concat(at, ".stateMutability"))) {
                e = string.concat(e, " ", vm.parseJsonString(artifact, string.concat(at, ".stateMutability")));
            }
            out[k++] = e;
        }
        assembly ("memory-safe") {
            mstore(out, k)
        }
    }

    function params(string memory artifact, string memory at) internal view returns (string memory s) {
        for (uint256 j; vm.keyExistsJson(artifact, string.concat(at, "[", vm.toString(j), "]")); j++) {
            string memory p = string.concat(at, "[", vm.toString(j), "]");
            s = string.concat(
                s,
                j == 0 ? "" : ", ",
                vm.parseJsonString(artifact, string.concat(p, ".internalType")),
                " ",
                vm.parseJsonString(artifact, string.concat(p, ".name"))
            );
        }
    }

    function test_wiringAndTheStoreMismatchCheck() public {
        assertEq(address(v2.directoryStore()), address(v1.directoryStore()));
        assertEq(address(v2.fileStore()), address(v1.fileStore()));
        bothReturn(abi.encodeWithSignature("fileStore()"), abi.encode(address(fileStore)));
        bothReturn(abi.encodeWithSignature("directoryStore()"), abi.encode(address(directoryStore)));

        // A file store other than the directory store's, with code or without: the same refusal, before anything else.
        address[2] memory others = [address(new FileStore(address(chunkStore))), address(0x123)];
        for (uint256 i; i < others.length; i++) {
            bytes memory e1 = deployError(
                abi.encodePacked(type(ContentReader).creationCode, abi.encode(address(directoryStore), others[i]))
            );
            bytes memory e2 = deployError(
                abi.encodePacked(
                    type(ContentReaderV2).creationCode, abi.encode(address(directoryStore), others[i], address(raw))
                )
            );
            assertEq(e2, e1);
            assertEq(e2, err(ContentReaderV2.StoreMismatch.selector));
        }
        // A directory store with no code: both constructors fail decoding its empty answer, with no data.
        bytes memory n1 = deployError(
            abi.encodePacked(type(ContentReader).creationCode, abi.encode(address(0x456), address(fileStore)))
        );
        bytes memory n2 = deployError(
            abi.encodePacked(
                type(ContentReaderV2).creationCode, abi.encode(address(0x456), address(fileStore), address(raw))
            )
        );
        assertEq(n2, n1);
        assertNoCodeRevert(n2, address(0x456));
    }

    /// @dev The revert of a call that decodes the empty answer of an address with no code: no data on chain. At `-vvv`
    ///      (as CI runs) forge's revert diagnostics replace it with their own message, for both readers alike.
    function assertNoCodeRevert(bytes memory ret, address target) internal pure {
        if (ret.length == 0) return;
        assertEq(
            ret,
            abi.encode(string.concat("call to non-contract address ", vm.toString(target))),
            "no data, or forge's diagnostic"
        );
    }

    function deployError(bytes memory initCode) internal returns (bytes memory e) {
        address at;
        assembly ("memory-safe") {
            at := create(0, add(initCode, 0x20), mload(initCode))
        }
        assertEq(at, address(0), "the constructor must refuse");
        e = new bytes(0);
        assembly ("memory-safe") {
            e := mload(0x40)
            mstore(e, returndatasize())
            returndatacopy(add(e, 0x20), 0, returndatasize())
            mstore(0x40, add(add(e, 0x20), and(add(returndatasize(), 0x1f), not(0x1f))))
        }
    }

    function test_unknownSelectorsAndValueAreRefusedAlike() public {
        bothRevert(hex"deadbeef", "");
        bothRevert(hex"00", "");
        bothRevert("", "");
        // Calldata too short for the arguments.
        bothRevert(abi.encodePacked(ContentReader.readFile.selector, bytes32(0)), "");
        bytes32 cid = writeFile("value", "text/plain");
        (bool ok1, bytes memory r1) = address(v1).call{value: 1}(fileCall(cid, 5, 1));
        (bool ok2, bytes memory r2) = address(v2).call{value: 1}(fileCall(cid, 5, 1));
        assertFalse(ok1 || ok2, "both refuse ETH");
        assertEq(r2, r1);
    }

    // ---- whole files -----------------------------------------------------

    function test_rawFastLzAndMixedFilesReadAlike() public {
        bytes memory rawContent = deterministicBytes(70_000, "v2 raw");
        bytes32 rawCid = writeFile(rawContent, "application/octet-stream");
        assertEq(fileStore.chunkCount(rawCid), 3);
        bothReturn(fileCall(rawCid, MAX, MAX), abi.encode("application/octet-stream", rawContent));

        bytes memory flzContent = runBytes(60_000);
        uint256[] memory sizes = new uint256[](3);
        (sizes[0], sizes[1], sizes[2]) = (20_000, 20_000, 20_000);
        bytes32 flzCid = writeFileSized(flzContent, sizes, true, "text/html; charset=utf-8");
        bothReturn(fileCall(flzCid, 60_000, 3), abi.encode("text/html; charset=utf-8", flzContent));

        (bytes32 mixedCid, bytes memory mixedContent) = mixedFile();
        bothReturn(fileCall(mixedCid, mixedContent.length, 4), abi.encode("text/plain", mixedContent));
    }

    function test_smallRepeatedAndEmptyFiles() public {
        bothReturn(fileCall(writeFile("x", "text/plain"), 1, 1), abi.encode("text/plain", bytes("x")));
        bothReturn(fileCall(writeFile("", "text/plain"), 0, 0), abi.encode("text/plain", bytes("")));
        bytes memory piece = deterministicBytes(1_000, "again");
        bytes32 id = rawChunk(piece);
        bytes32[] memory ids = new bytes32[](3);
        uint256[] memory sizes = new uint256[](3);
        (ids[0], ids[1], ids[2]) = (id, id, id);
        (sizes[0], sizes[1], sizes[2]) = (1_000, 1_000, 1_000);
        bytes32 cid = createFileFromChunks(ids, sizes, "text/plain");
        bothReturn(fileCall(cid, 3_000, 3), abi.encode("text/plain", bytes.concat(piece, piece, piece)));
    }

    /// Every data length around the word, direct-copy (256 bytes) and chunk boundaries, under MIME types around the word
    /// boundaries, against `abi.encode` of the same values: the hand-built return value is Solidity's own encoding.
    function test_returnIsTheCanonicalEncodingAtEveryBoundary() public {
        uint256[14] memory lengths = [uint256(0), 1, 2, 31, 32, 33, 63, 64, 65, 255, 256, 257, RAW_MAX, RAW_MAX + 1];
        uint256[5] memory mimes = [uint256(1), 31, 32, 33, 127];
        for (uint256 i; i < lengths.length; i++) {
            bytes memory content = deterministicBytes(lengths[i], "canonical v2");
            for (uint256 j; j < mimes.length; j++) {
                string memory mime = mimeOfLength(mimes[j]);
                bytes32 cid = writeFile(content, mime);
                bothReturn(fileCall(cid, MAX, MAX), abi.encode(mime, content));
                bothReturn(pathCall(cid, "", MAX, MAX), abi.encode(mime, content));
            }
        }
    }

    /// 700 chunks: two leaves (512 and 188) under a branch, read whole and in ranges inside each leaf and across them.
    function test_aTwoLevelChunkTreeReadsAlike() public {
        bytes memory content = deterministicBytes(700 * 16, "v2 levels");
        bytes32 cid = writeFileChunked(content, 16, "text/plain");
        assertEq(fileStore.getFileInfo(cid).rootLevel, 1, "two leaves under a branch");
        bothReturn(fileCall(cid, MAX, 700), abi.encode("text/plain", content));
        bothRevert(
            fileCall(cid, MAX, 699), abi.encodeWithSelector(ContentReaderV2.ChunkLimitExceeded.selector, 700, 699)
        );
        uint256 leafEnd = LEAF_MAX * 16;
        uint256[2][4] memory cases = [[uint256(5), 40], [leafEnd - 100, 300], [leafEnd, 16], [leafEnd + 7, 100]];
        for (uint256 i; i < cases.length; i++) {
            bothReturn(
                rangeCall(cid, cases[i][0], cases[i][1], MAX, MAX),
                abi.encode("text/plain", slice(content, cases[i][0], cases[i][1]))
            );
        }
    }

    /// Full-size chunks (24,575 bytes, the raw backend's maximum), raw and FastLZ, and a short tail.
    function test_fullSizeChunksReadAlike() public {
        bytes memory content = bytes.concat(deterministicBytes(2 * RAW_MAX, "full"), runBytes(RAW_MAX), bytes("end"));
        bytes32[] memory ids = new bytes32[](4);
        uint256[] memory sizes = new uint256[](4);
        (sizes[0], sizes[1], sizes[2], sizes[3]) = (RAW_MAX, RAW_MAX, RAW_MAX, 3);
        ids[0] = rawChunk(slice(content, 0, RAW_MAX));
        ids[1] = rawChunk(slice(content, RAW_MAX, RAW_MAX));
        ids[2] = flzChunk(slice(content, 2 * RAW_MAX, RAW_MAX));
        ids[3] = rawChunk(slice(content, 3 * RAW_MAX, 3));
        bytes32 cid = createFileFromChunks(ids, sizes, "application/octet-stream");
        bothReturn(fileCall(cid, MAX, MAX), abi.encode("application/octet-stream", content));
        bothReturn(
            rangeCall(cid, RAW_MAX - 1, RAW_MAX + 2, MAX, MAX),
            abi.encode("application/octet-stream", slice(content, RAW_MAX - 1, RAW_MAX + 2))
        );
    }

    // ---- limits and codecs -------------------------------------------------

    /// The recorded totals are refused before anything is read: bytes first, then chunks, each at its exact boundary.
    function test_wholeFileLimitsAtTheirBoundaries() public {
        bytes32 cid = writeFileChunked("abcdef", 2, "text/plain");
        bothRevert(fileCall(cid, 5, 3), abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 6, 5));
        bothRevert(fileCall(cid, 6, 2), abi.encodeWithSelector(ContentReaderV2.ChunkLimitExceeded.selector, 3, 2));
        bothRevert(fileCall(cid, 5, 2), abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 6, 5));
        bothRevert(fileCall(cid, 0, 0), abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 6, 0));
        bothReturn(fileCall(cid, 6, 3), abi.encode("text/plain", bytes("abcdef")));
        bothReturn(fileCall(cid, MAX, MAX), abi.encode("text/plain", bytes("abcdef")));
        bothRevert(pathCall(cid, "", 5, 3), abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 6, 5));
    }

    /// A file-level codec is refused first: before the limits, the range bounds and the zero-length case.
    function test_aCodecIsRefusedFirst() public {
        bytes32 rawCid = writeFile("gzip bytes", "text/plain");
        bytes32 coded = withCodec(rawCid, GZIP, keccak256("decoded"));
        bytes memory refusal = abi.encodeWithSelector(ContentReaderV2.CodecNotSupported.selector, GZIP);
        bothRevert(fileCall(coded, 100, 10), refusal);
        bothRevert(fileCall(coded, 0, 0), refusal);
        bothRevert(rangeCall(coded, 0, 0, 100, 10), refusal);
        bothRevert(rangeCall(coded, 1_000, 5, 0, 0), refusal);
        bothRevert(rangeCall(coded, MAX, MAX, 0, 0), refusal);
        bothRevert(pathCall(one("lib.js.gz", coded, false), "lib.js.gz", 100, 10), refusal);
    }

    function test_missingFilesAndDirectoriesAreNotFiles() public {
        bytes32 missing = bytes32(uint256(7));
        bytes memory notFound = abi.encodeWithSelector(FileStore.FileNotFound.selector, missing);
        bothRevert(fileCall(missing, MAX, MAX), notFound);
        bothRevert(rangeCall(missing, 0, 1, MAX, MAX), notFound);
        bothRevert(rangeCall(missing, 0, 0, MAX, MAX), notFound);
        bytes32 dir = directoryStore.createDirectory(0);
        bothRevert(fileCall(dir, MAX, MAX), abi.encodeWithSelector(FileStore.FileNotFound.selector, dir));
    }

    // ---- paths -----------------------------------------------------------

    function test_resolveAlike() public {
        (bytes32 root, bytes32 libs, bytes32 site, bytes32 index, bytes32 lib) = tree();
        bothReturn(resolveCall(root, ""), abi.encode(root, true));
        bothReturn(resolveCall(root, "site"), abi.encode(site, true));
        bothReturn(resolveCall(root, "libs"), abi.encode(libs, true));
        bothReturn(resolveCall(root, "libs/a.js"), abi.encode(lib, false));
        bothReturn(resolveCall(root, "index.html"), abi.encode(index, false));
        bothReturn(resolveCall(lib, ""), abi.encode(lib, false));
        // The deepest path DirectoryStore allows (32 segments), and one past it.
        string memory thirtyTwo = string.concat("deep/", repeat("a", 31, "/"));
        (bool ok, bytes memory ret) = both(resolveCall(root, thirtyTwo));
        assertTrue(ok, "32 segments resolve");
        (, bool isDir) = abi.decode(ret, (bytes32, bool));
        assertTrue(isDir);

        string[6] memory bad = ["/site", "site/", "site//index.html", "libs/a.js/child", "libs/missing.js", "nope"];
        for (uint256 i; i < bad.length; i++) {
            bothRevert(resolveCall(root, bad[i]), abi.encodeWithSelector(DirectoryStore.PathNotFound.selector, bad[i]));
        }
        string memory thirtyThree = string.concat("deep/", repeat("a", 31, "/"), "/x");
        bothRevert(resolveCall(root, thirtyThree), abi.encodeWithSelector(DirectoryStore.PathTooDeep.selector, 33, 32));
        bothRevert(resolveCall(lib, "anything"), abi.encodeWithSelector(ContentReaderV2.NotDirectory.selector, lib));
        bytes32 missing = bytes32(uint256(123));
        bothRevert(resolveCall(missing, ""), abi.encodeWithSelector(ContentReaderV2.RootNotFound.selector, missing));
        bytes32 empty = directoryStore.createDirectory(0);
        bothReturn(resolveCall(empty, ""), abi.encode(empty, true));
        bothRevert(resolveCall(empty, "x"), abi.encodeWithSelector(DirectoryStore.PathNotFound.selector, "x"));
    }

    function test_readPathAlike() public {
        (bytes32 root, bytes32 libs, bytes32 site,, bytes32 lib) = tree();
        bytes memory libContent = bytes.concat(deterministicBytes(30_000, "lib"), "end");
        bothReturn(pathCall(root, "", MAX, MAX), abi.encode("text/html", bytes("<!doctype html><p>index</p>")));
        bothReturn(pathCall(root, "site", MAX, MAX), abi.encode("text/html", bytes("<p>site</p>")));
        bothReturn(pathCall(site, "", MAX, MAX), abi.encode("text/html", bytes("<p>site</p>")));
        bothReturn(pathCall(root, "site/index.html", MAX, MAX), abi.encode("text/html", bytes("<p>site</p>")));
        bothReturn(pathCall(root, "libs/a.js", MAX, MAX), abi.encode("text/javascript", libContent));
        bothReturn(pathCall(lib, "", MAX, MAX), abi.encode("text/javascript", libContent));
        // A directory without index.html, an index.html that is a directory, a file root with a path, a missing root.
        bothRevert(
            pathCall(libs, "", MAX, MAX), abi.encodeWithSelector(DirectoryStore.PathNotFound.selector, "index.html")
        );
        bothRevert(
            pathCall(root, "libs", MAX, MAX), abi.encodeWithSelector(DirectoryStore.PathNotFound.selector, "index.html")
        );
        bytes32 inner = directoryStore.createDirectory(0);
        bothRevert(
            pathCall(one("index.html", inner, true), "", MAX, MAX),
            abi.encodeWithSelector(ContentReaderV2.IsDirectory.selector, inner)
        );
        bothRevert(pathCall(lib, "x", MAX, MAX), abi.encodeWithSelector(ContentReaderV2.NotDirectory.selector, lib));
        bothRevert(
            pathCall(bytes32(uint256(5)), "", MAX, MAX),
            abi.encodeWithSelector(ContentReaderV2.RootNotFound.selector, bytes32(uint256(5)))
        );
        bothRevert(
            pathCall(root, "libs/a.js", libContent.length - 1, MAX),
            abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, libContent.length, libContent.length - 1)
        );
        bothRevert(
            pathCall(root, "libs/a.js", MAX, 1),
            abi.encodeWithSelector(ContentReaderV2.ChunkLimitExceeded.selector, 2, 1)
        );
        bothRevert(
            pathCall(root, "/libs", MAX, MAX), abi.encodeWithSelector(DirectoryStore.PathNotFound.selector, "/libs")
        );
    }

    // ---- ranges ----------------------------------------------------------

    /// Ranges inside one chunk, across every boundary, exactly on chunk edges, the whole file, and empty ranges at the
    /// start, in the middle and at the end of the file.
    function test_rangeEdgesReadAlike() public {
        (bytes32 cid, bytes memory content) = mixedFile();
        uint256 n = content.length; // 39,004
        uint256[2][20] memory cases = [
            [uint256(0), 1],
            [uint256(0), 9_000],
            [uint256(8_999), 1],
            [uint256(8_999), 2],
            [uint256(9_000), 15_000],
            [uint256(9_000), 1],
            [uint256(100), 8_000],
            [uint256(12_345), 6_789],
            [uint256(8_000), 20_000],
            [uint256(1), n - 2],
            [uint256(0), n],
            [uint256(38_999), 5],
            [n - 1, 1],
            [n - 4, 4],
            [uint256(23_999), 15_002],
            [uint256(24_000), 15_004],
            [uint256(0), 0],
            [uint256(20_000), 0],
            [uint256(9_000), 0],
            [n, 0]
        ];
        for (uint256 i; i < cases.length; i++) {
            bothReturn(
                rangeCall(cid, cases[i][0], cases[i][1], MAX, MAX),
                abi.encode("text/plain", slice(content, cases[i][0], cases[i][1]))
            );
        }
        // A zero length is answered before the limits, so it reads nothing and needs no allowance.
        bothReturn(rangeCall(cid, n, 0, 0, 0), abi.encode("text/plain", bytes("")));
        bothReturn(rangeCall(cid, 5, 0, 0, 0), abi.encode("text/plain", bytes("")));
    }

    function test_rangeBoundsAreStrict() public {
        (bytes32 cid, bytes memory content) = mixedFile();
        uint256 n = content.length;
        uint256[2][7] memory cases =
            [[n + 1, 0], [n, 1], [uint256(10), n - 9], [uint256(0), MAX], [MAX, 1], [MAX, 0], [uint256(1), n]];
        for (uint256 i; i < cases.length; i++) {
            bothRevert(
                rangeCall(cid, cases[i][0], cases[i][1], MAX, MAX),
                abi.encodeWithSelector(ContentReaderV2.RangeOutOfBounds.selector, cases[i][0], cases[i][1], n)
            );
        }
        bytes32 empty = writeFile("", "text/plain");
        bothReturn(rangeCall(empty, 0, 0, 0, 0), abi.encode("text/plain", bytes("")));
        bothRevert(
            rangeCall(empty, 0, 1, 1, 1), abi.encodeWithSelector(ContentReaderV2.RangeOutOfBounds.selector, 0, 1, 0)
        );
    }

    /// The returned length is refused first; then every touched chunk counts in full, in bytes and in chunks.
    function test_rangeLimitsCountWholeTouchedChunks() public {
        (bytes32 cid,) = mixedFile();
        bothRevert(
            rangeCall(cid, 0, 10, 9, 1), abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 10, 9)
        );
        bothRevert(
            rangeCall(cid, 0, 10, 9, 0), abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 10, 9)
        );
        // Bytes 8,999..9,000 touch the first two chunks: 24,000 bytes read.
        bothRevert(
            rangeCall(cid, 8_999, 2, 23_999, 2),
            abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 24_000, 23_999)
        );
        bothRevert(
            rangeCall(cid, 8_999, 2, 24_000, 1),
            abi.encodeWithSelector(ContentReaderV2.ChunkLimitExceeded.selector, 2, 1)
        );
        (bool ok, bytes memory ret) = both(rangeCall(cid, 8_999, 2, 24_000, 2));
        assertTrue(ok);
        (, bytes memory two) = abi.decode(ret, (string, bytes));
        assertEq(two.length, 2);

        // One FastLZ chunk of 20,000 bytes: its last byte costs the whole chunk.
        bytes memory content = runBytes(20_000);
        uint256[] memory sizes = new uint256[](1);
        sizes[0] = content.length;
        bytes32 flzCid = writeFileSized(content, sizes, true, "image/svg+xml");
        bothRevert(
            rangeCall(flzCid, 19_999, 1, 1, 1),
            abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 20_000, 1)
        );
        bothReturn(rangeCall(flzCid, 19_999, 1, 20_000, 1), abi.encode("image/svg+xml", slice(content, 19_999, 1)));
        bothRevert(
            rangeCall(flzCid, 0, 1, 20_000, 0),
            abi.encodeWithSelector(ContentReaderV2.ChunkLimitExceeded.selector, 1, 0)
        );
    }

    // ---- backends that cannot or will not serve a chunk ---------------------

    function test_unreadableChunksRevertAlikeAndRangesSkipThem() public {
        UnreadableBackend offChain = new UnreadableBackend();
        bytes32[] memory ids = new bytes32[](3);
        ids[0] = chunkStore.write(address(offChain), "offchain", keccak256("abc"), 3);
        ids[1] = rawChunk("def");
        ids[2] = flzChunk("ghij");
        uint256[] memory sizes = new uint256[](3);
        (sizes[0], sizes[1], sizes[2]) = (3, 3, 4);
        bytes32 cid = createFileFromChunks(ids, sizes, "text/plain");
        bytes memory refused = abi.encodeWithSelector(IChunkStore.RetrieveFailed.selector, ids[0], address(offChain));
        bothRevert(fileCall(cid, MAX, MAX), refused);
        bothRevert(rangeCall(cid, 2, 2, MAX, MAX), refused);
        bothReturn(rangeCall(cid, 4, 4, 7, 2), abi.encode("text/plain", bytes("efgh")));
        bothReturn(rangeCall(cid, 3, 7, 7, 2), abi.encode("text/plain", bytes("defghij")));
        bothRevert(
            rangeCall(cid, 4, 4, 7, 1), abi.encodeWithSelector(ContentReaderV2.ChunkLimitExceeded.selector, 2, 1)
        );
    }

    /// A raw chunk whose code no longer matches its record (only a test can do this: SSTORE2 code never changes) fails
    /// the direct copy's checks, falls back to ChunkStore, and reverts exactly as `FileStore.readChunk` does: one bit
    /// off, a byte longer, a byte shorter, a word longer, or no code at all. Whole, cut by a range, and whole in a range.
    function test_tamperedRawChunksRevertAlike() public {
        bytes memory content = deterministicBytes(30_000, "v2 tamper");
        bytes32 cid = writeFile(content, "application/octet-stream");
        bytes32 id = fileStore.getChunkId(cid, 1);
        (,, bytes32 pointer,) = chunkStore.recordOf(id);
        address p = address(uint160(uint256(pointer)));
        bytes memory original = p.code;

        bytes memory flipped = bytes.concat(original);
        flipped[100] = flipped[100] ^ 0x01;
        bytes[5] memory forgeries = [
            flipped,
            bytes.concat(original, hex"00"),
            slice(original, 0, original.length - 1),
            bytes.concat(original, new bytes(32)),
            bytes("")
        ];
        for (uint256 i; i < forgeries.length; i++) {
            vm.etch(p, forgeries[i]);
            bytes memory storeError = readChunkError(cid, 1);
            assertGt(storeError.length, 0, "the store refuses the forged chunk");
            bothRevert(fileCall(cid, MAX, MAX), storeError);
            bothRevert(rangeCall(cid, RAW_MAX - 5, 10, MAX, MAX), storeError);
            bothRevert(rangeCall(cid, RAW_MAX, 30_000 - RAW_MAX, MAX, MAX), storeError);
            bothRevert(rangeCall(cid, 29_999, 1, MAX, MAX), storeError);
            // A range that does not touch the forged chunk still reads.
            bothReturn(rangeCall(cid, 0, 100, MAX, MAX), abi.encode("application/octet-stream", slice(content, 0, 100)));
        }
        vm.etch(p, original);
        bothReturn(fileCall(cid, MAX, MAX), abi.encode("application/octet-stream", content));
    }

    /// Every way a backend can misbehave after its chunk is recorded: reverting (with data, without, or by spending all
    /// its gas), malformed, short, long or huge return data, a wrong length or wrong bytes, or junk in the padding. Each
    /// reaches both readers only through `ChunkStore.read`, so each yields the same revert (or result) from both.
    function test_misbehavingBackendsRevertAlike() public {
        // 100 bytes are read through the store directly (fewer than 256 remain); 5,001 after a look at the record.
        misbehave(bytes.concat(deterministicBytes(99, "misbehaving small"), "!"));
        misbehave(bytes.concat(deterministicBytes(5_000, "misbehaving"), "!"));
    }

    function misbehave(bytes memory content) internal {
        MisbehavingBackend bad = new MisbehavingBackend();
        bytes32[] memory ids = new bytes32[](2);
        ids[0] = rawChunk("before ");
        ids[1] = chunkStore.write(address(bad), content, keccak256(content), uint48(content.length));
        uint256[] memory sizes = new uint256[](2);
        (sizes[0], sizes[1]) = (7, content.length);
        bytes32 cid = createFileFromChunks(ids, sizes, "text/plain");
        bytes memory whole = bytes.concat("before ", content);

        for (uint256 m; m <= 11; m++) {
            bad.setMode(m);
            (bool storeOk, bytes memory storeAnswer) =
                address(fileStore).staticcall{gas: 30_000_000}(abi.encodeCall(IFileStore.readChunk, (cid, 1)));
            bytes[2] memory calls = [fileCall(cid, MAX, MAX), rangeCall(cid, 3, 10, MAX, MAX)];
            for (uint256 c; c < calls.length; c++) {
                (bool ok, bytes memory ret) = same(address(v1), address(v2), calls[c], 30_000_000);
                assertEq(ok, storeOk, "both readers fail exactly when the store does");
                if (!ok) assertEq(ret, storeAnswer, "with the store's own error");
            }
            if (storeOk) {
                bothReturn(fileCall(cid, MAX, MAX), abi.encode("text/plain", whole));
            } else {
                assertEq(
                    bytes4(storeAnswer),
                    m == 7 || m == 8 ? IChunkStore.DataMismatch.selector : IChunkStore.RetrieveFailed.selector
                );
            }
            assertEq(storeOk, m == 0 || m == 11, "only the honest modes serve the chunk");
        }
    }

    /// Below 256 remaining bytes a chunk is read through the store without looking up its record; from 256 a raw one is
    /// copied directly. Files and ranges on both sides of that line, and across it, raw and FastLZ, read alike; and a
    /// forged raw chunk on either side reverts as the store does.
    function test_bothSidesOfTheDirectCopyThresholdReadAlike() public {
        uint256[3][9] memory layouts = [
            [uint256(255), 0, 0],
            [uint256(256), 0, 0],
            [uint256(257), 0, 0],
            [uint256(200), 56, 0],
            [uint256(56), 200, 0],
            [uint256(56), 199, 0],
            [uint256(300), 10, 0],
            [uint256(10), 300, 0],
            [uint256(250), 5, 1]
        ];
        for (uint256 i; i < layouts.length; i++) {
            for (uint256 kind; kind < 3; kind++) {
                uint256 n = layouts[i][1] == 0 ? 1 : layouts[i][2] == 0 ? 2 : 3;
                uint256[] memory sizes = new uint256[](n);
                uint256 total;
                for (uint256 j; j < n; j++) {
                    sizes[j] = layouts[i][j];
                    total += sizes[j];
                }
                // Raw, FastLZ, or alternating; compressible so FastLZ applies.
                bytes memory content = bytes.concat(runBytes(total / 2), deterministicBytes(total - total / 2, "edge"));
                bytes32[] memory ids = new bytes32[](n);
                uint256 off;
                for (uint256 j; j < n; j++) {
                    bytes memory piece = slice(content, off, sizes[j]);
                    bool fastLz = kind == 1 || (kind == 2 && j % 2 == 1);
                    fastLz = fastLz && LibZip.flzCompress(piece).length < piece.length;
                    ids[j] = fastLz ? flzChunk(piece) : rawChunk(piece);
                    off += sizes[j];
                }
                bytes32 cid = createFileFromChunks(ids, sizes, "text/plain");
                bothReturn(fileCall(cid, MAX, MAX), abi.encode("text/plain", content));
                for (uint256 start; start < total; start += 37) {
                    uint256 length = total - start < 60 ? total - start : 60;
                    bothReturn(
                        rangeCall(cid, start, length, MAX, MAX), abi.encode("text/plain", slice(content, start, length))
                    );
                }
            }
        }

        // A forged raw chunk read directly (300 bytes remain) and one read through the store (100 remain).
        bytes memory c = deterministicBytes(400, "forged edge");
        uint256[] memory two = new uint256[](2);
        (two[0], two[1]) = (300, 100);
        bytes32 file = writeFileSized(c, two, false, "text/plain");
        for (uint256 k; k < 2; k++) {
            (,, bytes32 pointer,) = chunkStore.recordOf(fileStore.getChunkId(file, k));
            address p = address(uint160(uint256(pointer)));
            bytes memory original = p.code;
            bytes memory forged = bytes.concat(original);
            forged[5] = forged[5] ^ 0x01;
            vm.etch(p, forged);
            bytes memory storeError = readChunkError(file, k);
            bothRevert(fileCall(file, MAX, MAX), storeError);
            bothRevert(rangeCall(file, k == 0 ? 1 : 301, 10, MAX, MAX), storeError);
            vm.etch(p, original);
        }
        bothReturn(fileCall(file, MAX, MAX), abi.encode("text/plain", c));
    }

    /// A pointer with bits above the address range cannot name an SSTORE2 contract, so the direct copy declines it, even
    /// when its backend is the reader's raw backend, and the store's read serves the chunk.
    function test_aPointerAboveTheAddressRangeReadsAlike() public {
        HighBitsBackend highBits = new HighBitsBackend();
        ContentReaderV2 r = new ContentReaderV2(address(directoryStore), address(fileStore), address(highBits));
        bytes memory content = deterministicBytes(5_000, "v2 high bits");
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = chunkStore.write(address(highBits), content, keccak256(content), uint48(content.length));
        uint256[] memory sizes = new uint256[](1);
        sizes[0] = content.length;
        bytes32 cid = createFileFromChunks(ids, sizes, "text/plain");
        (, bytes memory ret) = same(address(v1), address(r), fileCall(cid, MAX, MAX), gasleft() - 100_000);
        assertEq(ret, abi.encode("text/plain", content));
        (, ret) = same(address(v1), address(r), rangeCall(cid, 1_000, 2_000, MAX, MAX), gasleft() - 100_000);
        assertEq(ret, abi.encode("text/plain", slice(content, 1_000, 2_000)));
    }

    /// The raw-backend address picks which chunks are copied directly. Over these three (the FastLZ backend, none, and a
    /// contract that is no backend), no chunk's code is its recorded data, so every chunk goes through the store and the
    /// answers are `ContentReader`'s, at more gas. That is not true of any address: see the next test.
    function test_anotherRawBackendStillReadsAlike() public {
        (bytes32 mixedCid, bytes memory mixedContent) = mixedFile();
        bytes memory content = deterministicBytes(50_000, "other backend");
        bytes32 rawCid = writeFile(content, "application/octet-stream");
        address[3] memory backends = [address(flz), address(0), address(fileStore)];
        for (uint256 i; i < backends.length; i++) {
            address r = address(new ContentReaderV2(address(directoryStore), address(fileStore), backends[i]));
            (, bytes memory ret) = same(address(v1), r, fileCall(mixedCid, MAX, MAX), gasleft() - 100_000);
            assertEq(ret, abi.encode("text/plain", mixedContent));
            (, ret) = same(address(v1), r, fileCall(rawCid, MAX, MAX), gasleft() - 100_000);
            assertEq(ret, abi.encode("application/octet-stream", content));
            (, ret) = same(address(v1), r, rangeCall(mixedCid, 8_000, 20_000, MAX, MAX), gasleft() - 100_000);
            assertEq(ret, abi.encode("text/plain", slice(mixedContent, 8_000, 20_000)));
        }
    }

    /// Over a raw-backend address whose pointers hold their chunks' data as code but whose own `retrieve` refuses, only
    /// integrity holds: such a reader serves the recorded bytes (they hash to the record), where `ContentReader` and
    /// `ChunkStore.read` refuse. Equivalence needs the canonical `Sstore2Backend`, which is why the deploy script pins it.
    function test_overAnotherRawBackendOnlyIntegrityHolds() public {
        UnreadableSstore2Backend other = new UnreadableSstore2Backend();
        ContentReaderV2 r = new ContentReaderV2(address(directoryStore), address(fileStore), address(other));
        bytes memory content = deterministicBytes(300, "only integrity");
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = chunkStore.write(address(other), content, keccak256(content), uint48(content.length));
        uint256[] memory sizes = new uint256[](1);
        sizes[0] = content.length;
        bytes memory data = fileCall(createFileFromChunks(ids, sizes, "text/plain"), MAX, MAX);
        (bool ok1, bytes memory r1) = address(v1).staticcall(data);
        (bool ok2, bytes memory r2) = address(r).staticcall(data);
        assertFalse(ok1);
        assertEq(r1, abi.encodeWithSelector(IChunkStore.RetrieveFailed.selector, ids[0], address(other)));
        assertTrue(ok2);
        assertEq(r2, abi.encode("text/plain", content));
    }

    // ---- projects --------------------------------------------------------

    function test_projectsResolveAndReadAlike() public {
        ReaderHook oldHook = new ReaderHook();
        ReaderHook newHook = new ReaderHook();
        ReaderOrg oldOrg = new ReaderOrg(address(oldHook));
        ReaderOrg newOrg = new ReaderOrg(address(newHook));
        bytes32 first = writeFile("old", "text/plain");
        (bytes32 siteRoot,,,,) = tree();
        oldHook.add(address(oldOrg), first);
        oldHook.add(address(oldOrg), siteRoot);
        newHook.add(address(newOrg), siteRoot);

        bothReturn(abi.encodeCall(ContentReader.projectRoot, (address(oldOrg), 1, 0, "")), abi.encode(siteRoot));
        bothReturn(abi.encodeCall(ContentReader.projectRoot, (address(oldOrg), 1, 1, "")), abi.encode(first));
        bothReturn(abi.encodeCall(ContentReader.projectRoot, (address(oldOrg), 1, 0, "stable")), abi.encode(first));
        bothReturn(abi.encodeCall(ContentReader.projectRoot, (address(newOrg), 1, 1, "")), abi.encode(siteRoot));
        bothReturn(projectCall(address(oldOrg), 1, 1, "", "", 3, 1), abi.encode("text/plain", bytes("old")));
        bothReturn(
            projectCall(address(oldOrg), 1, 0, "", "", MAX, MAX),
            abi.encode("text/html", bytes("<!doctype html><p>index</p>"))
        );
        bothReturn(
            projectCall(address(newOrg), 1, 0, "", "site", MAX, MAX), abi.encode("text/html", bytes("<p>site</p>"))
        );
        bothRevert(
            projectCall(address(oldOrg), 1, 1, "", "", 2, 1),
            abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 3, 2)
        );
        bothRevert(
            projectCall(address(oldOrg), 1, 1, "", "x", MAX, MAX),
            abi.encodeWithSelector(ContentReaderV2.NotDirectory.selector, first)
        );

        bytes memory badSelector = err(ContentReaderV2.InvalidProjectSelector.selector);
        bothRevert(abi.encodeCall(ContentReader.projectRoot, (address(oldOrg), 1, 1, "stable")), badSelector);
        bothRevert(projectCall(address(oldOrg), 1, 1, "stable", "", MAX, MAX), badSelector);
        ReaderOrg noHook = new ReaderOrg(address(0));
        bothRevert(
            abi.encodeCall(ContentReader.projectRoot, (address(noHook), 1, 0, "")),
            err(ContentReaderV2.ConfigureHookNotFound.selector)
        );
        // The hook's own failures pass through unchanged: an out-of-range version, a missing tag, no versions at all.
        bothRevert(
            abi.encodeCall(ContentReader.projectRoot, (address(oldOrg), 1, 3, "")),
            abi.encodeWithSignature("Panic(uint256)", 0x32)
        );
        bothRevert(
            abi.encodeCall(ContentReader.projectRoot, (address(oldOrg), 1, 0, "missing")),
            abi.encodeWithSignature("Error(string)", "missing tag")
        );
        ReaderOrg emptyOrg = new ReaderOrg(address(new ReaderHook()));
        bothRevert(
            abi.encodeCall(ContentReader.projectRoot, (address(emptyOrg), 1, 0, "")),
            abi.encodeWithSignature("Panic(uint256)", 0x11)
        );
        // A hook whose answer is too short to decode: no data, from both. (An org with no code has its own test.)
        bothRevert(
            abi.encodeCall(ContentReader.projectRoot, (address(new ReaderOrg(address(new ShortHook()))), 1, 0, "")), ""
        );
        // An address argument with bits above 160 is refused by the ABI decoder, with no data.
        bytes memory dirty = abi.encodeCall(ContentReader.projectRoot, (address(oldOrg), 1, 0, ""));
        dirty[4] = 0x01;
        bothRevert(dirty, "");
    }

    /// An org with no code: both readers fail decoding its empty answer, with no data. Its own test, because at `-vvv`
    /// forge's revert diagnostics rewrite this revert, and every later empty revert in the same test, alike for both.
    function test_projectsOfAnOrgWithNoCodeRevertAlike() public view {
        (bool ok, bytes memory ret) = both(abi.encodeCall(ContentReader.projectRoot, (address(0xbeef), 1, 0, "")));
        assertFalse(ok);
        assertNoCodeRevert(ret, address(0xbeef));
        (ok, ret) = both(projectCall(address(0xbeef), 1, 0, "", "", MAX, MAX));
        assertFalse(ok);
        assertNoCodeRevert(ret, address(0xbeef));
    }

    function projectCall(
        address org,
        uint256 tokenId,
        uint256 version,
        string memory tag,
        string memory path,
        uint256 maxBytes,
        uint256 maxChunks
    ) internal pure returns (bytes memory) {
        return abi.encodeCall(ContentReader.readProject, (org, tokenId, version, tag, path, maxBytes, maxChunks));
    }

    /// The ABX adapter reads through whichever reader it is given, with the same result and the same refusal.
    function test_theAbxAdapterReadsAlikeOverEitherReader() public {
        bytes32 cid = writeFile("hello", "text/plain");
        AbxContentReader a1 = new AbxContentReader(address(v1), cid, "", 5, 1);
        AbxContentReader a2 = new AbxContentReader(address(v2), cid, "", 5, 1);
        assertEq(a2.read(address(a2)), a1.read(address(a1)));
        assertEq(a2.read(address(a2)), bytes("hello"));
        AbxContentReader l1 = new AbxContentReader(address(v1), cid, "", 4, 1);
        AbxContentReader l2 = new AbxContentReader(address(v2), cid, "", 4, 1);
        (bool ok1, bytes memory r1) = address(l1).staticcall(abi.encodeCall(AbxContentReader.read, (address(l1))));
        (bool ok2, bytes memory r2) = address(l2).staticcall(abi.encodeCall(AbxContentReader.read, (address(l2))));
        assertFalse(ok1 || ok2);
        assertEq(r2, r1);
        assertEq(r2, abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 5, 4));
    }

    // ---- inconsistent stores -----------------------------------------------

    /// Stores whose records disagree with each other, which the real stores never hold: both readers make the same
    /// checks in the same order and refuse (or read) alike.
    function test_inconsistentRecordsAreHandledAlike() public {
        HostileReaderStores s = new HostileReaderStores();
        ContentReader h1 = new ContentReader(address(s), address(s));
        ContentReaderV2 h2 = new ContentReaderV2(address(s), address(s), address(raw));
        bytes memory invalid = err(ContentReaderV2.InvalidFileLength.selector);

        // Totals no allowance covers are refused before any chunk is read.
        hostile(s, MAX, 1, new bytes[](0));
        sameRevert(
            h1, h2, fileCall(0, 100, 1), abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, MAX, 100)
        );
        sameRevert(
            h1,
            h2,
            rangeCall(0, 0, 101, 100, 1),
            abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 101, 100)
        );
        hostile(s, 1, MAX, new bytes[](0));
        sameRevert(
            h1, h2, fileCall(0, 100, 1), abi.encodeWithSelector(ContentReaderV2.ChunkLimitExceeded.selector, MAX, 1)
        );

        bytes[] memory c = new bytes[](1);
        c[0] = "a"; // shorter than the file
        hostile(s, 2, 1, c);
        sameRevert(h1, h2, fileCall(0, 2, 1), invalid);
        c[0] = "abc"; // longer than the file
        hostile(s, 2, 1, c);
        sameRevert(h1, h2, fileCall(0, 2, 1), invalid);
        c[0] = "a"; // a chunk the file has no room for
        hostile(s, 0, 1, c);
        sameRevert(h1, h2, fileCall(0, 2, 1), invalid);
        hostile(s, 3, 0, new bytes[](0)); // no chunks, three bytes
        sameRevert(h1, h2, fileCall(0, 3, 0), invalid);

        c = new bytes[](2);
        (c[0], c[1]) = ("", "ab"); // an empty chunk
        hostile(s, 2, 2, c);
        sameRevert(h1, h2, fileCall(0, 2, 2), invalid);

        // Records whose sizes lie: the reads, which agree with each other, decide, so both readers serve the file.
        (c[0], c[1]) = ("ab", "c");
        uint48[] memory lies = new uint48[](2);
        (lies[0], lies[1]) = (1, 1);
        s.set(3, 2, c, lies);
        sameReturn(h1, h2, fileCall(0, 3, 2), abi.encode("text/plain", bytes("abc")));
        (lies[0], lies[1]) = (5, 9);
        s.set(3, 2, c, lies);
        sameReturn(h1, h2, fileCall(0, 3, 2), abi.encode("text/plain", bytes("abc")));
        // Records that name the raw backend, at a pointer with no code: not a raw chunk, so read through the store.
        s.setRecordBackend(address(raw), bytes32(uint256(0xdead)));
        sameReturn(h1, h2, fileCall(0, 3, 2), abi.encode("text/plain", bytes("abc")));
        (lies[0], lies[1]) = (2, 1);
        s.set(3, 2, c, lies);
        sameReturn(h1, h2, fileCall(0, 3, 2), abi.encode("text/plain", bytes("abc")));
        s.set(4, 2, c, lies);
        sameRevert(h1, h2, fileCall(0, 4, 2), invalid);

        // A size no memory can hold: `new bytes` panics in both.
        c = new bytes[](1);
        c[0] = "a";
        hostile(s, 2 ** 70, 1, c);
        sameRevert(h1, h2, fileCall(0, MAX, 1), abi.encodeWithSignature("Panic(uint256)", 0x41));
        // More chunks than the store has: the store's own panic, from both.
        hostile(s, 2, 2, c);
        (bool ok, bytes memory ret) = same(address(h1), address(h2), fileCall(0, 2, 2), gasleft() - 100_000);
        assertFalse(ok);
        assertEq(ret, abi.encodeWithSignature("Panic(uint256)", 0x32));
    }

    /// Range ends the store reports inconsistently: both readers apply `ContentReader`'s checks, and nothing more.
    function test_inconsistentRangeEndsAreHandledAlike() public {
        HostileReaderStores s = new HostileReaderStores();
        ContentReader h1 = new ContentReader(address(s), address(s));
        ContentReaderV2 h2 = new ContentReaderV2(address(s), address(s), address(raw));
        bytes memory invalid = err(ContentReaderV2.InvalidFileLength.selector);
        bytes[] memory c = new bytes[](2);
        (c[0], c[1]) = ("abcde", "abcde");
        hostile(s, 10, 2, c);

        s.setLocate(2, 0, 3, 5); // the chunk said to hold byte 2 starts after it
        s.setLocate(6, 1, 5, 5);
        sameRevert(h1, h2, rangeCall(0, 2, 5, 10, 2), invalid);
        s.setLocate(2, 1, 0, 5); // the first end lies in a later chunk than the last
        s.setLocate(6, 0, 5, 5);
        sameRevert(h1, h2, rangeCall(0, 2, 5, 10, 2), invalid);
        s.setLocate(2, 0, 0, 5);
        s.setLocate(6, 2, 5, 5); // the last end lies past the file's chunks
        sameRevert(h1, h2, rangeCall(0, 2, 5, 10, 2), invalid);
        s.setLocate(6, 1, 5, 0); // the touched chunks are shorter than the range
        sameRevert(h1, h2, rangeCall(0, 2, 5, 10, 2), invalid);
        s.setLocate(6, 1, 7, 5); // the chunk said to hold byte 6 starts after it
        sameRevert(h1, h2, rangeCall(0, 2, 5, 10, 2), invalid);
        s.setLocate(2, 0, 2, 5); // the chunks read are longer than the ends said
        s.setLocate(6, 1, 5, 2);
        sameRevert(h1, h2, rangeCall(0, 2, 5, 10, 2), invalid);
        s.setLocate(2, 0, 2, 1);
        s.setLocate(6, 0, 1, 1); // the touched chunks are said to hold no bytes
        sameRevert(h1, h2, rangeCall(0, 2, 5, 10, 2), invalid);
        s.setLocate(2, 0, 0, 2); // the chunk said to hold byte 2 ends before it: `ContentReader` does not check this
        s.setLocate(6, 1, 5, 5);
        sameReturn(h1, h2, rangeCall(0, 2, 5, 10, 2), abi.encode("text/plain", bytes("cdeab")));
        s.setLocate(2, 0, 0, 5); // consistent
        sameReturn(h1, h2, rangeCall(0, 2, 5, 10, 2), abi.encode("text/plain", bytes("cdeab")));
        sameRevert(
            h1, h2, rangeCall(0, 2, 5, 9, 2), abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 10, 9)
        );
        s.setLocate(4, 1, 8, 5); // the first end starts after it, and the last before the first
        s.setLocate(4 + 1, 0, 0, 1);
        sameRevert(h1, h2, rangeCall(0, 4, 2, 10, 2), invalid);
        s.setLocate(4, 0, 4, 1); // underflow: the last chunk ends before the first starts
        s.setLocate(5, 0, 0, 1);
        sameRevert(h1, h2, rangeCall(0, 4, 2, 10, 2), abi.encodeWithSignature("Panic(uint256)", 0x11));
    }

    function hostile(HostileReaderStores s, uint256 size, uint256 count, bytes[] memory chunks) internal {
        uint48[] memory recorded = new uint48[](chunks.length);
        for (uint256 i; i < chunks.length; i++) {
            recorded[i] = uint48(chunks[i].length);
        }
        s.set(size, count, chunks, recorded);
        s.setRecordBackend(address(0), 0);
    }

    function sameRevert(ContentReader h1, ContentReaderV2 h2, bytes memory data, bytes memory expected) internal view {
        (bool ok, bytes memory ret) = same(address(h1), address(h2), data, 10_000_000);
        assertFalse(ok, "expected both to revert");
        assertEq(ret, expected, "revert data");
    }

    function sameReturn(ContentReader h1, ContentReaderV2 h2, bytes memory data, bytes memory expected) internal view {
        (bool ok, bytes memory ret) = same(address(h1), address(h2), data, 10_000_000);
        assertTrue(ok, "expected both to succeed");
        assertEq(ret, expected, "return data");
    }

    // ---- inconsistent stores, with raw chunks the reader copies directly ----------------------

    /// @dev Stores whose records all name the raw backend at one real SSTORE2 pointer holding `chunk`, so the direct copy
    ///      succeeds while the store reports sizes or range ends that disagree with it. Every chunk is `chunk`.
    function directStores(uint256 size, uint256 count, uint256 chunkCount, bytes memory chunk)
        internal
        returns (HostileReaderStores s, ContentReader h1, ContentReaderV2 h2)
    {
        s = new HostileReaderStores();
        h1 = new ContentReader(address(s), address(s));
        h2 = new ContentReaderV2(address(s), address(s), address(raw));
        bytes[] memory c = new bytes[](chunkCount);
        uint48[] memory recorded = new uint48[](chunkCount);
        for (uint256 i; i < chunkCount; i++) {
            (c[i], recorded[i]) = (chunk, uint48(chunk.length));
        }
        s.set(size, count, c, recorded);
        s.setRecordBackend(address(raw), bytes32(uint256(uint160(SSTORE2.write(chunk)))));
    }

    function chunk300() internal pure returns (bytes memory) {
        return deterministicBytes(300, "copied directly");
    }

    /// Three chunks of 300 bytes in a file said to be 556: the second is longer than the 256 bytes left, so it is refused
    /// although its copy would succeed.
    function test_aDirectCopyStaysWithinTheBytesLeft() public {
        (, ContentReader h1, ContentReaderV2 h2) = directStores(556, 3, 3, chunk300());
        sameRevert(h1, h2, fileCall(0, MAX, 3), err(ContentReaderV2.InvalidFileLength.selector));
    }

    /// The same file with the third chunk missing from the store: the oversized second chunk stops the read before the
    /// third is asked for.
    function test_anOversizedChunkStopsTheRead() public {
        (, ContentReader h1, ContentReaderV2 h2) = directStores(556, 3, 2, chunk300());
        sameRevert(h1, h2, fileCall(0, MAX, 3), err(ContentReaderV2.InvalidFileLength.selector));
    }

    /// A range whose first end is said to start a whole chunk before it: the skipped bytes are all of the chunk.
    function test_aDirectCopyMayNotEndInsideTheSkippedBytes() public {
        (HostileReaderStores s, ContentReader h1, ContentReaderV2 h2) = directStores(600, 2, 2, chunk300());
        s.setLocate(300, 0, 0, 300);
        s.setLocate(309, 1, 300, 300);
        sameRevert(h1, h2, rangeCall(0, 300, 10, MAX, 2), err(ContentReaderV2.InvalidFileLength.selector));
    }

    /// The last end says its chunk is 400 bytes; it is 300. The chunks yield the range but fall short of the bytes the
    /// ends promised.
    function test_aRangeShortOfItsReadBytesIsRefused() public {
        (HostileReaderStores s, ContentReader h1, ContentReaderV2 h2) = directStores(600, 2, 2, chunk300());
        s.setLocate(10, 0, 0, 300);
        s.setLocate(309, 1, 300, 400);
        sameRevert(h1, h2, rangeCall(0, 10, 300, MAX, 2), err(ContentReaderV2.InvalidFileLength.selector));
    }

    /// The last end says its chunk ends at byte 600, before the range does at 650: the chunks add up to the bytes the
    /// ends promised but yield 50 bytes too few, which would otherwise be returned unwritten.
    function test_aRangeShortOfItsLengthIsRefused() public {
        (HostileReaderStores s, ContentReader h1, ContentReaderV2 h2) = directStores(700, 2, 2, chunk300());
        s.setLocate(100, 0, 0, 300);
        s.setLocate(649, 1, 300, 300);
        sameRevert(h1, h2, rangeCall(0, 100, 550, MAX, 2), err(ContentReaderV2.InvalidFileLength.selector));
    }

    /// Ends whose chunks are said to hold fewer bytes than the range are refused before any chunk is read (the second and
    /// third are missing from the store).
    function test_endsShorterThanTheRangeAreRefusedBeforeAnyRead() public {
        (HostileReaderStores s, ContentReader h1, ContentReaderV2 h2) = directStores(700, 3, 1, chunk300());
        s.setLocate(0, 0, 0, 300);
        s.setLocate(399, 2, 300, 50);
        sameRevert(h1, h2, rangeCall(0, 0, 400, MAX, 3), err(ContentReaderV2.InvalidFileLength.selector));
    }

    /// The returned length is refused before the range's ends are asked for, inconsistent as they are here.
    function test_theReturnedLengthIsRefusedBeforeTheEnds() public {
        (HostileReaderStores s, ContentReader h1, ContentReaderV2 h2) = directStores(600, 2, 2, chunk300());
        s.setLocate(10, 0, 20, 300);
        s.setLocate(19, 0, 0, 300);
        sameRevert(
            h1,
            h2,
            rangeCall(0, 10, 10, 9, 2),
            abi.encodeWithSelector(ContentReaderV2.ByteLimitExceeded.selector, 10, 9)
        );
    }

    /// For contrast: records that agree with the chunks, copied directly under the same kind of store, are served, and
    /// ContentReaderV2 never asks the store to read them.
    function test_consistentRecordsAreCopiedDirectlyAndServed() public {
        (HostileReaderStores s, ContentReader h1, ContentReaderV2 h2) = directStores(600, 2, 2, chunk300());
        vm.expectCall(address(s), abi.encodeWithSelector(HostileReaderStores.read.selector), 0);
        sameReturn(h1, h2, fileCall(0, 600, 2), abi.encode("text/plain", bytes.concat(chunk300(), chunk300())));
    }

    /// Over the canonical stores, a chunk of another backend whose pointer happens to hold exactly its data as SSTORE2
    /// code is still read through ChunkStore, which refuses it: only the raw backend's chunks are copied directly.
    function test_onlyTheRawBackendsChunksAreCopiedDirectly() public {
        UnreadableSstore2Backend other = new UnreadableSstore2Backend();
        bytes memory content = chunk300();
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = chunkStore.write(address(other), content, keccak256(content), uint48(content.length));
        uint256[] memory sizes = new uint256[](1);
        sizes[0] = content.length;
        bytes32 cid = createFileFromChunks(ids, sizes, "text/plain");
        bothRevert(
            fileCall(cid, MAX, 1), abi.encodeWithSelector(IChunkStore.RetrieveFailed.selector, ids[0], address(other))
        );
    }

    /// A long path's calldata to `DirectoryStore.resolvePath` stays in memory past the free pointer, where ContentReaderV2
    /// later builds its answer. The MIME type's and the data's padding must still be zero, so both readers return the same
    /// canonical bytes.
    function test_aLongPathLeavesNothingInThePadding() public {
        bytes32 d = one(name255("a"), writeFile("hello", "text/plain"), false);
        d = one(name255("b"), d, true);
        d = one(name255("c"), d, true);
        d = one(name255("d"), d, true);
        string memory path = string.concat(name255("d"), "/", name255("c"), "/", name255("b"), "/", name255("a"));
        bothReturn(pathCall(d, path, MAX, MAX), abi.encode("text/plain", bytes("hello")));
    }

    function name255(bytes1 c) internal pure returns (string memory) {
        bytes memory b = new bytes(255);
        for (uint256 i; i < 255; i++) {
            b[i] = c;
        }
        return string(b);
    }

    /// The readers agree for backends whose answer does not depend on the gas they are given. Anyone may write chunks
    /// through any backend; this one refuses whenever it has more than a ceiling. ContentReaderV2 nests one call fewer,
    /// so at a gas limit where ContentReader returns the file, the backend gets more gas under ContentReaderV2 and
    /// refuses. Each answer is still sound: ContentReader's bytes hash to the record, and ContentReaderV2's revert is
    /// ChunkStore's own.
    function test_aGasDependentBackendMayAnswerOneReaderOnly() public {
        GasDependentBackend backend = new GasDependentBackend();
        bytes memory content = deterministicBytes(1_000, "gas-dependent");
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = chunkStore.write(address(backend), content, keccak256(content), uint48(content.length));
        uint256[] memory sizes = new uint256[](1);
        sizes[0] = content.length;
        bytes memory data = fileCall(createFileFromChunks(ids, sizes, "text/plain"), MAX, MAX);
        uint256 gas = 10_000_000;

        // The lowest ceiling at which ContentReader still returns the file with `gas`.
        uint256 lo;
        uint256 hi = gas;
        while (lo + 1 < hi) {
            uint256 mid = (lo + hi) / 2;
            backend.setCeiling(mid);
            (bool ok,) = address(v1).staticcall{gas: gas}(data);
            if (ok) hi = mid;
            else lo = mid;
        }
        backend.setCeiling(hi);
        (bool ok1, bytes memory r1) = address(v1).staticcall{gas: gas}(data);
        (bool ok2, bytes memory r2) = address(v2).staticcall{gas: gas}(data);
        assertTrue(ok1, "ContentReader returns the file");
        assertEq(r1, abi.encode("text/plain", content));
        assertFalse(ok2, "ContentReaderV2 is refused");
        assertEq(r2, abi.encodeWithSelector(IChunkStore.RetrieveFailed.selector, ids[0], address(backend)));
    }

    function readChunkError(bytes32 cid, uint256 index) internal view returns (bytes memory e) {
        bool ok;
        (ok, e) = address(fileStore).staticcall(abi.encodeCall(IFileStore.readChunk, (cid, index)));
        assertFalse(ok, "the store refuses the chunk");
    }

    // ---- fuzz ------------------------------------------------------------

    /// @dev A file of `count` chunks of 1..3,000 bytes, each raw or FastLZ by `rawMask`, half compressible.
    function fuzzFile(uint256 seed, uint256 count, uint256 rawMask, string memory mime)
        internal
        returns (bytes32 cid, bytes memory content, uint256[] memory sizes)
    {
        sizes = new uint256[](count);
        uint256 total;
        for (uint256 i; i < count; i++) {
            sizes[i] = 1 + uint256(keccak256(abi.encode(seed, i))) % 3_000;
            total += sizes[i];
        }
        content = bytes.concat(runBytes(total / 2), deterministicBytes(total - total / 2, "v2 fuzz"));
        bytes32[] memory ids = new bytes32[](count);
        uint256 off;
        for (uint256 i; i < count; i++) {
            bytes memory piece = slice(content, off, sizes[i]);
            ids[i] = (rawMask >> i) & 1 == 1 ? rawChunk(piece) : flzChunk(piece);
            off += sizes[i];
        }
        cid = createFileFromChunks(ids, sizes, mime);
    }

    /// Any chunking, backend mix, MIME length and pair of limits: the same answer from both, and the file itself
    /// whenever the limits allow it.
    function testFuzz_wholeFiles(uint256 seed, uint8 count, uint256 rawMask, uint256 maxBytes, uint256 maxChunks)
        public
    {
        uint256 n = bound(count, 1, 12);
        string memory mime = mimeOfLength(1 + seed % 127);
        (bytes32 cid, bytes memory content,) = fuzzFile(seed, n, rawMask, mime);
        // Half the time near the boundaries, half the time anything.
        if (seed % 2 == 0) {
            maxBytes = bound(maxBytes, content.length - 1, content.length + 1);
            maxChunks = bound(maxChunks, n - 1, n + 1);
        }
        (bool ok, bytes memory ret) = both(fileCall(cid, maxBytes, maxChunks));
        assertEq(ok, content.length <= maxBytes && n <= maxChunks, "succeeds exactly within the limits");
        if (ok) assertEq(ret, abi.encode(mime, content));
        both(pathCall(cid, "", maxBytes, maxChunks));
        bothReturn(pathCall(one("f", cid, false), "f", MAX, MAX), abi.encode(mime, content));
    }

    /// Any range, in bounds or not, of any chunking and backend mix, under any limits: the same answer from both, and
    /// the slice whenever bounds and limits allow it.
    function testFuzz_ranges(
        uint256 seed,
        uint8 count,
        uint256 rawMask,
        uint256 start,
        uint256 length,
        uint256 maxBytes,
        uint256 maxChunks
    ) public {
        uint256 n = bound(count, 1, 8);
        (bytes32 cid, bytes memory content, uint256[] memory sizes) = fuzzFile(seed, n, rawMask, "text/plain");
        uint256 total = content.length;
        if (seed % 4 != 0) {
            start = bound(start, 0, total);
            length = bound(length, 0, total - start);
        }
        if (seed % 3 != 0) {
            maxBytes = bound(maxBytes, 0, total + 1);
            maxChunks = bound(maxChunks, 0, n + 1);
        }
        checkRange(cid, content, sizes, start, length, maxBytes, maxChunks);
    }

    /// @dev Both readers answer the range alike: out of bounds, refused by the limits, or the slice.
    function checkRange(
        bytes32 cid,
        bytes memory content,
        uint256[] memory sizes,
        uint256 start,
        uint256 length,
        uint256 maxBytes,
        uint256 maxChunks
    ) internal view {
        (bool ok, bytes memory ret) = both(rangeCall(cid, start, length, maxBytes, maxChunks));
        if (start > content.length || length > content.length - start) {
            assertFalse(ok);
            assertEq(
                ret, abi.encodeWithSelector(ContentReaderV2.RangeOutOfBounds.selector, start, length, content.length)
            );
            return;
        }
        (uint256 touchedBytes, uint256 touchedChunks) = touched(sizes, start, length);
        assertEq(ok, length == 0 || (touchedBytes <= maxBytes && touchedChunks <= maxChunks), "succeeds within limits");
        if (ok) assertEq(ret, abi.encode("text/plain", slice(content, start, length)));
    }

    /// `testFuzz_ranges` over full-size chunks (24,575 bytes) and a short tail, raw or FastLZ where it fits.
    function testFuzz_rangesOverFullSizeChunks(
        uint256 seed,
        uint8 count,
        uint256 rawMask,
        uint256 start,
        uint256 length
    ) public {
        uint256 n = bound(count, 1, 3) + 1;
        uint256[] memory sizes = new uint256[](n);
        uint256 total;
        for (uint256 i; i < n; i++) {
            sizes[i] = i + 1 < n ? RAW_MAX : 1 + seed % RAW_MAX;
            total += sizes[i];
        }
        bytes memory content = bytes.concat(runBytes(total / 2), deterministicBytes(total - total / 2, "v2 full"));
        bytes32[] memory ids = new bytes32[](n);
        uint256 off;
        for (uint256 i; i < n; i++) {
            bytes memory piece = slice(content, off, sizes[i]);
            bool fastLz = (rawMask >> i) & 1 == 0 && LibZip.flzCompress(piece).length <= flz.maxInputSize();
            ids[i] = fastLz ? flzChunk(piece) : rawChunk(piece);
            off += sizes[i];
        }
        bytes32 cid = createFileFromChunks(ids, sizes, "text/plain");
        start = bound(start, 0, total);
        length = bound(length, 0, total - start);
        bothReturn(rangeCall(cid, start, length, MAX, MAX), abi.encode("text/plain", slice(content, start, length)));
        if (seed % 8 == 0) bothReturn(fileCall(cid, MAX, MAX), abi.encode("text/plain", content));
    }

    /// The full sizes and number of the chunks `[start, start + length)` touches.
    function touched(uint256[] memory sizes, uint256 start, uint256 length)
        internal
        pure
        returns (uint256 bytes_, uint256 chunks)
    {
        uint256 at;
        for (uint256 i; i < sizes.length; i++) {
            uint256 end = at + sizes[i];
            if (end > start && at < start + length) {
                bytes_ += sizes[i];
                chunks++;
            }
            at = end;
        }
    }
}
