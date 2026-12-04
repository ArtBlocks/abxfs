// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {VmSafe} from "forge-std/Vm.sol";
import {BaseCompanionTest} from "./Base.t.sol";
import {GasMeter} from "./FileDataReader.t.sol";
import {ContentReader} from "../src/ContentReader.sol";
import {ContentReaderV2} from "../src/ContentReaderV2.sol";
import {IChunkStore} from "@abxfs/core/interfaces/IChunkStore.sol";
import {Sstore2Backend} from "@abxfs/core/backends/Sstore2Backend.sol";
import {SSTORE2} from "solady/utils/SSTORE2.sol";

/// @dev Hostile storage backend. Deliberately does NOT inherit IStorageBackend so `retrieve` can be non-view and try
///      state writes, logs and value calls (all of which halt under the STATICCALL that ChunkStore makes). Behaviour is
///      chosen per pointer and can change at any time (`setMode`), and the whole contract can be swapped with vm.etch.
contract ChaosBackend {
    // Modes
    uint8 internal constant HONEST = 0;
    uint8 internal constant FLIP_BYTE = 1; // same length, wrong hash
    uint8 internal constant SHORT = 2; // one byte short
    uint8 internal constant LONG = 3; // one byte long
    uint8 internal constant RETURN_BOMB = 4; // valid header + data, then 1 MiB of junk
    uint8 internal constant REVERT_BOMB = 5; // 1 MiB of revert data
    uint8 internal constant BURN = 6; // infinite loop
    uint8 internal constant BAD_OFFSET = 7; // ABI offset 0
    uint8 internal constant BAD_LENGTH = 8; // ABI length size+1, same return size
    uint8 internal constant REVERT = 9; // plain revert
    uint8 internal constant WRITE_ATTEMPT = 10; // SSTORE under STATICCALL
    uint8 internal constant GAS_BELOW = 11; // honest only when gasleft() < threshold
    uint8 internal constant GAS_ABOVE = 12; // honest only when gasleft() >= threshold
    uint8 internal constant WARM_ONLY = 13; // honest only when `probe` is already warm (EIP-2929)
    uint8 internal constant COLD_ONLY = 14; // honest only when `probe` is cold
    uint8 internal constant REENTER = 15; // static re-entry into `reenterTarget`, then honest
    uint8 internal constant EMPTY = 16; // abi.encode("")
    uint8 internal constant GARBAGE = 17; // right length, pseudo-random content
    uint8 internal constant LOG_ATTEMPT = 18; // LOG under STATICCALL
    uint8 internal constant VALUE_CALL = 19; // CALL with value under STATICCALL
    uint8 internal constant SLOW_HONEST = 20; // burns ~2M gas, then honest
    uint8 internal constant RAW_SHAPED = 21; // returns exactly 0x40+padded bytes but data not ABI-padded with zeros
    uint8 public constant MODES = 22;

    mapping(bytes32 => bytes) internal _stored;
    mapping(bytes32 => uint8) public modeOf;
    bool public readableFlag = true;
    uint256 public gasThreshold = 5_000_000;
    address public probe;
    address public reenterTarget;
    bytes public reenterCall;
    bool public forcePointer;
    bytes32 public forcedPointer;
    uint256 public sink;

    event Touched();

    function setMode(bytes32 p, uint8 m) external {
        modeOf[p] = m;
    }

    function setReadable(bool r) external {
        readableFlag = r;
    }

    function setGasThreshold(uint256 g) external {
        gasThreshold = g;
    }

    function setProbe(address a) external {
        probe = a;
    }

    function setReenter(address t, bytes calldata c) external {
        reenterTarget = t;
        reenterCall = c;
    }

    function setForcedPointer(bool on, bytes32 p) external {
        forcePointer = on;
        forcedPointer = p;
    }

    /// @dev Lets a test seed the bytes served at an arbitrary pointer (e.g. a forced one).
    function seed(bytes32 p, bytes calldata data) external {
        _stored[p] = data;
    }

    function store(bytes calldata input, address) external returns (bytes32 p) {
        p = forcePointer ? forcedPointer : keccak256(abi.encodePacked(input, address(this)));
        _stored[p] = input;
    }

    function readable() external view returns (bool) {
        return readableFlag;
    }

    function retrieval() external pure returns (bytes32, string memory) {
        return ("evm", "");
    }

    function maxInputSize() external pure returns (uint256) {
        return type(uint256).max;
    }

    function retrieve(bytes32 p) external returns (bytes memory out) {
        uint8 m = modeOf[p];
        out = _stored[p];
        if (m == HONEST) return out;
        if (m == FLIP_BYTE) {
            if (out.length != 0) out[0] = bytes1(uint8(out[0]) ^ 1);
            return out;
        }
        if (m == SHORT) {
            assembly ("memory-safe") {
                mstore(out, sub(mload(out), gt(mload(out), 0)))
            }
            return out;
        }
        if (m == LONG) return bytes.concat(out, hex"00");
        if (m == RETURN_BOMB) {
            assembly {
                let n := mload(out)
                let base := mload(0x40)
                mstore(base, 0x20)
                mstore(add(base, 0x20), n)
                mcopy(add(base, 0x40), add(out, 0x20), n)
                return(base, add(add(0x40, n), 0x100000))
            }
        }
        if (m == REVERT_BOMB) {
            assembly {
                revert(0, 0x100000)
            }
        }
        if (m == BURN) {
            assembly {
                for {} 1 {} { pop(sload(0x77)) }
            }
        }
        if (m == BAD_OFFSET) {
            assembly {
                let n := mload(out)
                let base := mload(0x40)
                mstore(base, 0x00)
                mstore(add(base, 0x20), n)
                mcopy(add(base, 0x40), add(out, 0x20), n)
                return(base, add(0x40, and(add(n, 0x1f), not(0x1f))))
            }
        }
        if (m == BAD_LENGTH) {
            assembly {
                let n := mload(out)
                let base := mload(0x40)
                mstore(base, 0x20)
                mstore(add(base, 0x20), add(n, 1))
                mcopy(add(base, 0x40), add(out, 0x20), n)
                return(base, add(0x40, and(add(n, 0x1f), not(0x1f))))
            }
        }
        if (m == REVERT) revert("hostile: no");
        if (m == WRITE_ATTEMPT) {
            sink = 1;
            return out;
        }
        if (m == GAS_BELOW) {
            if (gasleft() < gasThreshold) return out;
            revert("hostile: too much gas");
        }
        if (m == GAS_ABOVE) {
            if (gasleft() >= gasThreshold) return out;
            revert("hostile: too little gas");
        }
        if (m == WARM_ONLY || m == COLD_ONLY) {
            address a = probe;
            uint256 g = gasleft();
            assembly {
                mstore(0x00, extcodesize(a)) // kept: an unused EXTCODESIZE is optimized away
            }
            bool warm = g - gasleft() < 1000;
            if ((m == WARM_ONLY) == warm) return out;
            revert("hostile: warmth");
        }
        if (m == REENTER) {
            (bool ok,) = reenterTarget.staticcall(reenterCall);
            ok; // either way
            return out;
        }
        if (m == EMPTY) return "";
        if (m == GARBAGE) {
            for (uint256 i; i < out.length; ++i) {
                out[i] = bytes1(uint8(uint256(keccak256(abi.encode(p, i)))));
            }
            return out;
        }
        if (m == LOG_ATTEMPT) {
            emit Touched();
            return out;
        }
        if (m == VALUE_CALL) {
            (bool ok,) = payable(address(0xdead)).call{value: 0}(""); // CALL with zero value is allowed in static
            ok;
            (ok,) = payable(address(0xdead)).call{value: 1}(""); // a value transfer fails under STATICCALL
            if (!ok) revert("hostile: value");
            return out;
        }
        if (m == SLOW_HONEST) {
            uint256 until = gasleft() > 2_100_000 ? gasleft() - 2_000_000 : 0;
            assembly {
                for {} gt(gas(), until) {} { pop(sload(0x77)) }
            }
            return out;
        }
        if (m == RAW_SHAPED) {
            // A correctly-sized ABI bytes whose padding bytes are non-zero. ChunkStore copies only `size` bytes.
            assembly {
                let n := mload(out)
                let base := mload(0x40)
                mstore(base, 0x20)
                mstore(add(base, 0x20), n)
                let padded := and(add(n, 0x1f), not(0x1f))
                // fill padding with 0xff first
                mstore(add(add(base, 0x40), sub(padded, 0x20)), not(0))
                mcopy(add(base, 0x40), add(out, 0x20), n)
                return(base, add(0x40, padded))
            }
        }
        return out;
    }

    receive() external payable {}
}

