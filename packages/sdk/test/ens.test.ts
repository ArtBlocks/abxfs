import { decodeFunctionData, toHex, zeroAddress, type Address, type PublicClient } from "viem";
import { namehash, normalize, packetToBytes } from "viem/ens";
import { describe, expect, it } from "vitest";

import {
  ENS_PROJECT_RECORD_KEY,
  ENS_V1_REGISTRY,
  EnsResolverNotWritableError,
  contentOrigin,
  ensContentLabel,
  ensNameForLabel,
  formatEnsProjectRecord,
  parseContentHost,
  parseEnsProjectRecord,
  planEnsTextWrite,
} from "../src/index.js";

const ORG = "0xfe83eeccf84cde518cded0966d4ec6fecdb8d96b" as const;

describe("io.abx.fs record", () => {
  it("is a CAIP-19 asset id, written with a lowercase address", () => {
    expect(ENS_PROJECT_RECORD_KEY).toBe("io.abx.fs");
    expect(formatEnsProjectRecord({ chainId: 8453, org: "0xFE83EECCF84CDE518CDED0966D4EC6FECDB8D96B", tokenId: 0n })).toBe(
      `eip155:8453/erc721:${ORG}/0`,
    );
  });

  it("round-trips, and reads a checksummed address as the same lowercase org", () => {
    const value = formatEnsProjectRecord({ chainId: 84532, org: ORG, tokenId: 12 });
    expect(parseEnsProjectRecord(value)).toEqual({ chainId: 84532, org: ORG, tokenId: 12n });
    expect(parseEnsProjectRecord("eip155:8453/erc721:0xFE83eecCF84CdE518cdEd0966d4ec6feCdb8D96b/0")?.org).toBe(ORG);
  });

  it("refuses every other spelling", () => {
    for (const bad of [
      null,
      "",
      ` eip155:8453/erc721:${ORG}/0`,
      `eip155:8453/erc721:${ORG}/0 `,
      `eip155:08453/erc721:${ORG}/0`,
      `eip155:8453/erc721:${ORG}/00`,
      `eip155:8453/erc721:${ORG}/-1`,
      `eip155:8453/erc721:${ORG}/0x1`,
      `eip155:8453/erc721:${ORG.slice(2)}/0`,
      `eip155:8453/erc1155:${ORG}/0`,
      `eip155:8453/erc721:${ORG}`,
      `eip155:8453/erc721:${ORG}/0/1`,
      `cosmos:8453/erc721:${ORG}/0`,
      "eip155:8453/erc721:0xFE83eECcf84cdE518CDeD0966D4ec6fEcdB8D96b/0",
      `eip155:8453/erc721:${ORG}/${2n ** 256n}`,
      `https://${ORG}.example/0`,
    ]) {
      expect(parseEnsProjectRecord(bad), String(bad)).toBeNull();
    }
    expect(parseEnsProjectRecord(`eip155:8453/erc721:${ORG}/${2n ** 256n - 1n}`)?.tokenId).toBe(2n ** 256n - 1n);
  });
});

describe("short-link hosts", () => {
  const BASE = "abxfs.app";

  it("parse only when asked, and only as a .eth name", () => {
    expect(parseContentHost(`heylinds.${BASE}`, BASE)).toBeNull();
    expect(parseContentHost(`heylinds.${BASE}`, BASE, { ens: true })).toEqual({ kind: "ens", name: "heylinds.eth" });
    expect(parseContentHost(`HeyLinds.${BASE}`, BASE, { ens: true })).toEqual({ kind: "ens", name: "heylinds.eth" });
    expect(parseContentHost(`a.heylinds.${BASE}`, BASE, { ens: true })).toBeNull();
  });

  it("never take a project or root label, which parse as what they are", () => {
    const project = `8453-${ORG.slice(2)}-0`;
    expect(parseContentHost(`${project}.${BASE}`, BASE, { ens: true })?.kind).toBe("project");
    expect(ensNameForLabel(project)).toBeNull();
    // A non-canonical project spelling is not a project, so it can only be a name, whose record says where it points.
    expect(ensNameForLabel(`08453-${ORG.slice(2)}-0`)).toBe(`08453-${ORG.slice(2)}-0.eth`);
  });

  it("are the labels ENSIP-15 leaves unchanged, and also hostnames", () => {
    for (const label of ["a", "abc", "heylinds", "a-b", "0x", "123", "a1-b2-c3", "x".repeat(63)]) {
      expect(ensNameForLabel(label), label).toBe(`${label}.eth`);
      expect(normalize(`${label}.eth`)).toBe(`${label}.eth`);
    }
    for (const label of ["xn--bcher-kva", "ab--c", "-a", "a-", "under_score", "A", "é", "", "a.b"]) {
      expect(ensNameForLabel(label), label).toBeNull();
    }
    expect(() => normalize("ab--c.eth")).toThrow();
  });

  it("build from a name, and refuse a name that has none", () => {
    expect(ensContentLabel("heylinds.eth")).toBe("heylinds");
    expect(contentOrigin({ ensName: "heylinds.eth" }, BASE)).toBe("https://heylinds.abxfs.app");
    for (const name of ["sub.heylinds.eth", "heylinds.xyz", "heylinds", "café.eth", "HeyLinds.eth"]) {
      expect(() => ensContentLabel(name), name).toThrow(/has no short link/);
    }
  });
});

