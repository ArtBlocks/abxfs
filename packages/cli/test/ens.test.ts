/**
 * `abxfs ens link | show | unlink`: what is checked before anything is signed, and what is written.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const ORG = "0x00000000000000000000000000000000000000a1";
const state = vi.hoisted(() => ({
  record: null as string | null,
  sent: [] as string[],
  simulateError: null as Error | null,
  ens: true,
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
    readEnsProjectRecord: async () => state.record,
    planEnsTextWrite: async (_c: unknown, name: string, key: string, value: string) => ({
      version: "v2",
      resolver: "0x00000000000000000000000000000000000000a5",
      request: { args: [name, key, value] },
    }),
    simulateEnsTextWrite: async () => {
      if (state.simulateError) throw state.simulateError;
      return { gas: 60_000n };
    },
    sendEnsTextWrite: async (_p: unknown, _w: unknown, write: { request: { args: string[] } }) => {
      state.sent.push(write.request.args.join(" "));
      return `0x${"12".repeat(32)}`;
    },
  };
});

import { ensCommand } from "../src/commands/ens.js";

const ens = (args: string[]) => ensCommand().parseAsync(args, { from: "user" });
const logged = () => vi.mocked(console.log).mock.calls.map((c) => c.join(" ")).join("\n");
const saved = { ...process.env };

beforeEach(() => {
  state.record = null;
  state.sent.length = 0;
  state.simulateError = null;
  state.ens = true;
  process.env["ABXFS_CONFIG"] = "/nonexistent.json";
  vi.spyOn(console, "log").mockImplementation(() => undefined);
  vi.spyOn(console, "error").mockImplementation(() => undefined);
  Object.defineProperty(process.stdin, "isTTY", { value: false, configurable: true });
});
afterEach(() => {
  process.env = { ...saved };
  vi.restoreAllMocks();
});

const link = (name: string, extra: string[] = []) =>
  ens(["link", name, "1", "--org", ORG, "--chain", "base-sepolia", "--ens-chain", "ethereum", ...extra]);

describe("abxfs ens link", () => {
  it("writes the project's CAIP-19 id to the name's io.abx.fs record", async () => {
    await link("HeyLinds.eth", ["--yes"]);
    expect(state.sent).toEqual([`heylinds.eth io.abx.fs eip155:84532/erc721:${ORG}/1`]);
    expect(logged()).toContain("https://heylinds.<content domain>/");
  });

  it("refuses a name that has no short link, before reading anything", async () => {
    for (const name of ["sub.heylinds.eth", "heylinds.xyz", "café.eth", "ab--c.eth"]) {
      await expect(link(name, ["--yes"]), name).rejects.toThrow(/has no short link|not a valid ENS name/);
    }
    expect(state.sent).toEqual([]);
  });

  it("asks for a typed confirmation without --yes, and sends nothing without a terminal", async () => {
    await expect(link("heylinds.eth")).rejects.toThrow(/--yes/);
    expect(state.sent).toEqual([]);
  });

  it("sends nothing when the name already links to the project", async () => {
    state.record = `eip155:84532/erc721:${ORG}/1`;
    await link("heylinds.eth", ["--yes"]);
    expect(state.sent).toEqual([]);
    expect(logged()).toMatch(/already links/);
  });

  it("says who may write, and sends nothing, when the resolver refuses this account", async () => {
    state.simulateError = Object.assign(new Error("reverted"), { shortMessage: "reverted with signature 0x4b27a133" });
    await expect(link("heylinds.eth", ["--yes"])).rejects.toThrow(/cannot set records on heylinds\.eth.*text-record role/);
    expect(state.sent).toEqual([]);
  });

  it("refuses an --ens-chain with no ENS deployment", async () => {
    state.ens = false;
    await expect(link("heylinds.eth", ["--yes"])).rejects.toThrow(/has no ENS deployment/);
    expect(state.sent).toEqual([]);
  });
});

describe("abxfs ens show", () => {
  it("prints the project a record names", async () => {
    state.record = `eip155:8453/erc721:${ORG}/0`;
    await ens(["show", "heylinds.eth", "--ens-chain", "ethereum"]);
    expect(logged()).toMatch(new RegExp(`#0 in org ${ORG}`));
  });

  it("says when the record is not a project, and when there is none", async () => {
    state.record = "\u001b[31mhttps://example.com";
    await ens(["show", "heylinds.eth", "--ens-chain", "ethereum"]);
    expect(logged()).toMatch(/not a project/);
    expect(logged()).not.toContain("\u001b[31m");
    state.record = null;
    await ens(["show", "heylinds.eth", "--ens-chain", "ethereum"]);
    expect(logged()).toMatch(/links to nothing/);
  });
});

describe("abxfs ens unlink", () => {
  it("clears the record", async () => {
    state.record = `eip155:84532/erc721:${ORG}/1`;
    await ens(["unlink", "heylinds.eth", "--ens-chain", "ethereum", "--yes"]);
    expect(state.sent).toEqual(["heylinds.eth io.abx.fs "]);
  });

  it("sends nothing when there is no record", async () => {
    await ens(["unlink", "heylinds.eth", "--ens-chain", "ethereum", "--yes"]);
    expect(state.sent).toEqual([]);
  });
});