/// @dev Code that reverts on anything (swapped in with vm.etch to simulate a backend that self-destructed and was
///      redeployed as something else, or changed behaviour).
contract RevertAllBackend {
    fallback() external payable {
        revert("hostile: gone");
    }
}

/// @dev Org/hook for readProject: every function can be told to bomb, revert, or return a chosen CID.
contract HostileProject {
    uint8 public mode; // 0 honest, 1 return bomb, 2 revert bomb, 3 burn, 4 short return, 5 dirty address
    bytes32 public cid;
    address public hookAddr;

    function set(uint8 m, bytes32 c, address h) external {
        mode = m;
        cid = c;
        hookAddr = h == address(0) ? address(this) : h;
    }

    function paramHooks() external view returns (address, address, address) {
        _misbehave();
        if (mode == 5) {
            assembly {
                mstore(0x00, not(0)) // dirty high bits in the address word
                mstore(0x20, 0)
                mstore(0x40, 0)
                return(0x00, 0x60)
            }
        }
        return (hookAddr, address(0), address(0));
    }

    struct Version {
        bytes32 cid;
        uint40 publishedAt;
        address publisher;
    }

    function versionAt(address, uint256, uint256) external view returns (Version memory v) {
        _misbehave();
        v.cid = cid;
    }

    function getTag(address, uint256, string calldata) external view returns (uint256, bytes32) {
        _misbehave();
        return (1, cid);
    }

    function latestVersion(address, uint256) external view returns (uint256, bytes32) {
        _misbehave();
        return (1, cid);
    }

    function _misbehave() internal view {
        uint8 m = mode;
        if (m == 1) {
            assembly {
                return(0, 0x100000)
            }
        }
        if (m == 2) {
            assembly {
                revert(0, 0x100000)
            }
        }
        if (m == 3) {
            uint256 x;
            while (true) {
                x = uint256(keccak256(abi.encode(x)));
            }
        }
        if (m == 4) {
            assembly {
                return(0, 0x10)
            }
        }
    }
}

