/**
 * The native content reads (`readNativeFile`, `readNativePath`, `readNativeFileRange`) through `ContentReaderV2` and
 * through `ContentReader`, against both contracts deployed over the content layer (the anvil harness deploys them with
 * the other companions). The helpers prefer `contentReaderV2` and fall back to `contentReader`; the two readers answer
 * alike, so which one serves a read changes nothing but its gas.
 */
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { BaseError, ContractFunctionRevertedError, type Address, type PublicClient } from "viem";

import { AbxfsClient } from "../src/abxfs.js";
import { autoRegisterNodeCodecs, CODEC_GZIP } from "../src/compression.js";
import { abxfsContractAddresses } from "../src/org.js";
import {
  nativeContentReader, PresentationCapabilityError, readNativeFile, readNativeFileRange, readNativePath,
} from "../src/presentation.js";
import { readFile } from "../src/read.js";
import { asAbxfsCid, type ContractAddresses, type FileDescriptor } from "../src/types.js";
import { startAnvilWithAbxfs, type AnvilHarness } from "./helpers/anvil.js";

let harness: AnvilHarness;
let client: AbxfsClient;

beforeAll(async () => {
  await autoRegisterNodeCodecs();
  harness = await startAnvilWithAbxfs({ deployCompanion: true });
  client = new AbxfsClient({ publicClient: harness.publicClient, walletClient: harness.walletClient, addresses: harness.addresses });
}, 120_000);

afterAll(async () => {
  await harness?.stop();
});

const LIMITS = { maxBytes: 1n << 20n, maxChunks: 64n };

/** About 70 KB of script-like text, so several chunks, which FastLZ shrinks. */
function library(): Uint8Array {
  let s = "";
  for (let i = 0; s.length < 70_000; i++) s += `function f${i}(x){return x*${i}+${(i * 7919) % 1000};}\n`;
  return new TextEncoder().encode(s);
}

/** Random-looking bytes FastLZ cannot shrink, so they are stored raw. */
function noise(n: number): Uint8Array {
  const out = new Uint8Array(n);
  let x = 0x9e3779b9;
  for (let i = 0; i < n; i++) {
    x ^= x << 13; x ^= x >>> 17; x ^= x << 5;
    out[i] = x & 0xff;
  }
  return out;
}

/** A client whose `readContract` records each address it is asked to call. */
function recording(): { publicClient: PublicClient; called: Address[] } {
  const called: Address[] = [];
  const publicClient = new Proxy(harness.publicClient, {
    get(target, prop, receiver) {
      if (prop === "readContract") {
        return (args: { address: Address }) => {
          called.push(args.address);
          return target.readContract(args as Parameters<PublicClient["readContract"]>[0]);
        };
      }
      return Reflect.get(target, prop, receiver) as unknown;
    },
  });
  return { publicClient, called };
}

