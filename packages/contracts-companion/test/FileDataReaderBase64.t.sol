// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {BaseCompanionTest} from "./Base.t.sol";
import {FileDataReader} from "../src/FileDataReader.sol";
import {IFileStore} from "@abxfs/core/interfaces/IFileStore.sol";
import {Base64} from "solady/utils/Base64.sol";

/// @dev Runs the reader's own `_encodeBase64` in the buffer the reader's own `_allocate` lays out for a base64 read:
///      the data `groups + 64` bytes into the space its encoding fills, and the word after the data zero. Everything
///      else from the encoding's start to four words past the allocation starts as junk (all ones), so a read of any
///      byte but the data and its zero word, or a write outside the encoding's words, shows.
contract Base64Harness is FileDataReader {
    constructor(address directoryStore_, address fileStore_) FileDataReader(directoryStore_, fileStore_, address(0)) {}

    /// @return encoded The encoding, where the reader returns it.
    /// @return clean Whether the encoder left everything else alone: scratch space, the free memory pointer, the zero
    ///         slot, the length word before the encoding, and the four words past the allocation. Also whether it
    ///         zeroed the word after a nonempty encoding (the ABI padding the reader returns).
    function encodeInPlace(bytes memory data) external pure returns (bytes memory encoded, bool clean) {
        IFileStore.FileInfo memory info;
        uint256 size = data.length;
        (, uint256 out, uint256 at, uint256 outLength) = _allocate(info, size, true);
        uint256 end;
        assembly ("memory-safe") {
            end := mload(0x40)
            for { let p := out } lt(p, add(end, 0x80)) { p := add(p, 0x20) } { mstore(p, not(0)) }
            mcopy(at, add(data, 0x20), size)
            mstore(add(at, size), 0)
            mstore(0x00, 0x5c5c5c5c)
            mstore(0x20, 0xa5a5a5a5)
        }
        _encodeBase64(at, size, out);
        assembly ("memory-safe") {
            clean := and(eq(mload(0x00), 0x5c5c5c5c), eq(mload(0x20), 0xa5a5a5a5))
            clean := and(clean, and(eq(mload(0x40), end), iszero(mload(0x60))))
            clean := and(clean, eq(mload(sub(out, 0x20)), outLength))
            if size { clean := and(clean, iszero(mload(add(out, outLength)))) }
            for { let p := end } lt(p, add(end, 0x80)) { p := add(p, 0x20) } {
                clean := and(clean, eq(mload(p), not(0)))
            }
            encoded := sub(out, 0x20)
        }
    }

    /// @dev Gas of `_encodeBase64` alone, in the reader's buffer, and of Solady's `Base64.encode` on the same bytes.
    function gasOf(bytes memory data) external view returns (uint256 ours, uint256 solady) {
        IFileStore.FileInfo memory info;
        uint256 size = data.length;
        (, uint256 out, uint256 at,) = _allocate(info, size, true);
        assembly ("memory-safe") {
            mcopy(at, add(data, 0x20), size)
            mstore(add(at, size), 0)
            mstore(sub(mload(0x40), 0x20), 0) // touch the allocation's last word, so the count pays no expansion
        }
        uint256 g = gasleft();
        _encodeBase64(at, size, out);
        ours = g - gasleft();
        g = gasleft();
        Base64.encode(data);
        solady = g - gasleft();
    }
}

/// `FileDataReader`'s base64 encoder against Solady's `Base64.encode`, on its own and in place. It encodes 24 bytes per
/// step by word arithmetic (a five-step bit spread, then a per-byte map with no table), so these cover each part
/// exhaustively: every six-bit value at every position of a step (the map, from every byte of the word), every single
/// set bit (the spread, which only moves bits), and every length to 1,000 (the last step and the padding).
contract FileDataReaderBase64Test is BaseCompanionTest {
    Base64Harness internal harness;

    function setUp() public override {
        super.setUp();
        harness = new Base64Harness(address(directoryStore), address(fileStore));
    }

    function check(bytes memory data) internal view {
        (bytes memory encoded, bool clean) = harness.encodeInPlace(data);
        assertTrue(clean, "memory outside the encoding changed");
        assertEq(string(encoded), Base64.encode(data), "differs from Solady's Base64.encode");
    }

    /// @dev The 24 bytes whose 32 six-bit values are all `background` but value `j`, which is `v` (`j == 32`: none).
    function step(uint256 v, uint256 j, uint256 background) internal pure returns (bytes memory) {
        uint256 bits;
        for (uint256 k; k < 32; k++) {
            bits = (bits << 6) | (k == j ? v : background);
        }
        return abi.encodePacked(uint192(bits));
    }

    /// Every character from every byte of a step's word: value `v` at position `j` over a background of zeros and of
    /// ones, and in every position at once.
    function test_everyValueAtEveryPosition() public view {
        for (uint256 v; v < 64; v++) {
            check(step(0, 32, v));
            for (uint256 j; j < 32; j++) {
                check(step(v, j, 0));
                check(step(v, j, 63));
            }
        }
    }

    /// Each of a step's 192 bits alone, as the only step and as the second of three (the third partial).
    function test_everySingleBit() public view {
        for (uint256 i; i < 192; i++) {
            check(abi.encodePacked(uint192(1 << i)));
            check(abi.encodePacked(bytes24(0), uint192(1 << i), bytes2(0)));
            check(abi.encodePacked(bytes24(~uint192(0)), ~uint192(1 << i), bytes1(0xff)));
        }
    }

    /// Every length from 0 to 1,000: every remainder modulo 3 (the padding) and 24 (how much of the last step is data),
    /// over up to 42 steps, with the in-place margin smallest for the shortest.
    function test_everyLengthTo1000() public view {
        bytes memory all = deterministicBytes(1000, "every length");
        for (uint256 n; n <= 1000; n++) {
            check(slice(all, 0, n));
        }
        bytes memory ones = new bytes(1000);
        for (uint256 n; n < 1000; n++) {
            ones[n] = 0xff;
        }
        for (uint256 n; n <= 100; n++) {
            check(slice(ones, 0, n));
        }
    }

    function testFuzz_matchesSolady(bytes memory data) public view {
        check(data);
    }

    function testFuzz_longInputs(uint256 seed, uint256 length) public view {
        length = bound(length, 0, 40_000);
        bytes memory data = new bytes(length);
        for (uint256 i; i < length; i += 32) {
            bytes32 w = keccak256(abi.encode(seed, i));
            assembly ("memory-safe") {
                mstore(add(add(data, 0x20), i), w)
            }
        }
        assembly ("memory-safe") {
            mstore(add(add(data, 0x20), length), 0)
        }
        check(data);
    }

    /// The encoder against Solady's loop on 30,000 bytes. It was about 155 gas per 3 bytes; this holds it to a third.
    function test_encoderGas() public {
        bytes memory data = deterministicBytes(30_000, "gas");
        (uint256 ours, uint256 solady) = harness.gasOf(data);
        emit log_named_uint("FileDataReader._encodeBase64, 30,000 bytes", ours);
        emit log_named_uint("Solady Base64.encode, 30,000 bytes", solady);
        assertLt(ours * 3, solady, "at most a third of Solady's");
        assertLt(ours, data.length * 16, "under 16 gas per byte");
    }
}