/// @notice Stateless differential fuzz of ContentReader (v1) against ContentReaderV2 over the real content layer, with
///         files built from canonical raw, FastLZ, a second raw backend, and hostile backends in every mode, including
///         unverified (non-readable) and lying records, attacker-chosen pointers, backends swapped by vm.etch, and
///         canonical SSTORE2 pointers tampered with vm.etch (impossible on chain; it shows what the hash check alone buys).
///
///         Properties, for every read (readFile, readFileRange, readPath, tight limits):
///           P1 integrity: whenever v2 (or v1) succeeds, the bytes are exactly the file's committed bytes / range.
///           P2 equivalence: for deterministic backends, v1 and v2 agree on success and on the exact return/revert data.
///           P3 integrity only, for v2x (a non-canonical v2 whose "raw backend" is the hostile backend itself).
contract ContentReaderV2HostileFuzzTest is BaseCompanionTest {
    ContentReader internal v1;
    ContentReaderV2 internal v2;
    ContentReaderV2 internal v2x;
    ChaosBackend internal chaos;
    Sstore2Backend internal raw2;

    uint256 internal constant G = 60_000_000;
    uint256 internal constant MAX = type(uint256).max;
    string internal constant MIME = "text/html";

    // Per-run bookkeeping
    bool internal nondet;
    uint256 internal divergences;
    uint256 internal okBoth;
    uint256 internal failBoth;
    uint256 internal v2xOnly;
    uint256 internal checks;

    struct Built {
        bytes32 id;
        bytes expected; // the bytes the record commits to (for impossible records: bytes no backend serves)
        uint256 size;
    }

    function setUp() public virtual override {
        super.setUp();
        v1 = new ContentReader(address(directoryStore), address(fileStore));
        v2 = new ContentReaderV2(address(directoryStore), address(fileStore), address(raw));
        chaos = new ChaosBackend();
        raw2 = new Sstore2Backend();
        v2x = new ContentReaderV2(address(directoryStore), address(fileStore), address(chaos));
        chaos.setProbe(address(raw));
        vm.deal(address(chaos), 1 ether);
        // A small file the REENTER mode reads through v2 from inside retrieve.
        bytes32 small = writeFile("reentered", "text/plain");
        chaos.setReenter(address(v2), abi.encodeCall(ContentReader.readFile, (small, MAX, MAX)));
    }

    // ------------------------------------------------------------------ chunk factory

    function _bytes(uint256 seed, uint256 n) internal pure returns (bytes memory out) {
        out = new bytes(n);
        uint256 w;
        for (uint256 i; i < n; ++i) {
            if (i % 32 == 0) w = uint256(keccak256(abi.encode(seed, i)));
            out[i] = bytes1(uint8(w >> (8 * (i % 32))));
        }
    }

    function _size(uint256 r, bool big) internal pure returns (uint256) {
        uint256 bucket = r % 10;
        if (bucket < 3) return 1 + (r >> 8) % 40; // tiny
        if (bucket < 6) return 200 + (r >> 8) % 120; // around the 256-byte direct-copy line
        if (bucket < 9) return 300 + (r >> 8) % 2700; // medium
        return big ? 20_000 + (r >> 8) % 4576 : 3000 + (r >> 8) % 1000; // up to the 24,575 SSTORE2 cap
    }

    function _isNondet(uint8 mode) internal pure returns (bool) {
        return mode == 11 || mode == 12 || mode == 13 || mode == 14;
    }

    function _chunk(uint256 seed, uint256 i) internal returns (Built memory b) {
        uint256 r = uint256(keccak256(abi.encode(seed, i, "chunk")));
        uint256 kind = r % 10;
        uint8 mode = uint8((r >> 32) % 22);
        bool big = kind == 0 || kind == 6;
        uint256 n = _size(r >> 64, big);
        bytes memory data = _bytes(r, n);
        b.size = n;
        b.expected = data;
        if (kind == 0 || kind == 9) {
            b.id = rawChunk(data);
        } else if (kind == 1) {
            b.id = flzChunk(data);
        } else if (kind == 2) {
            b.id = chunkStore.write(address(raw2), data, keccak256(data), uint48(n));
        } else if (kind == 3 || kind == 4) {
            // Hostile backend, honest at write: verified (readable) or a bare claim (non-readable); then any mode.
            chaos.setReadable(kind == 3);
            b.id = chunkStore.write(address(chaos), data, keccak256(data), uint48(n));
            chaos.setMode(_pointer(b.id), mode);
            if (_isNondet(mode)) nondet = true;
        } else if (kind == 5) {
            // A lying hash: the record commits to `data` with its first byte flipped; FLIP_BYTE then serves exactly it.
            chaos.setReadable(false);
            bytes memory lie = bytes.concat(data);
            lie[0] = bytes1(uint8(lie[0]) ^ 1);
            b.id = chunkStore.write(address(chaos), data, keccak256(lie), uint48(n));
            b.expected = lie;
            chaos.setMode(_pointer(b.id), mode);
            if (_isNondet(mode)) nondet = true;
        } else if (kind == 6) {
            // Canonical raw chunk whose SSTORE2 code is then tampered with (impossible on chain).
            b.id = rawChunk(data);
            _tamper(_pointer(b.id), data, uint8((r >> 40) % 6));
        } else if (kind == 7) {
            // A lying size: no backend can ever serve a chunk of this record.
            chaos.setReadable(false);
            uint256 claimed = (r >> 48) % 3 == 0 && n > 1 ? n - 1 : n + 1 + ((r >> 50) % 2) * 999;
            b.id = chunkStore.write(address(chaos), data, keccak256(data), uint48(claimed));
            b.size = claimed;
            b.expected = _bytes(r ^ 0xdead, claimed);
            chaos.setMode(_pointer(b.id), mode);
            if (_isNondet(mode)) nondet = true;
        } else {
            // kind 8: hostile backend with an attacker-chosen pointer.
            b = _forcedPointerChunk(r, data, mode);
        }
    }

    function _forcedPointerChunk(uint256 r, bytes memory data, uint8 mode) internal returns (Built memory b) {
        uint256 which = (r >> 56) % 5;
        bytes32 p;
        if (which == 0) {
            // the canonical SSTORE2 pointer of the very same data
            bytes32 rid = rawChunk(data);
            p = _pointer(rid);
        } else if (which == 1) {
            p = bytes32(uint256(1) << 200 | uint256(uint160(address(0xBEEF))));
        } else if (which == 2) {
            p = bytes32(uint256(uint160(address(v2))));
        } else if (which == 3) {
            p = bytes32(uint256(4)); // identity precompile
        } else {
            // a canonical SSTORE2 pointer holding DIFFERENT data of the same length
            bytes memory other = _bytes(r ^ 0xabc, data.length);
            p = _pointer(rawChunk(other));
        }
        chaos.setForcedPointer(true, p);
        chaos.setReadable(true);
        chaos.setMode(p, 0);
        b.id = chunkStore.write(address(chaos), data, keccak256(data), uint48(data.length));
        chaos.setForcedPointer(false, 0);
        chaos.setMode(p, mode);
        if (_isNondet(mode)) nondet = true;
        b.size = data.length;
        b.expected = data;
    }

    function _pointer(bytes32 id) internal view returns (bytes32 p) {
        (,, p,) = chunkStore.recordOf(id);
    }

    /// @dev Simulated, impossible-on-chain changes to a canonical SSTORE2 pointer's code.
    function _tamper(bytes32 pointer, bytes memory data, uint8 how) internal {
        address p = address(uint160(uint256(pointer)));
        bytes memory code;
        if (how == 0) {
            code = bytes.concat(hex"00", data);
            code[code.length - 1] = bytes1(uint8(code[code.length - 1]) ^ 0x80); // same length, wrong bytes
        } else if (how == 1) {
            code = bytes.concat(hex"ff", data); // first byte not STOP, data intact
        } else if (how == 2) {
            code = bytes.concat(hex"00", data, hex"00"); // one byte longer
        } else if (how == 3) {
            code = data; // one byte shorter (STOP removed)
            // revm takes code starting 0xEF01 for an EIP-7702 designator, and vm.etch refuses one that is not 23 bytes
            // (about 1 in 65,536 random chunks). No contract can have code starting 0xEF (EIP-3541), so prefix 0xFF:
            // still not the recorded shape (how == 1), and how == 5 covers the designator itself.
            if (code.length >= 2 && code[0] == 0xef && code[1] == 0x01) code = bytes.concat(hex"ff", data);
        } else if (how == 4) {
            code = ""; // code removed (as if self-destructed)
        } else {
            code = bytes.concat(hex"ef0100", bytes20(address(raw))); // a 7702-style designator
        }
        vm.etch(p, code);
    }

    // ------------------------------------------------------------------ file assembly

    function _file(uint256 seed, uint256 count)
        internal
        returns (bytes32 cid, bytes memory content, bytes32[] memory ids, uint256[] memory sizes)
    {
        ids = new bytes32[](count);
        sizes = new uint256[](count);
        for (uint256 i; i < count; ++i) {
            Built memory b = _chunk(seed, i);
            ids[i] = b.id;
            sizes[i] = b.size;
            content = bytes.concat(content, b.expected);
        }
        cid = createFileFromChunks(ids, sizes, MIME);
    }

    // ------------------------------------------------------------------ checks

    function _check(bytes memory call, bytes memory expected) internal {
        (bool ok1, bytes memory r1) = address(v1).staticcall{gas: G}(call);
        (bool ok2, bytes memory r2) = address(v2).staticcall{gas: G}(call);
        (bool okx, bytes memory rx) = address(v2x).staticcall{gas: G}(call);
        if (ok2) _assertServes(r2, expected, "v2 served bytes the records do not commit to");
        if (ok1) _assertServes(r1, expected, "v1 served bytes the records do not commit to");
        if (okx) _assertServes(rx, expected, "v2x served bytes the records do not commit to");
        ++checks;
        if (ok1 && ok2) ++okBoth;
        if (!ok1 && !ok2) ++failBoth;
        if (okx && !ok2) ++v2xOnly;
        if (!nondet) {
            assertEq(ok2, ok1, "v1/v2 success differs for deterministic backends");
            assertEq(r2, r1, "v1/v2 return or revert data differs for deterministic backends");
        } else if (ok1 != ok2 || keccak256(r1) != keccak256(r2)) {
            ++divergences;
        }
    }

    function _assertServes(bytes memory ret, bytes memory expected, string memory why) internal pure {
        (string memory mime, bytes memory data) = abi.decode(ret, (string, bytes));
        require(keccak256(bytes(mime)) == keccak256(bytes(MIME)), "wrong mime");
        require(keccak256(data) == keccak256(expected), why);
        // strict canonical encoding: re-encode must be identical
        require(keccak256(abi.encode(mime, data)) == keccak256(ret), "non-canonical encoding");
    }

    function _slice(bytes memory src, uint256 start, uint256 len) internal pure returns (bytes memory) {
        return slice(src, start, len);
    }

    // ------------------------------------------------------------------ fuzz entry points

    function testFuzz_hostileFiles(uint256 seed) public {
        _body(seed);
    }

    function _body(uint256 seed) internal {
        uint256 count = 1 + seed % 6;
        (bytes32 cid, bytes memory content,,) = _file(seed, count);
        uint256 size = content.length;

        _check(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)), content);

        // two random ranges, including zero-length and full
        for (uint256 k; k < 3; ++k) {
            uint256 r = uint256(keccak256(abi.encode(seed, k, "range")));
            uint256 start = size == 0 ? 0 : r % (size + 1);
            uint256 len = size - start == 0 ? 0 : (r >> 128) % (size - start + 1);
            if (k == 2) (start, len) = (0, size);
            _check(
                abi.encodeCall(ContentReader.readFileRange, (cid, start, len, MAX, MAX)), _slice(content, start, len)
            );
        }

        // a directory serving the file as index.html
        string[] memory names = new string[](1);
        bytes32[] memory cids = new bytes32[](1);
        bool[] memory dirs = new bool[](1);
        (names[0], cids[0]) = ("index.html", cid);
        bytes32 site = writeDir(names, cids, dirs);
        _check(abi.encodeCall(ContentReader.readPath, (site, "", MAX, MAX)), content);
        _check(abi.encodeCall(ContentReader.readPath, (site, "index.html", MAX, MAX)), content);

        // tight limits: both must refuse identically (only checked for equality; the bytes check needs success)
        uint256 mb = (seed >> 64) % (size + 2);
        uint256 mc = (seed >> 128) % (count + 2);
        _check(abi.encodeCall(ContentReader.readFile, (cid, mb, mc)), content);

        // the hostile backend changes its code entirely afterwards (redeploy / metamorphic)
        if ((seed >> 200) % 4 == 0) {
            vm.etch(address(chaos), address(new RevertAllBackend()).code);
            _check(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)), content);
        }
        if (divergences != 0) emit log_named_uint("nondeterministic-mode divergences", divergences);
    }

    /// @dev Many-chunk files (several leaves) mixing all kinds; larger, fewer runs.
    function testFuzz_hostileManyChunkFiles(uint256 seed) public {
        uint256 count = 7 + seed % 30;
        (bytes32 cid, bytes memory content,,) = _file(seed, count);
        _check(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)), content);
        uint256 r = uint256(keccak256(abi.encode(seed, "range")));
        uint256 start = r % (content.length + 1);
        uint256 len = (r >> 128) % (content.length - start + 1);
        _check(abi.encodeCall(ContentReader.readFileRange, (cid, start, len, MAX, MAX)), _slice(content, start, len));
    }

    // ------------------------------------------------------------------ multi-leaf, multi-level chunk trees

    struct TNode {
        bytes32 id;
        uint256 count;
        uint256 bytes_;
    }

    function _chunks(uint256 seed, uint256 count)
        internal
        returns (bytes32[] memory ids, uint256[] memory sizes, bytes memory content)
    {
        ids = new bytes32[](count);
        sizes = new uint256[](count);
        for (uint256 i; i < count; ++i) {
            Built memory b = _chunk(seed, i);
            (ids[i], sizes[i]) = (b.id, b.size);
            content = bytes.concat(content, b.expected);
        }
    }

    function _leaves(uint256 seed, bytes32[] memory ids, uint256[] memory sizes) internal returns (TNode[] memory out) {
        TNode[] memory tmp = new TNode[](ids.length);
        uint256 n;
        for (uint256 from; from < ids.length; n++) {
            uint256 take = 1 + uint256(keccak256(abi.encode(seed, from, "leaf"))) % 4;
            uint256 to = from + take > ids.length ? ids.length : from + take;
            bytes memory blob = hex"00";
            for (uint256 i = from; i < to; i++) {
                blob = bytes.concat(blob, ids[i], bytes6(uint48(sizes[i])));
                tmp[n].bytes_ += sizes[i];
            }
            tmp[n].count = to - from;
            tmp[n].id = fileStore.putChunkNode(blob);
            from = to;
        }
        out = new TNode[](n);
        for (uint256 i; i < n; i++) {
            out[i] = tmp[i];
        }
    }

    function _branchOf(uint8 level, TNode[] memory kids, uint256 from, uint256 to) internal returns (TNode memory t) {
        bytes memory b = abi.encodePacked(level, uint16(to - from));
        for (uint256 i = from; i < to; i++) {
            t.count += kids[i].count;
            t.bytes_ += kids[i].bytes_;
            b = bytes.concat(b, kids[i].id, bytes4(uint32(t.count)), bytes6(uint48(t.bytes_)));
        }
        t.id = fileStore.putChunkNode(b);
    }

    function _level(uint256 seed, uint8 level, TNode[] memory nodes) internal returns (TNode[] memory out) {
        if (level == 3 || nodes.length <= 3) {
            out = new TNode[](1);
            out[0] = _branchOf(level, nodes, 0, nodes.length);
            return out;
        }
        TNode[] memory tmp = new TNode[](nodes.length);
        uint256 n;
        for (uint256 from; from < nodes.length; n++) {
            uint256 take = 2 + uint256(keccak256(abi.encode(seed, level, from))) % 2;
            uint256 left = nodes.length - from;
            if (take > left) take = left;
            if (left - take == 1) take += 1;
            tmp[n] = _branchOf(level, nodes, from, from + take);
            from += take;
        }
        out = new TNode[](n);
        for (uint256 i; i < n; i++) {
            out[i] = tmp[i];
        }
    }

    /// @dev Chunks of every kind under leaves of 1..4 records and up to three branch levels: ranges cross leaves and
    ///      branches, and the one-or-two-chunk range path (ids from `locateByte`) runs on deep trees.
    function testFuzz_multiLevelTrees(uint256 seed) public {
        (bytes32[] memory ids, uint256[] memory sizes, bytes memory content) = _chunks(seed, 8 + seed % 24);
        TNode[] memory nodes = _leaves(seed, ids, sizes);
        for (uint8 level = 1; nodes.length > 1; level++) {
            nodes = _level(seed, level, nodes);
        }
        bytes32 cid = fileStore.createFile(nodes[0].id, MIME, 0, 0);
        _check(abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX)), content);
        for (uint256 k; k < 6; ++k) {
            uint256 r = uint256(keccak256(abi.encode(seed, k, "mrange")));
            uint256 start = r % (content.length + 1);
            uint256 len = content.length - start == 0 ? 0 : (r >> 128) % (content.length - start + 1);
            if (k >= 3 && len > 0) len = 1 + (len % 600); // short ranges: the one-or-two-chunk path
            _check(
                abi.encodeCall(ContentReader.readFileRange, (cid, start, len, MAX, MAX)), _slice(content, start, len)
            );
        }
        assertGt(fileStore.getFileInfo(cid).rootLevel, 0);
    }
}

