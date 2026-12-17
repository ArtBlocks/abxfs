/**
 * `abxfs ens show`: what a name's io.abx.fs record says, and which names have a short link at all.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const ORG = "0x00000000000000000000000000000000000000a1";
const state = vi.hoisted(() => ({
  record: null as string | null,
  reads: 0,
  ens: true,
  options: [] as unknown[],
}));

vi.mock("../src/client.js", async () => {
  const { mockClient } = await import("./helpers/mock-client.js");
  const make = () => {
    const c = mockClient({});
    return {
      ...c,
      publicClient: {
        ...c.publicClient,
        get chain() {
          return state.ens ? { id: 1, contracts: { ensUniversalResolver: { address: "0x00000000000000000000000000000000000000e5" } } } : { id: 84532, contracts: {} };
        },
      },
    };
  };
  return { createClient: make, createOrgClient: async () => make() };
});

vi.mock("@artblocks/abxfs-sdk", async (orig) => {
  const real = await orig<typeof import("@artblocks/abxfs-sdk")>();
  return {
    ...real,
    readEnsProjectRecord: async (_c: unknown, _n: string, options: unknown) => {
      state.reads++;
      state.options.push(options);
      return state.record;
    },
  };
});

import { ensCommand } from "../src/commands/ens.js";

const ens = (args: string[]) => ensCommand().parseAsync(args, { from: "user" });
const show = (name: string) => ens(["show", name, "--ens-chain", "ethereum"]);
const logged = () => vi.mocked(console.log).mock.calls.map((c) => c.join(" ")).join("\n");
const saved = { ...process.env };

beforeEach(() => {
  state.record = null;
  state.reads = 0;
  state.ens = true;
  state.options = [];
  process.env["ABXFS_CONFIG"] = "/nonexistent.json";
  vi.spyOn(console, "log").mockImplementation(() => undefined);
  vi.spyOn(console, "warn").mockImplementation(() => undefined);
  vi.spyOn(console, "error").mockImplementation(() => undefined);
});
afterEach(() => {
  process.env = { ...saved };
  vi.restoreAllMocks();
});

describe("abxfs ens show", () => {
  it("prints the project a record names, and the short link", async () => {
    state.record = `eip155:8453/erc721:${ORG}/0`;
    await show("HeyLinds.eth");
    expect(logged()).toMatch(new RegExp(`#0 in org ${ORG}`));
    expect(logged()).toContain("https://heylinds.<content domain>/");
    expect(console.warn).toHaveBeenCalledWith(expect.stringContaining("Require fresh wallet confirmation"));
  });

  it("says when the record is not a project, and when there is none (and how to set one)", async () => {
    state.record = "\u001b[31mhttps://example.com";
    await show("heylinds.eth");
    expect(logged()).toMatch(/not a project/);
    expect(logged()).not.toContain("\u001b[31m");
    expect(console.warn).not.toHaveBeenCalled();
    state.record = null;
    await show("heylinds.eth");
    expect(logged()).toMatch(/links to nothing/);
    expect(logged()).toMatch(/ENS app/);
    expect(console.warn).toHaveBeenCalledWith(expect.stringContaining("Require fresh wallet confirmation"));
  });

  it("shows a subname's record and its short link under the parent", async () => {
    state.record = `eip155:8453/erc721:${ORG}/3`;
    await show("My-Project.tinyuri.eth");
    expect(logged()).toMatch(new RegExp(`#3 in org ${ORG}`));
    expect(logged()).toContain("https://my-project.tinyuri.<content domain>/");
    expect(logged()).toMatch(/lists tinyuri as a parent/);
  });

  it("refuses a name that has no short link, before reading anything", async () => {
    for (const name of ["a.sub.heylinds.eth", "heylinds.xyz", "café.eth", "ab--c.eth", "a.café.eth"]) {
      await expect(show(name), name).rejects.toThrow(/has no short link|not a valid ENS name/);
    }
    expect(state.reads).toBe(0);
  });

  it("follows a pinned offchain lookup with --offchain, and refuses a malformed pin before reading", async () => {
    state.record = `eip155:8453/erc721:${ORG}/3`;
    const resolver = "0x00000000000000000000000000000000000000aa";
    await ens(["show", "a.tinyuri.eth", "--ens-chain", "ethereum", "--offchain", `${resolver}@ccip.example`]);
    await show("a.tinyuri.eth");
    expect(state.options).toEqual([{ offchain: { resolver, gatewayHost: "ccip.example" } }, {}]);
    for (const bad of ["ccip.example", `0x12@ccip.example`, `${resolver}@https://ccip.example`]) {
      await expect(ens(["show", "a.tinyuri.eth", "--ens-chain", "ethereum", "--offchain", bad]), bad).rejects.toThrow(/--offchain/);
    }
    expect(state.reads).toBe(2);
  });

  it("refuses an --ens-chain with no ENS deployment", async () => {
    state.ens = false;
    await expect(show("heylinds.eth")).rejects.toThrow(/has no ENS deployment/);
    expect(state.reads).toBe(0);
  });
});
