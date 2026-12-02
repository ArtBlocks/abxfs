// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IChunkStore} from "@abxfs/core/interfaces/IChunkStore.sol";
import {IDirectoryStore} from "@abxfs/core/interfaces/IDirectoryStore.sol";
import {IFileStore} from "@abxfs/core/interfaces/IFileStore.sol";
import {IContentReaderHook, IContentReaderOrg} from "./ContentReader.sol";

/// @title ContentReaderV2
/// @notice `ContentReader` for a fraction of the gas: the same external interface, and the same return value or the
///         same revert data for every call, over the same stores. Native, EVM-readable ABX FS content; FastLZ storage is
///         inflated by its backend; file-level off-chain codecs are refused. No state, roles, or ETH. `ContentReader`
///         stays deployed and keeps working; this is the reader to use.
///
///         Only the way a chunk is read differs. `ContentReader` reads each chunk through `FileStore.readChunk`: three
///         nested calls (FileStore, ChunkStore, backend) that each copy the chunk, then three more copies of its own,
///         in memory it never releases. This reader takes the chunk ids in one call (`FileStore.getChunkIds`) and each
///         chunk's record from `ChunkStore.recordOf`. A chunk held raw in `sstore2Backend` is copied straight from its
///         SSTORE2 contract (code `0x00 ‖ data`) with EXTCODECOPY, to where it is returned, and hashed against the
///         record's `dataHash`. Every other chunk (FastLZ, any other backend), any raw chunk whose code is not exactly
///         its recorded data, and any chunk read when fewer than 256 bytes remain to be read (where looking up its
///         record would cost more than it saves), is read through `ChunkStore.read`, which applies the store's own
///         checks and reverts with the store's own errors, as `FileStore.readChunk` does. The return value is built in
///         one buffer, in its ABI encoding, and each chunk's temporary memory is released once its bytes are in place.
///
///         Why the results are the same. With the canonical stores, and the canonical `Sstore2Backend` as
///         `sstore2Backend`, a chunk copied directly is exactly what `FileStore.readChunk` returns: that backend's
///         `retrieve` returns its pointer's code after the leading zero byte, `ChunkStore` checked those bytes against
///         the record when it recorded the chunk, and SSTORE2 code, led by a STOP byte, never changes. Chunk ids and
///         records come from the same stores `FileStore.readChunk` reads them from. Every check `ContentReader` makes
///         is made here, in the same order, on the same values, with the same error: a chunk whose recorded size fails
///         a check is read through `ChunkStore.read` first, so a store error still comes before `InvalidFileLength`.
///         Only gas differs: a call that runs out of gas in `ContentReader` may complete here, and a backend whose
///         answer depends on the gas it is given is given a different amount.
/// @dev Limits bound decoded bytes and chunk reads, not gas, as in `ContentReader`: arbitrary storage backends may spend
///      gas while retrieving a chunk, so callers that must contain failures should also cap call gas. The read functions
///      end in an assembly `return`; they are external and call nothing after it. Built with the legacy code generator,
///      under which putting the free memory pointer back after a temporary read is sound (`FileDataReader` and
///      `IpfsCidResolver` rely on the same).
contract ContentReaderV2 {
    IDirectoryStore public immutable directoryStore;
    IFileStore public immutable fileStore;
    /// @dev `fileStore.chunkStore()`. Neither it nor `_sstore2Backend` has a getter, so the external interface is
    ///      exactly `ContentReader`'s; both are in the runtime code, and the backend is a constructor argument.
    IChunkStore internal immutable _chunkStore;
    /// @dev The raw SSTORE2 backend whose chunks are copied directly; a chunk in any other backend is read through
    ///      `ChunkStore.read`. Over another address a copied chunk is still checked against its record, so the bytes are
    ///      still the recorded ones, but whether that backend's own `retrieve` would serve them is never asked: the
    ///      equivalence with `ContentReader` needs the canonical `Sstore2Backend` here, which the deploy script pins.
    address internal immutable _sstore2Backend;
    /// @dev A chunk is copied directly only while at least this many bytes remain to be read. Below it, reading the
    ///      chunk through `ChunkStore.read` costs less than looking up its record first, whatever its backend.
    uint256 internal constant _DIRECT_MIN_BYTES = 256;

    /// @dev `ContentReader`'s range, and the ids `locateByte` gives for its two end chunks.
    struct Range {
        uint256 first;
        uint256 last;
        uint256 skip;
        uint256 readBytes;
        bytes32 firstId;
        bytes32 lastId;
    }

    error StoreMismatch();
    error RootNotFound(bytes32 cid);
    error NotDirectory(bytes32 cid);
    error IsDirectory(bytes32 cid);
    error CodecNotSupported(bytes32 codec);
    error ByteLimitExceeded(uint256 bytesRequired, uint256 maxBytes);
    error ChunkLimitExceeded(uint256 chunksRequired, uint256 maxChunks);
    error InvalidFileLength();
    error RangeOutOfBounds(uint256 start, uint256 length, uint256 size);
    error InvalidProjectSelector();
    error ConfigureHookNotFound();

    constructor(address directoryStore_, address fileStore_, address sstore2Backend_) {
        directoryStore = IDirectoryStore(directoryStore_);
        fileStore = IFileStore(fileStore_);
        if (address(directoryStore.fileStore()) != fileStore_) revert StoreMismatch();
        _chunkStore = fileStore.chunkStore();
        _sstore2Backend = sstore2Backend_;
    }

    /// @notice Resolve an exact path. An empty path preserves a file or directory root.
    /// @dev Uses DirectoryStore's path rules (no leading/trailing slash or empty segments; 32 segments maximum).
    function resolve(bytes32 root, string memory path) public view returns (bytes32 cid, bool isDirectory) {
        isDirectory = directoryStore.directoryExists(root);
        if (!isDirectory && !fileStore.fileExists(root)) revert RootNotFound(root);
        if (bytes(path).length == 0) return (root, isDirectory);
        if (!isDirectory) revert NotDirectory(root);
        return directoryStore.resolvePath(root, path);
    }

    /// @notice Read a whole file, refusing its recorded byte/chunk totals before allocating content.
    function readFile(bytes32 cid, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes memory data)
    {
        _readFile(cid, maxBytes, maxChunks);
    }

    /// @notice Read a path, using index.html when the exact path resolves to a directory.
    function readPath(bytes32 root, string memory path, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes memory data)
    {
        _readFile(_fileAt(root, path), maxBytes, maxChunks);
    }

    /// @notice Read [start, start + length). Bounds are strict; a zero length at EOF is valid.
    /// @dev maxBytes covers the FULL decoded sizes of all touched chunks, including bytes outside the
    ///      returned range. locateByte finds both endpoints without reading or scanning preceding chunks.
    function readFileRange(bytes32 cid, uint256 start, uint256 length, uint256 maxBytes, uint256 maxChunks)
        external
        view
        returns (string memory mimeType, bytes memory data)
    {
        IFileStore.FileInfo memory info = fileStore.getFileInfo(cid);
        _codec(info.codec);
        if (start > info.size || length > info.size - start) revert RangeOutOfBounds(start, length, info.size);
        if (length == 0) return (info.mimeType, new bytes(0));
        // The output itself is bounded even if a noncanonical store reports inconsistent endpoints.
        _limits(length, 0, maxBytes, maxChunks);
        Range memory r = _rangeBounds(cid, start, length);
        if (r.last >= info.chunkCount || r.readBytes < length) revert InvalidFileLength();
        _limits(r.readBytes, r.last - r.first + 1, maxBytes, maxChunks);
        bytes32[] memory ids;
        if (r.last - r.first < 2) {
            // One or two chunks: the ends are all of them, and `locateByte` named both.
            ids = new bytes32[](r.last - r.first + 1);
            ids[0] = r.firstId;
            if (r.last != r.first) ids[1] = r.lastId;
        } else {
            ids = fileStore.getChunkIds(cid, r.first, r.last + 1);
        }
        _respond(info.mimeType, ids, r.skip, length, r.readBytes);
    }

    /// @notice Resolve an org project through that org's own configure hook, including older orgs.
    /// @dev version=0 and an empty tag selects latest; otherwise use either a 1-based version or tag.
    ///      This is a content convenience, not an attestation that an arbitrary org is factory-registered.
    function projectRoot(address org, uint256 tokenId, uint256 version, string memory tag)
        public
        view
        returns (bytes32 cid)
    {
        if (version != 0 && bytes(tag).length != 0) revert InvalidProjectSelector();
        (address configure,,) = IContentReaderOrg(org).paramHooks();
        if (configure == address(0)) revert ConfigureHookNotFound();
        IContentReaderHook hook = IContentReaderHook(configure);
        if (version != 0) return hook.versionAt(org, tokenId, version).cid;
        if (bytes(tag).length != 0) (, cid) = hook.getTag(org, tokenId, tag);
        else (, cid) = hook.latestVersion(org, tokenId);
    }

    function readProject(
        address org,
        uint256 tokenId,
        uint256 version,
        string memory tag,
        string memory path,
        uint256 maxBytes,
        uint256 maxChunks
    ) external view returns (string memory mimeType, bytes memory data) {
        _readFile(_fileAt(projectRoot(org, tokenId, version, tag), path), maxBytes, maxChunks);
    }

    /// @dev `readPath`'s file: the exact path, or a directory's index.html.
    function _fileAt(bytes32 root, string memory path) private view returns (bytes32 cid) {
        bool isDirectory;
        (cid, isDirectory) = resolve(root, path);
        if (isDirectory) (cid, isDirectory) = directoryStore.lookup(cid, "index.html");
        if (isDirectory) revert IsDirectory(cid);
    }

    /// @dev RETURNS `readFile(cid, maxBytes, maxChunks)` from the current call.
    function _readFile(bytes32 cid, uint256 maxBytes, uint256 maxChunks) private view {
        IFileStore.FileInfo memory info = fileStore.getFileInfo(cid);
        _codec(info.codec);
        _limits(info.size, info.chunkCount, maxBytes, maxChunks);
        bytes32[] memory ids;
        if (info.chunkCount == 1) {
            ids = new bytes32[](1);
            ids[0] = fileStore.getChunkId(cid, 0);
        } else if (info.chunkCount != 0) {
            ids = fileStore.getChunkIds(cid, 0, info.chunkCount);
        }
        _respond(info.mimeType, ids, 0, info.size, info.size);
    }

    function _rangeBounds(bytes32 cid, uint256 start, uint256 length) private view returns (Range memory r) {
        uint256 firstStart;
        uint256 lastStart;
        uint256 lastSize;
        (r.first, firstStart, r.firstId,) = fileStore.locateByte(cid, start);
        (r.last, lastStart, r.lastId, lastSize) = fileStore.locateByte(cid, start + length - 1);
        if (r.last < r.first || firstStart > start || lastStart > start + length - 1) revert InvalidFileLength();
        r.skip = start - firstStart;
        r.readBytes = lastStart + lastSize - firstStart;
    }

    /// @dev RETURNS `abi.encode(mime, data)` from the current call, where `data` is `length` bytes of the chunks `ids`,
    ///      starting `skip` bytes into the first; the chunks' sizes must add up to `readBytes`.
    function _respond(string memory mime, bytes32[] memory ids, uint256 skip, uint256 length, uint256 readBytes)
        private
        view
    {
        (uint256 buf, uint256 out) = _allocate(mime, length);
        _readChunks(ids, out, skip, length, readBytes);
        assembly ("memory-safe") {
            return(buf, sub(add(out, and(add(length, 0x1f), not(0x1f))), buf))
        }
    }

    /// @dev Allocates and fills in the return buffer for `length` data bytes, except for the data:
    ///
    ///          buf: [0x40][offset of data] [mime length][mime, padded] [length][data, padded]
    ///
    ///      `out` is where the data goes. The allocation ends one word past the data's padded end, because the word
    ///      after the data is written whole (`_readChunks`). A length above 2^64 - 1 panics, as `new bytes` does.
    function _allocate(string memory mime, uint256 length) private pure returns (uint256 buf, uint256 out) {
        assembly ("memory-safe") {
            if gt(length, 0xffffffffffffffff) {
                mstore(0x00, 0x4e487b71) // Panic(0x41)
                mstore(0x20, 0x41)
                revert(0x1c, 0x24)
            }
            buf := mload(0x40)
            let mimeLength := mload(mime)
            let mimePadded := and(add(mimeLength, 0x1f), not(0x1f))
            let lengthAt := add(add(buf, 0x60), mimePadded)
            out := add(lengthAt, 0x20)
            mstore(0x40, add(add(out, and(add(length, 0x1f), not(0x1f))), 0x20))

            mstore(buf, 0x40)
            mstore(add(buf, 0x20), sub(lengthAt, buf))
            mstore(add(buf, 0x40), mimeLength)
            // Zero the MIME tail's last word before copying, so its padding is clean.
            if mimePadded { mstore(add(add(buf, 0x40), mimePadded), 0) }
            mcopy(add(buf, 0x60), add(mime, 0x20), mimeLength)
            mstore(lengthAt, length)
        }
    }

    /// @dev Writes `length` bytes of the chunks `ids` to `out`, starting `skip` bytes into the first, then zeroes the
    ///      word after them (the data's padding). The checks are `ContentReader`'s: no chunk may be empty or end inside
    ///      the skipped bytes, or run past `readBytes`, and together they must be exactly `readBytes` long and yield
    ///      exactly `length` bytes. Memory a chunk needed is released once its bytes are in place.
    function _readChunks(bytes32[] memory ids, uint256 out, uint256 skip, uint256 length, uint256 readBytes)
        private
        view
    {
        uint256 copied;
        uint256 read;
        uint256 free;
        assembly ("memory-safe") {
            free := mload(0x40)
        }
        for (uint256 i; i < ids.length; ++i) {
            (uint256 size, uint256 take) = _place(ids[i], out + copied, skip, length - copied, readBytes - read);
            assembly ("memory-safe") {
                mstore(0x40, free)
            }
            read += size;
            copied += take;
            skip = 0;
        }
        if (copied != length || read != readBytes) revert InvalidFileLength();
        assembly ("memory-safe") {
            mstore(add(out, length), 0)
        }
    }

    /// @dev Writes the part of chunk `id` after its first `skip` bytes, at most `room` bytes of it, to `to`, and returns
    ///      the chunk's size and the bytes written. Reverts `InvalidFileLength` for a chunk no longer than `skip` or
    ///      longer than `budget`. While `budget` is at least `_DIRECT_MIN_BYTES`, a chunk whose record names
    ///      `_sstore2Backend` and whose recorded size passes those checks is copied directly: in place when it fits
    ///      whole, else whole into temporary memory, where it is checked, and its part copied. Any other chunk, and one
    ///      whose code is not its recorded data, is read through `ChunkStore.read` (which reverts as the store does), and
    ///      then checked.
    function _place(bytes32 id, uint256 to, uint256 skip, uint256 room, uint256 budget)
        private
        view
        returns (uint256 size, uint256 take)
    {
        if (budget >= _DIRECT_MIN_BYTES) {
            (address backend, uint48 recorded, bytes32 pointer, bytes32 dataHash) = _chunkStore.recordOf(id);
            size = recorded;
            if (backend == _sstore2Backend && size > skip && size <= budget) {
                take = size - skip;
                if (take > room) take = room;
                uint256 dst = to;
                if (take != size) {
                    assembly ("memory-safe") {
                        dst := mload(0x40)
                        mstore(0x40, add(dst, and(add(size, 0x1f), not(0x1f))))
                    }
                }
                if (_copyRaw(dst, pointer, size, dataHash)) {
                    assembly ("memory-safe") {
                        if iszero(eq(dst, to)) { mcopy(to, add(dst, skip), take) }
                    }
                    return (size, take);
                }
            }
        }
        bytes memory chunk = _chunkStore.read(id);
        size = chunk.length;
        if (size <= skip || size > budget) revert InvalidFileLength();
        take = size - skip;
        if (take > room) take = room;
        assembly ("memory-safe") {
            mcopy(to, add(add(chunk, 0x20), skip), take)
        }
    }

    /// @dev Copy a raw SSTORE2 chunk (`0x00 ‖ data` as contract code) to memory at `dst` and check it against
    ///      `dataHash`. False when the pointer is not an address whose code is exactly that long, or when the copied
    ///      bytes do not hash to the record; the caller then reads the chunk through ChunkStore, whose bytes replace any
    ///      copied here, or which reverts.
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

    function _codec(bytes32 codec) private pure {
        if (codec != bytes32(0)) revert CodecNotSupported(codec);
    }

    function _limits(uint256 size, uint256 chunks, uint256 maxBytes, uint256 maxChunks) private pure {
        if (size > maxBytes) revert ByteLimitExceeded(size, maxBytes);
        if (chunks > maxChunks) revert ChunkLimitExceeded(chunks, maxChunks);
    }
}