/// @notice ContentReaderV2 against hostile actors, case by case: bombs and starvation, call kinds and state, hostile
///         projects, pointer code that cannot change on chain, front-running a chunk, and gas against ContentReader.
contract ContentReaderV2HostileTest is BaseCompanionTest {
    ContentReader internal v1;
    ContentReaderV2 internal v2;
    ChaosBackend internal chaos;
    GasMeter internal meter;

    uint256 internal constant MAX = type(uint256).max;
    uint256 internal constant G = 30_000_000;

    // mode numbers from ChaosBackend
    uint8 internal constant HONEST = 0;
    uint8 internal constant BURN = 6;
    uint8 internal constant RETURN_BOMB = 4;
    uint8 internal constant REVERT_BOMB = 5;
    uint8 internal constant WRITE_ATTEMPT = 10;
    uint8 internal constant REENTER = 15;
    uint8 internal constant LOG_ATTEMPT = 18;
    uint8 internal constant VALUE_CALL = 19;

    function setUp() public override {
        super.setUp();
        v1 = new ContentReader(address(directoryStore), address(fileStore));
        v2 = new ContentReaderV2(address(directoryStore), address(fileStore), address(raw));
        chaos = new ChaosBackend();
        meter = new GasMeter();
    }

    // ------------------------------------------------------------------ helpers

    function _chaosChunk(bytes memory data, uint8 mode) internal returns (bytes32 id) {
        chaos.setReadable(true);
        id = chunkStore.write(address(chaos), data, keccak256(data), uint48(data.length));
        (,, bytes32 p,) = chunkStore.recordOf(id);
        chaos.setMode(p, mode);
    }

    /// @dev [canonical raw chunk of `rawBytes`] ++ [hostile chunk of `tail`].
    function _rawThenChaos(uint256 rawBytes, bytes memory tail, uint8 mode)
        internal
        returns (bytes32 cid, bytes memory content)
    {
        bytes memory head = deterministicBytes(rawBytes, "head");
        bytes32[] memory ids = new bytes32[](2);
        uint256[] memory sizes = new uint256[](2);
        ids[0] = rawChunk(head);
        sizes[0] = head.length;
        ids[1] = _chaosChunk(tail, mode);
        sizes[1] = tail.length;
        cid = createFileFromChunks(ids, sizes, "text/html");
        content = bytes.concat(head, tail);
    }

    function _call(address reader, bytes memory data) internal view returns (bool ok, bytes memory ret) {
        (ok, ret) = reader.staticcall{gas: G}(data);
    }

    // ================================================================== bombs, starvation, static violations

    function test_bombsAndStarvationAreContainedAlike() public {
        uint8[6] memory modes = [RETURN_BOMB, REVERT_BOMB, BURN, WRITE_ATTEMPT, LOG_ATTEMPT, VALUE_CALL];
        for (uint256 i; i < modes.length; i++) {
            (bytes32 cid,) = _rawThenChaos(500, abi.encodePacked("<p>mode ", vm.toString(modes[i]), "</p>"), modes[i]);
            bytes memory call = abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX));
            (bool ok1, bytes memory r1) = _call(address(v1), call);
            uint256 g = gasleft();
            (bool ok2, bytes memory r2) = _call(address(v2), call);
            uint256 used2 = g - gasleft();
            assertFalse(ok1 || ok2);
            assertEq(r2, r1, "same revert data");
            assertEq(bytes4(r2), IChunkStore.RetrieveFailed.selector, "a fixed-size store error, never the bomb");
            assertEq(r2.length, 68);
            emit log_named_uint(string.concat("mode ", vm.toString(modes[i]), " v2 gas used of 30M"), used2);
        }
    }

    // ================================================================== state changes / call kinds

    /// @dev Records every account and storage access made while v2 reads files built from every backend kind and every
    ///      hostile mode, and a hostile project. Asserts: no storage write anywhere; no CALL/DELEGATECALL/CALLCODE/
    ///      CREATE/SELFDESTRUCT anywhere below v2; v2 itself only STATICCALLs the three stores or the org/hook it was
    ///      asked to read, and only EXTCODESIZE/EXTCODECOPYs pointers of canonical raw records.
    function test_readsAreStaticAndTouchOnlyExpectedAccounts() public {
        bytes32[] memory cids = new bytes32[](10);
        cids[0] = writeFile(deterministicBytes(60_000, "static raw"), "text/html");
        uint256[] memory s = new uint256[](3);
        (s[0], s[1], s[2]) = (300, 5000, 12);
        cids[1] = writeFileSized(runBytes(5312), s, true, "text/html");
        uint8[8] memory modes =
            [HONEST, BURN, WRITE_ATTEMPT, LOG_ATTEMPT, VALUE_CALL, REENTER, RETURN_BOMB, REVERT_BOMB];
        chaos.setReenter(address(v2), abi.encodeCall(ContentReader.readFile, (cids[0], MAX, MAX)));
        for (uint256 i; i < modes.length; i++) {
            (cids[2 + i],) = _rawThenChaos(700, abi.encodePacked("<p>static ", vm.toString(i), "</p>"), modes[i]);
        }
        HostileProject proj = new HostileProject();
        proj.set(0, cids[0], address(0));

        vm.startStateDiffRecording();
        for (uint256 i; i < cids.length; i++) {
            _call(address(v2), abi.encodeCall(ContentReader.readFile, (cids[i], MAX, MAX)));
            _call(address(v2), abi.encodeCall(ContentReader.readFileRange, (cids[i], 1, 600, MAX, MAX)));
        }
        _call(address(v2), abi.encodeCall(ContentReader.readProject, (address(proj), 1, 0, "", "", MAX, MAX)));
        VmSafe.AccountAccess[] memory acc = vm.stopAndReturnStateDiff();

        uint256 v2Frames;
        uint256 directCopies;
        uint256 attemptedWrites;
        for (uint256 i; i < acc.length; i++) {
            VmSafe.AccountAccess memory a = acc[i];
            for (uint256 j; j < a.storageAccesses.length; j++) {
                if (a.storageAccesses[j].isWrite) {
                    // Only the hostile backend's own attempted SSTORE, which halts its static frame (reverted).
                    emit log_named_address("attempted write by", a.storageAccesses[j].account);
                    assertEq(a.storageAccesses[j].account, address(chaos), "a storage write by a non-hostile account");
                    assertTrue(a.storageAccesses[j].reverted, "a storage write that took effect");
                    ++attemptedWrites;
                }
            }
            if (a.kind == VmSafe.AccountAccessKind.StaticCall && a.account == address(v2)) ++v2Frames;
            bool below = a.accessor != address(this);
            if (below) {
                assertTrue(
                    a.kind != VmSafe.AccountAccessKind.Call || a.reverted || a.value == 0,
                    "value-bearing CALL below v2 that did not revert"
                );
                assertTrue(a.kind != VmSafe.AccountAccessKind.DelegateCall, "DELEGATECALL below v2");
                assertTrue(a.kind != VmSafe.AccountAccessKind.CallCode, "CALLCODE below v2");
                assertTrue(a.kind != VmSafe.AccountAccessKind.Create, "CREATE below v2");
                assertTrue(a.kind != VmSafe.AccountAccessKind.SelfDestruct, "SELFDESTRUCT below v2");
            }
            if (a.accessor == address(v2)) {
                if (a.kind == VmSafe.AccountAccessKind.StaticCall) {
                    assertTrue(
                        a.account == address(fileStore) || a.account == address(directoryStore)
                            || a.account == address(chunkStore) || a.account == address(proj),
                        "v2 static-called an unexpected account"
                    );
                } else if (a.kind == VmSafe.AccountAccessKind.Resume) {
                    // execution resuming in an account after its callee returned
                } else if (
                    a.kind == VmSafe.AccountAccessKind.Extcodesize || a.kind == VmSafe.AccountAccessKind.Extcodecopy
                ) {
                    assertTrue(_isCanonicalRawPointer(a.account), "v2 read code of a non-canonical-raw pointer");
                    if (a.kind == VmSafe.AccountAccessKind.Extcodecopy) ++directCopies;
                } else {
                    revert(string.concat("unexpected access kind from v2: ", vm.toString(uint256(a.kind))));
                }
            }
        }
        emit log_named_uint("accesses recorded", acc.length);
        emit log_named_uint("v2 frames", v2Frames);
        emit log_named_uint("direct copies", directCopies);
        emit log_named_uint("attempted (reverted) hostile writes", attemptedWrites);
        assertGt(directCopies, 0);
    }

    /// @dev Raw chunk pointers are CREATE2 children of the canonical Sstore2Backend with SSTORE2 init code: check by
    ///      code shape + address derivation (salts 0..7) from their code.
    function _isCanonicalRawPointer(address p) internal view returns (bool) {
        bytes memory code = p.code;
        if (code.length < 2 || code[0] != 0x00) return false;
        bytes memory data = slice(code, 1, code.length - 1);
        bytes32 initHash = SSTORE2.initCodeHash(data);
        for (uint256 salt; salt < 8; salt++) {
            if (
                address(
                        uint160(
                            uint256(keccak256(abi.encodePacked(bytes1(0xff), address(raw), bytes32(salt), initHash)))
                        )
                    ) == p
            ) return true;
        }
        return false;
    }

    // ================================================================== hostile org / hook

    function test_hostileProjectsBehaveAlike() public {
        bytes32 victim = writeFile(deterministicBytes(3000, "victim"), "text/html");
        HostileProject proj = new HostileProject();
        for (uint8 m; m <= 5; m++) {
            proj.set(m, victim, address(0));
            bytes[3] memory calls = [
                abi.encodeCall(ContentReader.readProject, (address(proj), 1, 0, "", "", MAX, MAX)),
                abi.encodeCall(ContentReader.readProject, (address(proj), 1, 2, "", "", MAX, MAX)),
                abi.encodeCall(ContentReader.readProject, (address(proj), 1, 0, "t", "", MAX, MAX))
            ];
            for (uint256 k; k < calls.length; k++) {
                (bool ok1, bytes memory r1) = _call(address(v1), calls[k]);
                (bool ok2, bytes memory r2) = _call(address(v2), calls[k]);
                assertEq(ok2, ok1, "hook: success differs");
                assertEq(keccak256(r2), keccak256(r1), "hook: data differs");
            }
        }
        // An org may name anyone's content as its project root (owner-asserted; protocol-level, as in v1).
        proj.set(0, victim, address(0));
        (, bytes memory data) = v2.readProject(address(proj), 1, 0, "", "", MAX, MAX);
        assertEq(data, deterministicBytes(3000, "victim"));
    }

    // ================================================================== impossible pointer mutations (vm.etch)

    /// @dev The canonical pointers' code cannot change on chain (SSTORE2 code starts with STOP, so it can never run
    ///      SELFDESTRUCT; EIP-7702 cannot delegate an account that has code; CREATE2 to an occupied address fails). This
    ///      shows what happens if it did: v2 serves the committed bytes or reverts exactly as v1 does.
    function test_impossiblePointerMutationsBehaveAlike() public {
        bytes memory data = deterministicBytes(2000, "mutate");
        bytes32 cid = writeFile(data, "text/html");
        (,, bytes32 ptr,) = chunkStore.recordOf(fileStore.getChunkId(cid, 0));
        address p = address(uint160(uint256(ptr)));
        bytes memory original = p.code;
        bytes[7] memory codes;
        codes[0] = bytes.concat(hex"00", data);
        codes[0][100] = bytes1(uint8(codes[0][100]) ^ 1); // same length, one byte changed
        codes[1] = bytes.concat(hex"ff", data); // first byte not STOP
        codes[2] = bytes.concat(hex"00", data, hex"00"); // longer
        codes[3] = data; // shorter
        codes[4] = ""; // gone
        codes[5] = bytes.concat(hex"ef0100", bytes20(address(raw))); // EIP-7702 designator shape
        codes[6] = bytes.concat(hex"5b", data); // JUMPDEST + data
        bytes memory call = abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX));
        for (uint256 i; i < codes.length; i++) {
            vm.etch(p, codes[i]);
            (bool ok1, bytes memory r1) = _call(address(v1), call);
            (bool ok2, bytes memory r2) = _call(address(v2), call);
            assertEq(ok2, ok1, string.concat("success differs, mutation ", vm.toString(i)));
            assertEq(r2, r1, string.concat("data differs, mutation ", vm.toString(i)));
            if (ok2) {
                (, bytes memory d) = abi.decode(r2, (string, bytes));
                assertEq(d, data, "served bytes are the committed ones");
            }
        }
        vm.etch(p, original);
    }

    // ================================================================== chunk sharing / front-running

    /// @dev Everything an attacker can do around a victim's raw chunk before the victim writes it: pre-place its SSTORE2
    ///      code through the backend directly, register the very chunk id first, register the same data through a
    ///      hostile backend (different id), and deploy the same SSTORE2 bytes from another deployer. The victim's chunk
    ///      id and record are unchanged and v2 serves it.
    function test_frontRunningAVictimsChunkChangesNothing() public {
        bytes memory data = deterministicBytes(5000, "victim chunk");
        address attacker = address(0xA77AC);
        vm.startPrank(attacker);
        raw.store(data, attacker); // pre-place the code
        bytes32 idA = chunkStore.write(address(raw), data, keccak256(data), uint48(data.length)); // pre-register
        chaos.setReadable(false);
        bytes32 idH = chunkStore.write(address(chaos), data, keccak256(data), uint48(data.length)); // hostile twin
        SSTORE2.write(data); // the same bytes from another deployer
        vm.stopPrank();

        bytes32 idV = rawChunk(data);
        assertEq(idV, idA, "the victim's id is the canonical one");
        assertTrue(idH != idV, "a hostile backend can never occupy it");
        (address b,,,) = chunkStore.recordOf(idV);
        assertEq(b, address(raw));
        uint256[] memory sizes = new uint256[](1);
        sizes[0] = data.length;
        bytes32[] memory ids = new bytes32[](1);
        ids[0] = idV;
        bytes32 cid = createFileFromChunks(ids, sizes, "text/html");
        (, bytes memory got) = v2.readFile(cid, MAX, MAX);
        assertEq(got, data);
    }

    // ================================================================== gas against ContentReader (honest stores)

    /// @dev Random honest files: canonical raw, FastLZ, and a second raw backend (read through ChunkStore by v2 too).
    function testFuzz_gasExcessBoundedHonest(uint256 seed) public {
        Sstore2Backend other = new Sstore2Backend();
        uint256 count = 1 + seed % 12;
        bytes32[] memory ids = new bytes32[](count);
        uint256[] memory sizes = new uint256[](count);
        for (uint256 i; i < count; i++) {
            uint256 r = uint256(keccak256(abi.encode(seed, i)));
            uint256 n = r % 3 == 0 ? 1 + (r >> 8) % 64 : (r % 3 == 1 ? 200 + (r >> 8) % 200 : 400 + (r >> 8) % 4000);
            bytes memory d = deterministicBytes(n, vm.toString(r));
            uint256 kind = (r >> 100) % 3;
            ids[i] = kind == 0
                ? rawChunk(d)
                : (kind == 1 ? flzChunk(d) : chunkStore.write(address(other), d, keccak256(d), uint48(n)));
            sizes[i] = n;
        }
        bytes32 cid = createFileFromChunks(ids, sizes, "text/html");
        uint256 total;
        for (uint256 i; i < count; i++) {
            total += sizes[i];
        }
        bytes memory call = (seed >> 128) % 2 == 0
            ? abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX))
            : abi.encodeCall(ContentReader.readFileRange, (cid, (seed >> 140) % total, 1, MAX, MAX));
        (bool ok1, bytes memory r1) = address(v1).staticcall(call);
        (bool ok2, bytes memory r2) = address(v2).staticcall(call);
        assertTrue(ok1 && ok2);
        assertEq(r2, r1);
        // warm
        uint256 g1 = meter.measure(address(v1), call);
        uint256 g2 = meter.measure(address(v2), call);
        // ContentReaderV2 is not always cheaper (test_aSmallFastLzFileMayCostV2SlightlyMore), so the excess is bounded.
        if (g2 > g1) emit log_named_uint("WARM: v2 costs more by", g2 - g1);
        assertLe(g2, g1 + 2500, "warm: v2 costs more than 2,500 gas over v1");
        // cold storage
        _cool(ids, address(other));
        g1 = meter.measure(address(v1), call);
        _cool(ids, address(other));
        g2 = meter.measure(address(v2), call);
        if (g2 > g1) emit log_named_uint("COLD: v2 costs more by", g2 - g1);
        assertLe(g2, g1 + 2500, "cold: v2 costs more than 2,500 gas over v1");
    }

    function _cool(bytes32[] memory ids, address other) internal {
        for (uint256 i; i < ids.length; i++) {
            (,, bytes32 p,) = chunkStore.recordOf(ids[i]);
            vm.cool(address(uint160(uint256(p))));
        }
        vm.cool(address(chunkStore));
        vm.cool(address(fileStore));
        vm.cool(address(raw));
        vm.cool(address(flz));
        vm.cool(other);
        vm.cool(address(v1));
        vm.cool(address(v2));
    }

    /// @dev ContentReaderV2 asks for each chunk's record to decide whether to copy it directly. In a small file whose
    ///      chunks are tiny and not raw, that question buys nothing, so this honest FastLZ file costs it a little more than
    ///      ContentReader, within the bound the fuzz test above holds.
    function test_aSmallFastLzFileMayCostV2SlightlyMore() public {
        uint256[] memory sizes = new uint256[](3);
        (sizes[0], sizes[1], sizes[2]) = (36, 51, 278);
        bytes32 cid = writeFileSized(deterministicBytes(365, "small flz"), sizes, true, "text/html");
        bytes memory call = abi.encodeCall(ContentReader.readFile, (cid, MAX, MAX));
        (bool ok1,) = address(v1).staticcall(call);
        (bool ok2,) = address(v2).staticcall(call);
        assertTrue(ok1 && ok2);
        uint256 g1 = meter.measure(address(v1), call);
        uint256 g2 = meter.measure(address(v2), call);
        emit log_named_uint("v1 warm", g1);
        emit log_named_uint("v2 warm", g2);
        assertGt(g2, g1, "v2 costs more for this honest FastLZ file");
        assertLe(g2, g1 + 2500, "within the bound");
    }
}