describe("planEnsTextWrite", () => {
  const NAME = "heylinds.eth";
  const UR_RESOLVER = "0x00000000000000000000000000000000000000a1" as Address;
  const LEGACY = "0x00000000000000000000000000000000000000b1" as Address;

  function client(opts: { found: Address; interfaces: Record<string, string[]>; legacy?: Address }) {
    return {
      getEnsResolver: async () => opts.found,
      readContract: async ({ address, functionName, args }: { address: Address; functionName: string; args: readonly unknown[] }) => {
        if (functionName === "supportsInterface") return (opts.interfaces[address.toLowerCase()] ?? []).includes(String(args[0]));
        if (functionName === "resolver" && address === ENS_V1_REGISTRY) {
          expect(args[0]).toBe(namehash(NAME));
          return opts.legacy ?? zeroAddress;
        }
        throw new Error(`unexpected ${functionName}`);
      },
    } as unknown as PublicClient;
  }

  it("uses the ENSv2 setter, with the DNS-encoded name, on a resolver that declares it", async () => {
    const w = await planEnsTextWrite(client({ found: UR_RESOLVER, interfaces: { [UR_RESOLVER]: ["0xc7279f88"] } }), NAME, "io.abx.fs", "v");
    expect(w.version).toBe("v2");
    expect(w.request.address).toBe(UR_RESOLVER);
    expect(w.request.args).toEqual([toHex(packetToBytes(NAME)), "io.abx.fs", "v"]);
    const data = decodeFunctionData({ abi: w.request.abi, data: (await import("viem")).encodeFunctionData(w.request as never) });
    expect(data.functionName).toBe("setText");
  });

  it("uses the v1 setter, with the namehash, on a v1 resolver the Universal Resolver reaches", async () => {
    const w = await planEnsTextWrite(client({ found: UR_RESOLVER, interfaces: { [UR_RESOLVER]: ["0x59d1d43c"] } }), NAME, "k", "v");
    expect(w).toMatchObject({ version: "v1", resolver: UR_RESOLVER });
    expect(w.request.args[0]).toBe(namehash(NAME));
  });

  it("falls back to the v1 registry's resolver behind a read-only mirror (a name not yet migrated)", async () => {
    const w = await planEnsTextWrite(
      client({ found: UR_RESOLVER, interfaces: { [LEGACY]: ["0x59d1d43c"] }, legacy: LEGACY }),
      NAME,
      "k",
      "v",
    );
    expect(w).toMatchObject({ version: "v1", resolver: LEGACY });
  });

  it("refuses a name with no resolver, and one whose resolvers take neither setter", async () => {
    await expect(planEnsTextWrite(client({ found: zeroAddress, interfaces: {} }), NAME, "k", "v")).rejects.toThrow(/has no resolver/);
    const err = await planEnsTextWrite(client({ found: UR_RESOLVER, interfaces: {} }), NAME, "k", "v").catch((e) => e);
    expect(err).toBeInstanceOf(EnsResolverNotWritableError);
    expect(err.message).toMatch(/ENS app/);
  });
});
