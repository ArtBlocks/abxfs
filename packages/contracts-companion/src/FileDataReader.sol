// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IChunkStore} from "@abxfs/core/interfaces/IChunkStore.sol";
import {IDirectoryStore} from "@abxfs/core/interfaces/IDirectoryStore.sol";
import {IFileStore} from "@abxfs/core/interfaces/IFileStore.sol";

/// @title FileDataReader
/// @notice A file's stored DATA, for any file-level codec: its chunks joined (`specs/abx-fs.md` §6), returned with the
///         file's MIME type, `codec` and `outputHash`. No state, roles, or ETH.
///
///         `ContentReader` returns a file's CONTENT, so it refuses a file with a codec: that content is
///         `decode(codec, data)`, which the chain neither performs nor can check against `outputHash`. This companion is
///         its data-level counterpart. It never decodes; it hands the stored bytes, labelled, to a caller that decodes
///         them off chain and checks `keccak256(content) == outputHash`, as §6 requires of every reader. The base64
///         views serve on-chain HTML generators that emit gzip data URIs, inflated by a script in the page, which
///         checks nothing: whoever adopts a file for such a page checks `outputHash` first, decoding as the page
///         will (a gzip file of one member with a valid trailer decodes the same in every inflater). Encoding here,
///         in this call's own memory, keeps the raw data out of the caller's frame.
///
///         Integrity matches the store's: every chunk returned hashes to the `dataHash` ChunkStore recorded for it. A
///         chunk held raw in `sstore2Backend` is read straight from its SSTORE2 contract with EXTCODECOPY and hashed
///         here, skipping the FileStore -> ChunkStore -> backend call chain and its copies of every chunk. Every other
///         chunk, and any raw chunk whose code is not exactly its recorded data, is read through `ChunkStore.read`,
///         which applies the store's own check and reverts with the store's own error. With the canonical
///         `Sstore2Backend` as `sstore2Backend` (its `retrieve` returns the code after the leading zero byte), a call
///         returns exactly the bytes `FileStore.readChunk` returns, chunk by chunk, or reverts as it would.
///
///         Whole files and byte ranges: a range lets a caller page a file in calls that each fit its gas budget
///         (a transaction's execution gas is capped at 2^24; an RPC caps `eth_call` at its own limit), and base64
///         ranges aligned to 3 bytes concatenate to the whole file's base64. Reading costs about 3 gas per data byte
///         and base64 about 16 more, so a whole-file base64 read takes about 5M gas for 300 KB of data and about 17M
///         for 900 KB.
///
///         Each read builds its ABI-encoded return value in one buffer, writes the chunks into it where the encoding
///         puts them, and returns that buffer. A whole chunk read straight from SSTORE2 is written once, where it is
///         returned; a chunk a range cuts, or one read through `ChunkStore.read`, is copied into place. A base64 view
///         writes the data a quarter of the way into the space its encoding will fill and encodes forward over it, 24
///         bytes to a word at a time, so the data and its encoding share that space.
/// @dev Limits bound data bytes and chunk reads, not gas, as in `ContentReader`. Callers that must contain failures
///      should also cap call gas. The read functions end in an assembly `return`; they are external and call nothing
///      after it. Built with the legacy code generator, under which putting the free memory pointer back after a
///      temporary read is sound (`IpfsCidResolver` relies on the same).
contract FileDataReader {
    IDirectoryStore public immutable directoryStore;
    IFileStore public immutable fileStore;
    IChunkStore public immutable chunkStore;
    /// @notice The raw SSTORE2 backend whose chunks are read directly. A chunk in any other backend takes the
    ///         `ChunkStore.read` path, so a wrong address here costs gas, never correctness.
    address public immutable sstore2Backend;

    error StoreMismatch();
    error RootNotFound(bytes32 cid);
    error NotDirectory(bytes32 cid);
    error IsDirectory(bytes32 cid);
    error ByteLimitExceeded(uint256 bytesRequired, uint256 maxBytes);
    error ChunkLimitExceeded(uint256 chunksRequired, uint256 maxChunks);
    error InvalidFileLength();
    error RangeOutOfBounds(uint256 start, uint256 length, uint256 size);
    error UnalignedBase64Range(uint256 start, uint256 length);

    /// @dev What one read returns and the chunks it reads: `ids` in file order, `skip` bytes into the first, `length`
    ///      bytes returned, and `readBytes`, the full size of the chunks read (each is read whole, to check its hash).
    struct Span {
        bytes32[] ids;
        uint256 skip;
        uint256 length;
        uint256 readBytes;
    }

    constructor(address directoryStore_, address fileStore_, address sstore2Backend_) {
        directoryStore = IDirectoryStore(directoryStore_);
        fileStore = IFileStore(fileStore_);
        if (address(directoryStore.fileStore()) != fileStore_) revert StoreMismatch();
        chunkStore = fileStore.chunkStore();
        sstore2Backend = sstore2Backend_;
    }

    /// @notice Resolve an exact path. An empty path preserves a file or directory root.
    /// @dev Uses DirectoryStore's path rules (no leading/trailing slash or empty segments; 32 segments maximum).
    ///      The same rules as `ContentReader.resolve`.
    function resolve(bytes32 root, string memory path) public view returns (bytes32 cid, bool isDirectory) {
        isDirectory = directoryStore.directoryExists(root);
        if (!isDirectory && !fileStore.fileExists(root)) revert RootNotFound(root);
        if (bytes(path).length == 0) return (root, isDirectory);
        if (!isDirectory) revert NotDirectory(root);
        return directoryStore.resolvePath(root, path);
    }

    /// @notice A whole file's data, refusing its recorded byte/chunk totals before allocating it.
    /// @return mimeType The file's MIME type (of its content, not of the encoded data).
    /// @return codec The file-level codec token, zero for none; when set, `data` is the encoded form.
    /// @return outputHash `keccak256(content)` for a file with a codec, zero otherwise.
    /// @return data The chunks' data joined: the content itself when `codec` is zero.
    function readFileData(bytes32 cid, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes32 codec, bytes32 outputHash, bytes memory data)
    {
        _readWhole(cid, maxBytes, maxChunks, false);
    }

    /// @notice A path's file data, using index.html when the exact path resolves to a directory (as
    ///         `ContentReader.readPath` does).
    function readPathData(bytes32 root, string memory path, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes32 codec, bytes32 outputHash, bytes memory data)
    {
        _readWhole(_fileAt(root, path), maxBytes, maxChunks, false);
    }

    /// @notice `readFileData` with the data base64-encoded (RFC 4648, padded), ready for a data URI. `maxBytes` bounds
    ///         the data before encoding.
    function readFileDataBase64(bytes32 cid, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes32 codec, bytes32 outputHash, string memory base64)
    {
        _readWhole(cid, maxBytes, maxChunks, true);
    }

    /// @notice `readPathData` with the data base64-encoded (RFC 4648, padded).
    function readPathDataBase64(bytes32 root, string memory path, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes32 codec, bytes32 outputHash, string memory base64)
    {
        _readWhole(_fileAt(root, path), maxBytes, maxChunks, true);
    }

    /// @notice `[start, start + length)` of a file's data, for any codec. Bounds are strict; a zero length is valid
    ///         anywhere in bounds, the end of the file included. With a codec the range is of the encoded data: ranges of one file joined in order
    ///         are its data, which a caller decodes whole. Ranges let a file be read in calls that each fit a gas
    ///         budget (a transaction's execution gas is capped at 2^24; an RPC caps `eth_call` at its own limit).
    /// @dev `maxBytes` and `maxChunks` cover every chunk the range touches, read in full because each is checked
    ///      against its recorded hash, as `ContentReader.readFileRange` counts them. `FileStore.locateByte` finds both
    ///      ends without reading the chunks before them.
    function readFileDataRange(bytes32 cid, uint256 start, uint256 length, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes32 codec, bytes32 outputHash, bytes memory data)
    {
        _readRange(cid, start, length, maxBytes, maxChunks, false);
    }

    /// @notice Base64 (RFC 4648) of `[start, start + length)` of a file's data: exactly the matching slice of
    ///         `readFileDataBase64`'s result, so consecutive ranges concatenate to the whole file's base64. `start` must
    ///         be a multiple of 3, and so must `length` unless the range ends at the end of the file
    ///         (`UnalignedBase64Range`); padding appears only there. A zero length is valid anywhere in bounds.
    function readFileDataRangeBase64(bytes32 cid, uint256 start, uint256 length, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes32 codec, bytes32 outputHash, string memory base64)
    {
        _readRange(cid, start, length, maxBytes, maxChunks, true);
    }

    function _fileAt(bytes32 root, string memory path) private view returns (bytes32 cid) {
        bool isDirectory;
        (cid, isDirectory) = resolve(root, path);
        if (isDirectory) (cid, isDirectory) = directoryStore.lookup(cid, "index.html");
        if (isDirectory) revert IsDirectory(cid);
    }

    /// @dev The whole file, refused on its recorded byte and chunk totals before anything is read.
    function _readWhole(bytes32 cid, uint256 maxBytes, uint256 maxChunks, bool base64) private view {
        IFileStore.FileInfo memory info = fileStore.getFileInfo(cid);
        if (info.size > maxBytes) revert ByteLimitExceeded(info.size, maxBytes);
        if (info.chunkCount > maxChunks) revert ChunkLimitExceeded(info.chunkCount, maxChunks);
        _respond(info, Span(fileStore.getChunkIds(cid, 0, info.chunkCount), 0, info.size, info.size), base64);
    }

    function _readRange(bytes32 cid, uint256 start, uint256 length, uint256 maxBytes, uint256 maxChunks, bool base64)
        private
        view
    {
        IFileStore.FileInfo memory info = fileStore.getFileInfo(cid);
        if (start > info.size || length > info.size - start) revert RangeOutOfBounds(start, length, info.size);
        if (base64 && length != 0 && (start % 3 != 0 || (length % 3 != 0 && start + length != info.size))) {
            revert UnalignedBase64Range(start, length);
        }
        Span memory span;
        if (length != 0) span = _span(cid, info.chunkCount, start, length, maxBytes, maxChunks);
        _respond(info, span, base64);
    }

    /// @dev The chunks `[start, start + length)` touches. The returned length is bounded first, even if a
    ///      noncanonical store reports inconsistent ends; then the chunks read in full.
    function _span(bytes32 cid, uint256 chunkCount, uint256 start, uint256 length, uint256 maxBytes, uint256 maxChunks)
        private
        view
        returns (Span memory span)
    {
        if (length > maxBytes) revert ByteLimitExceeded(length, maxBytes);
        uint256 first;
        uint256 firstStart;
        uint256 last;
        uint256 lastEnd;
        (first, firstStart,) = _locate(cid, start);
        (last,, lastEnd) = _locate(cid, start + length - 1);
        if (last < first || last >= chunkCount) revert InvalidFileLength();
        span.skip = start - firstStart;
        span.length = length;
        span.readBytes = lastEnd - firstStart;
        if (span.readBytes > maxBytes) revert ByteLimitExceeded(span.readBytes, maxBytes);
        if (last - first + 1 > maxChunks) revert ChunkLimitExceeded(last - first + 1, maxChunks);
        span.ids = fileStore.getChunkIds(cid, first, last + 1);
    }

    /// @dev The chunk holding byte `offset`: its index and the file offsets where it starts and ends, which must
    ///      bracket `offset`.
    function _locate(bytes32 cid, uint256 offset) private view returns (uint256 index, uint256 start, uint256 end) {
        uint256 size;
        (index, start,, size) = fileStore.locateByte(cid, offset);
        end = start + size;
        if (start > offset || end <= offset) revert InvalidFileLength();
    }

    /// @dev RETURNS from the current call `abi.encode(mimeType, codec, outputHash, out)`, where `out` is the span's
    ///      data or, when `base64`, its padded base64. The encoding is canonical (head, MIME tail, `out` tail), built in
    ///      one buffer (`_allocate`), and the data is written where the encoding needs it.
    function _respond(IFileStore.FileInfo memory info, Span memory span, bool base64) private view {
        (uint256 buf, uint256 out, uint256 at, uint256 outLength) = _allocate(info, span.length, base64);
        _readChunks(span, at);
        if (base64) _encodeBase64(at, span.length, out);
        assembly ("memory-safe") {
            return(buf, sub(add(out, and(add(outLength, 0x1f), not(0x1f))), buf))
        }
    }

    /// @dev Allocates and fills in the return buffer for `size` data bytes, except for `out`'s bytes:
    ///
    ///          buf: [0x80][codec][outputHash][offset of out] [mime length][mime, padded] [out length][out, padded]
    ///
    ///      The data goes at `at`: where it is returned (`at == out`), or, for base64, `groups + 64` bytes into `out`'s
    ///      space, where encoding forward over it never overwrites a byte not yet read (see `_encodeBase64`). The
    ///      allocation ends one word past `out`'s padded end and past the word after the data, both of which are
    ///      written whole.
    function _allocate(IFileStore.FileInfo memory info, uint256 size, bool base64)
        internal
        pure
        returns (uint256 buf, uint256 out, uint256 at, uint256 outLength)
    {
        uint256 groups = (size + 2) / 3;
        outLength = base64 ? groups << 2 : size;
        bytes memory mime = bytes(info.mimeType);
        bytes32 codec = info.codec;
        bytes32 outputHash = info.outputHash;
        assembly ("memory-safe") {
            buf := mload(0x40)
            let mimeLength := mload(mime)
            let mimePadded := and(add(mimeLength, 0x1f), not(0x1f))
            let outLengthAt := add(add(buf, 0xa0), mimePadded)
            out := add(outLengthAt, 0x20)
            at := out
            if base64 { at := add(out, add(groups, 0x40)) }
            let end := add(add(out, and(add(outLength, 0x1f), not(0x1f))), 0x20)
            let dataEnd := add(add(at, size), 0x20)
            if gt(dataEnd, end) { end := dataEnd }
            mstore(0x40, end)

            mstore(buf, 0x80)
            mstore(add(buf, 0x20), codec)
            mstore(add(buf, 0x40), outputHash)
            mstore(add(buf, 0x60), sub(outLengthAt, buf))
            mstore(add(buf, 0x80), mimeLength)
            // Zero the MIME tail's last word before copying, so its padding is clean.
            if mimePadded { mstore(add(add(buf, 0x80), mimePadded), 0) }
            mcopy(add(buf, 0xa0), add(mime, 0x20), mimeLength)
            mstore(outLengthAt, outLength)
        }
    }

    /// @dev Writes the span's data to memory at `at`, then zeroes the word after it (the data's padding, or the zeros
    ///      the last base64 step reads past its end). Sizes come from the chunk records, which FileStore bound to the
    ///      file's leaves at creation; they must add up to the span's `readBytes`. Memory a chunk needed is released
    ///      once its bytes are in place.
    function _readChunks(Span memory span, uint256 at) private view {
        uint256 copied;
        uint256 read;
        uint256 skip = span.skip;
        uint256 free;
        assembly ("memory-safe") {
            free := mload(0x40)
        }
        for (uint256 i; i < span.ids.length; ++i) {
            (uint256 chunkSize, uint256 take) = _place(span.ids[i], at + copied, skip, span.length - copied);
            if (chunkSize > span.readBytes - read) revert InvalidFileLength();
            assembly ("memory-safe") {
                mstore(0x40, free)
            }
            copied += take;
            read += chunkSize;
            skip = 0;
        }
        if (copied != span.length || read != span.readBytes) revert InvalidFileLength();
        assembly ("memory-safe") {
            mstore(add(at, copied), 0)
        }
    }

    /// @dev Writes the part of chunk `id` after its first `skip` bytes, at most `room` bytes of it, to `to`. A chunk
    ///      that fits whole is read in place; a chunk the span cuts is read whole into temporary memory and checked
    ///      there, and its part copied.
    function _place(bytes32 id, uint256 to, uint256 skip, uint256 room)
        private
        view
        returns (uint256 chunkSize, uint256 take)
    {
        (address backend, uint48 size, bytes32 pointer, bytes32 dataHash) = chunkStore.recordOf(id);
        chunkSize = size;
        if (chunkSize <= skip) revert InvalidFileLength();
        take = chunkSize - skip;
        if (take > room) take = room;
        uint256 dst = to;
        if (take != chunkSize) {
            assembly ("memory-safe") {
                dst := mload(0x40)
                mstore(0x40, add(dst, and(add(chunkSize, 0x1f), not(0x1f))))
            }
        }
        uint256 src = dst;
        if (backend != sstore2Backend || !_copyRaw(dst, pointer, chunkSize, dataHash)) {
            bytes memory chunk = chunkStore.read(id);
            if (chunk.length != chunkSize) revert InvalidFileLength();
            assembly ("memory-safe") {
                src := add(chunk, 0x20)
            }
        }
        assembly ("memory-safe") {
            if iszero(eq(add(src, skip), to)) { mcopy(to, add(src, skip), take) }
        }
    }

    /// @dev Copy a raw SSTORE2 chunk (`0x00 ‖ data` as contract code) to memory at `dst` and check it against
    ///      `dataHash`. False when the pointer is not an address whose code is exactly that long, or when the copied
    ///      bytes do not hash to the record; the caller then reads through ChunkStore, which overwrites the same region
    ///      or reverts.
    function _copyRaw(uint256 dst, bytes32 pointer, uint256 size, bytes32 dataHash) private view returns (bool) {
        if (uint256(pointer) >> 160 != 0) return false;
        address p = address(uint160(uint256(pointer)));
        if (p.code.length != size + 1) return false;
        bytes32 h;
        assembly ("memory-safe") {
            extcodecopy(p, dst, 1, size)
            h := keccak256(dst, size)
        }
        return h == dataHash;
    }

    /// @dev Base64-encodes (RFC 4648, padded) the `size` bytes at `src` to `dst`, front to back, and zeroes the word
    ///      after the encoding. Each step turns 24 bytes into 32 characters in one word, by arithmetic, with no table:
    ///
    ///      1. Spread. The 24 bytes are 32 six-bit values `v`, the first in the high bits. Five steps move value `j` to
    ///         the low six bits of byte `j`: the high 16 values up 32 bits, then in each 128-bit lane the high 8 up 16,
    ///         then 4 up 8, 2 up 4 and 1 up 2. A step moves the bits under a mask `m` up `d` places by adding
    ///         `(x & m) * (2^d - 1)`, which is `x - (x & m) + ((x & m) << d)`; the bits it moves land on zeros and stay
    ///         below bit 256.
    ///      2. Map. Byte `j` becomes `v + 65 + 6[v >= 26] - 75[v >= 52] - 15[v >= 62] + 3[v >= 63]`: `A`-`Z`, `a`-`z`,
    ///         `0`-`9`, `+`, `/`. `[v >= t]` is bit 7 of `v + 128 - t`, which is at most 165, so those additions carry
    ///         nothing between bytes; for `v >= 62`, `[v >= 63]` is bit 0 of `v`. The sum's bytes are each a character
    ///         (43 to 122), so the word holds exactly those bytes, whatever the order of its terms.
    ///
    ///      In place: `src` lies `groups + 64` bytes past `dst`, where `groups = ceil(size / 3)`. Step `k` loads the
    ///      word at `src + 24k`, keeps its first 24 bytes, and writes the 32 bytes at `dst + 32k`. The writes before it
    ///      end at `dst + 32k`, which is at most `src + 24k` because `8k < size / 3 <= groups` for every step
    ///      `k < ceil(size / 24)`. So no write reaches a byte before it is read, and the word after the data is still
    ///      zero (`_readChunks` zeroes it) when the last step reads it as the bits past the data's end. The last step's
    ///      zeros encode as at most 31 characters past the encoding's end; the padding, then the zeroed word after the
    ///      encoding, overwrite them.
    function _encodeBase64(uint256 src, uint256 size, uint256 dst) internal pure {
        assembly ("memory-safe") {
            if size {
                let end := add(dst, shl(2, div(add(size, 2), 3)))
                let ptr := dst
                let data := src
                for {} 1 {} {
                    let x := shr(64, mload(data))
                    // Spread.
                    x := add(
                        x,
                        mul(and(x, 0x0000000000000000ffffffffffffffffffffffff000000000000000000000000), 0xffffffff)
                    )
                    x := add(x, mul(and(x, 0x00000000ffffffffffff00000000000000000000ffffffffffff000000000000), 0xffff))
                    x := add(x, mul(and(x, 0x0000ffffff0000000000ffffff0000000000ffffff0000000000ffffff000000), 0xff))
                    x := add(x, mul(and(x, 0x00fff00000fff00000fff00000fff00000fff00000fff00000fff00000fff000), 0xf))
                    x := add(x, mul(and(x, 0x0fc00fc00fc00fc00fc00fc00fc00fc00fc00fc00fc00fc00fc00fc00fc00fc0), 0x3))
                    // Map. `[v >= 26]`, `[v >= 52]` and `[v >= 62]` in bit 0 of each byte; `[v >= 63]` is `ge62 & v`.
                    let ge26 :=
                        shr(
                            7,
                            and(
                                add(x, 0x6666666666666666666666666666666666666666666666666666666666666666),
                                0x8080808080808080808080808080808080808080808080808080808080808080
                            )
                        )
                    let ge52 :=
                        shr(
                            7,
                            and(
                                add(x, 0x4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c4c),
                                0x8080808080808080808080808080808080808080808080808080808080808080
                            )
                        )
                    let ge62 :=
                        shr(
                            7,
                            and(
                                add(x, 0x4242424242424242424242424242424242424242424242424242424242424242),
                                0x8080808080808080808080808080808080808080808080808080808080808080
                            )
                        )
                    mstore(
                        ptr,
                        sub(
                            add(
                                x,
                                add(
                                    0x4141414141414141414141414141414141414141414141414141414141414141,
                                    add(mul(ge26, 6), mul(and(ge62, x), 3))
                                )
                            ),
                            add(mul(ge52, 75), mul(ge62, 15))
                        )
                    )
                    ptr := add(ptr, 0x20)
                    if iszero(lt(ptr, end)) { break }
                    data := add(data, 24)
                }
                // `o = [0, 2, 1][size % 3]` padding characters at the encoding's end; then the word after it is zeroed,
                // which clears the last step's extra characters and pads the encoding to a whole word.
                let o := div(2, mod(size, 3))
                mstore(sub(end, o), shl(240, 0x3d3d))
                mstore(end, 0)
            }
        }
    }
}
