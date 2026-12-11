import { normalize } from "viem/ens";
import { describe, expect, expectTypeOf, it } from "vitest";

import {
  ENS_PROJECT_RECORD_KEY,
  contentOrigin,
  ensContentLabel,
  ensLabelCandidate,
  ensLabelFromTitle,
  ensNameForLabel,
  isEnsHostLabel,
  formatEnsProjectRecord,
  parseContentHost,
  parseContentLabel,
  parseEnsProjectRecord,
  type ParsedContentLabel,
  type ParsedEnsLabel,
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

  it("leave the parsers' return type as it was for a caller with ENS off", () => {
    expectTypeOf(parseContentHost(`heylinds.${BASE}`, BASE)).toEqualTypeOf<ParsedContentLabel | null>();
    expectTypeOf(parseContentHost(`heylinds.${BASE}`, BASE, { ens: false })).toEqualTypeOf<ParsedContentLabel | null>();
    expectTypeOf(parseContentLabel("heylinds")).toEqualTypeOf<ParsedContentLabel | null>();
    expectTypeOf(parseContentHost(`heylinds.${BASE}`, BASE, { ens: true })).toEqualTypeOf<ParsedContentLabel | ParsedEnsLabel | null>();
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
    for (const name of ["a.sub.heylinds.eth", "heylinds.xyz", "heylinds", "café.eth", "HeyLinds.eth", "a.café.eth", "-a.tinyuri.eth"]) {
      expect(() => ensContentLabel(name), name).toThrow(/has no short link/);
    }
  });
});

describe("short-link hosts under a listed parent", () => {
  const BASE = "abxfs.app";
  const opts = { ens: true, ensParents: ["tinyuri"] } as const;

  it("parse <label>.<parent> as <label>.<parent>.eth, for listed parents only", () => {
    expect(parseContentHost(`my-project.tinyuri.${BASE}`, BASE, opts)).toEqual({ kind: "ens", name: "my-project.tinyuri.eth" });
    expect(parseContentHost(`My-Project.TinyURI.${BASE}`, BASE, opts)).toEqual({ kind: "ens", name: "my-project.tinyuri.eth" });
    expect(parseContentHost(`my-project.other.${BASE}`, BASE, opts)).toBeNull();
    expect(parseContentHost(`my-project.tinyuri.${BASE}`, BASE, { ens: true })).toBeNull();
    expect(parseContentHost(`my-project.tinyuri.${BASE}`, BASE, { ensParents: ["tinyuri"] })).toBeNull();
  });

  it("keep the parent itself a plain .eth short link", () => {
    expect(parseContentHost(`tinyuri.${BASE}`, BASE, opts)).toEqual({ kind: "ens", name: "tinyuri.eth" });
  });

  it("refuse deeper names and labels a name cannot have", () => {
    for (const host of ["a.b.tinyuri", "-a.tinyuri", "a-.tinyuri", "ab--c.tinyuri", "under_score.tinyuri", ".tinyuri", "a..tinyuri"]) {
      expect(parseContentHost(`${host}.${BASE}`, BASE, opts), host).toBeNull();
    }
  });

  it("allow a project-shaped label under a parent, where it cannot be mistaken for a project host", () => {
    const project = `8453-${ORG.slice(2)}-0`;
    expect(parseContentHost(`${project}.tinyuri.${BASE}`, BASE, opts)).toEqual({ kind: "ens", name: `${project}.tinyuri.eth` });
  });

  it("build from a subname", () => {
    expect(ensContentLabel("my-project.tinyuri.eth")).toBe("my-project.tinyuri");
    expect(contentOrigin({ ensName: "my-project.tinyuri.eth" }, BASE)).toBe("https://my-project.tinyuri.abxfs.app");
  });
});

describe("labels from titles", () => {
  it("slugify a title", () => {
    expect(ensLabelFromTitle("My awesome project!")).toBe("my-awesome-project");
    expect(ensLabelFromTitle("  Café  Crème — v2 ")).toBe("cafe-creme-v2");
    expect(ensLabelFromTitle("a__b..c")).toBe("a-b-c");
    expect(ensLabelFromTitle("Ab--Cd")).toBe("ab-cd");
  });

  it("is null when nothing is left", () => {
    for (const title of ["", "!!!", "🎨🖼️", "日本語"]) expect(ensLabelFromTitle(title), title).toBeNull();
  });

  it("cut to the limit without a trailing hyphen", () => {
    expect(ensLabelFromTitle("x".repeat(100))).toBe("x".repeat(63));
    expect(ensLabelFromTitle("abcd efgh", 5)).toBe("abcd");
  });

  it("always give a label a gateway serves and ENSIP-15 leaves unchanged", () => {
    for (const title of ["My awesome project!", "Ünïcödé Tïtlé", "x".repeat(80), "a b", "1 2 3", "--a--b--"]) {
      const label = ensLabelFromTitle(title)!;
      expect(isEnsHostLabel(label), title).toBe(true);
      expect(normalize(`${label}.tinyuri.eth`)).toBe(`${label}.tinyuri.eth`);
    }
  });

  it("number candidates, cutting the stem to fit", () => {
    expect(ensLabelCandidate("my-project", 1)).toBe("my-project");
    expect(ensLabelCandidate("my-project", 2)).toBe("my-project-2");
    expect(ensLabelCandidate("x".repeat(63), 12)).toBe(`${"x".repeat(60)}-12`);
    expect(ensLabelCandidate(`${"x".repeat(60)}-yz`, 2)).toBe(`${"x".repeat(60)}-2`);
    expect(() => ensLabelCandidate("-a", 2)).toThrow();
    expect(() => ensLabelCandidate("a", 0)).toThrow();
  });
});