describe("native content reads through ContentReaderV2", () => {
  it("reads raw and FastLZ files, paths and ranges exactly as the SDK reads them", async () => {
    const files: FileDescriptor[] = [
      { path: "index.html", bytes: new TextEncoder().encode("<!doctype html><p>v2</p>"), mimeType: "text/html" },
      { path: "lib.js", bytes: library(), mimeType: "text/javascript" },
      { path: "noise.bin", bytes: noise(60_000), mimeType: "application/octet-stream" },
    ];
    const { rootCid, files: uploaded } = await client.upload(files);
    expect(harness.addresses.contentReaderV2).toBeDefined();
    for (const [i, f] of uploaded.entries()) {
      const sdk = await readFile(harness.publicClient, harness.addresses, f.cid);
      const native = await client.readNativeFile(f.cid, LIMITS);
      expect(native.mimeType).toBe(files[i]!.mimeType);
      expect(native.bytes).toEqual(sdk.bytes);
      expect(native.bytes).toEqual(files[i]!.bytes);
      const byPath = await client.readNativePath(rootCid, files[i]!.path, LIMITS);
      expect(byPath).toEqual(native);
      const start = BigInt(Math.floor(native.bytes.length / 3));
      const range = await client.readNativeFileRange(f.cid, start, 1_000n < BigInt(native.bytes.length) - start ? 1_000n : 0n, LIMITS);
      expect(range.bytes).toEqual(native.bytes.slice(Number(start), Number(start) + range.bytes.length));
    }
    expect((await client.readNativePath(rootCid, "", LIMITS)).bytes).toEqual(files[0]!.bytes);
  }, 240_000);

  it("prefers contentReaderV2, falls back to contentReader, and both answer alike", async () => {
    const { files: uploaded } = await client.upload([{ path: "a.js", bytes: library(), mimeType: "text/javascript" }]);
    const cid = uploaded[0]!.cid;
    const both = harness.addresses;
    const { contentReaderV2: _v2, ...v1Only } = both;
    void _v2;

    const viaBoth = recording();
    const fromV2 = await readNativeFile(viaBoth.publicClient, both, cid, LIMITS);
    expect(viaBoth.called).toEqual([both.contentReaderV2]);
    expect(nativeContentReader(both)).toBe(both.contentReaderV2);

    const viaV1 = recording();
    const fromV1 = await readNativeFile(viaV1.publicClient, v1Only, cid, LIMITS);
    expect(viaV1.called).toEqual([both.contentReader]);
    expect(nativeContentReader(v1Only)).toBe(both.contentReader);
    expect(fromV2).toEqual(fromV1);

    // A book naming only the new reader needs nothing else.
    const { contentReader: _v1, ...v2Only } = both;
    void _v1;
    expect(await readNativeFile(harness.publicClient, v2Only, cid, LIMITS)).toEqual(fromV1);
    expect(await readNativePath(harness.publicClient, v2Only, uploaded[0]!.cid, "", LIMITS)).toEqual(fromV1);
    expect(await readNativeFileRange(harness.publicClient, v2Only, cid, 5n, 50n, LIMITS)).toEqual(
      await readNativeFileRange(harness.publicClient, v1Only, cid, 5n, 50n, LIMITS),
    );
  }, 240_000);

  it("refuses alike through either reader: a codec, the limits, a missing file", async () => {
    const { files: uploaded } = await client.upload([{ path: "g.js", bytes: library(), mimeType: "text/javascript" }], { codec: CODEC_GZIP });
    const { files: plain } = await client.upload([{ path: "p.bin", bytes: noise(30_000), mimeType: "application/octet-stream" }]);
    const { contentReaderV2: _v2, ...v1Only } = harness.addresses;
    void _v2;
    const { contentReader: _v1, ...v2Only } = harness.addresses;
    void _v1;
    // The raw revert data each reader returned, and the error viem decodes from it with the shared ABI.
    const refusal = async (addresses: ContractAddresses, cid: `0x${string}`, limits = LIMITS) => {
      const e = await readNativeFile(harness.publicClient, addresses, asAbxfsCid(cid), limits).then(() => undefined, (x: unknown) => x);
      expect(e).toBeInstanceOf(BaseError);
      const reverted = (e as BaseError).walk((x) => x instanceof ContractFunctionRevertedError) as ContractFunctionRevertedError | null;
      return `${reverted?.raw ?? "no data"} ${reverted?.data?.errorName ?? "no decoded error"}`;
    };
    for (const [cid, limits, expected] of [
      [uploaded[0]!.cid, LIMITS, / CodecNotSupported$/],
      [plain[0]!.cid, { maxBytes: 100n, maxChunks: 64n }, / ByteLimitExceeded$/],
      [plain[0]!.cid, { maxBytes: LIMITS.maxBytes, maxChunks: 1n }, / ChunkLimitExceeded$/],
      // FileStore's FileNotFound(bytes32), which the shared reader ABI does not name.
      [`0x${"77".repeat(32)}`, LIMITS, /^0x[0-9a-f]{8}7{64} /],
    ] as const) {
      const v1 = await refusal(v1Only, cid as `0x${string}`, limits);
      const v2 = await refusal(v2Only, cid as `0x${string}`, limits);
      expect(v2).toBe(v1);
      expect(v2).toMatch(expected);
    }
  }, 240_000);

  it("refuses a book that names neither reader, naming contentReader", async () => {
    const { contentReader: _v1, contentReaderV2: _v2, ...without } = harness.addresses;
    void _v1; void _v2;
    const err = await readNativeFile(harness.publicClient, without, asAbxfsCid(`0x${"11".repeat(32)}`), LIMITS).then(
      () => undefined,
      (e: unknown) => e,
    );
    expect(err).toBeInstanceOf(PresentationCapabilityError);
    expect((err as PresentationCapabilityError).capability).toBe("contentReader");
    expect(() => nativeContentReader(without)).toThrow(PresentationCapabilityError);
  });

  it("counts both readers among the ABX FS contracts no project or role may be sent to", () => {
    const forbidden = abxfsContractAddresses(harness.addresses);
    expect(forbidden).toContain(harness.addresses.contentReaderV2 as Address);
    expect(forbidden).toContain(harness.addresses.contentReader as Address);
  });
});
