/**
 * ENS short links resolve a project's latest version for direct serving or a redirect.
 *
 * The chain is faked at the SDK boundary (as in `host-mode.test.ts`): the record read is a function of the name, so
 * these are about what the handler does with a record, the filter and the request, not about ENS itself.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const state = vi.hoisted(() => ({
  records: new Map<string, string>(),
  recordReads: 0,
  recordError: null as Error | null,
  projectReads: [] as string[],
  readOptions: [] as unknown[],
  directory: false,
}));

vi.mock("@artblocks/abxfs-sdk", async (orig) => {
  const real = await orig<typeof import("@artblocks/abxfs-sdk")>();
  return {
    ...real,
    readEnsProjectRecord: async (_client: unknown, name: string, options: unknown) => {
      state.recordReads++;
      state.readOptions.push(options);
      if (state.recordError) throw state.recordError;
      return state.records.get(name) ?? null;
    },
    isOrg: async () => true,
    readProject: async (_c: unknown, _a: unknown, tokenId: bigint) => {
      state.projectReads.push(String(tokenId));
      const cid = `0x${(tokenId === 8n ? "22" : "11").repeat(32)}`;
      return { cid, kind: state.directory ? real.ProjectKind.Directory : real.ProjectKind.File, versionCount: 1, preferredGateway: null, owner: "0x0000000000000000000000000000000000000001" };
    },
    resolvePath: async (_client: unknown, _addresses: unknown, _root: unknown, path: string) =>
      path === "docs" ? { cid: `0x${"33".repeat(32)}`, isDirectory: true } : { cid: `0x${"44".repeat(32)}`, isDirectory: false },
    getFileInfo: async () => ({
      root: `0x${"55".repeat(32)}`,
      rootLevel: 0,
      chunkCount: 1,
      size: 10,
      mimeType: "text/html",
      codec: `0x${"00".repeat(32)}`,
      outputHash: `0x${"00".repeat(32)}`,
    }),
    readFile: async (_client: unknown, _addresses: unknown, cid: string) => ({
      bytes: new TextEncoder().encode(cid === `0x${"22".repeat(32)}` ? "new-target" : "from-chain"),
      mimeType: "text/html",
    }),
  };
});

import { __resetResolveCaches } from "../src/resolve.js";
import { createGateway } from "../src/handler.js";
import { allowlistFilter, denylistFilter, orgAllowlistFilter } from "../src/filters.js";
import { ensSubject, isValidSubject, parseSubject } from "../src/subjects.js";
import type { Filter, GatewayChain } from "../src/types.js";

const BASE = "content.example";
const ORG = "0x00000000000000000000000000000000000000a1";
const contracts = {
  chunkStore: "0x00000000000000000000000000000000000000c1",
  fileStore: "0x00000000000000000000000000000000000000d1",
  directoryStore: "0x00000000000000000000000000000000000000d2",
  sstore2Backend: "0x00000000000000000000000000000000000000b1",
  fastLzBackend: "0x00000000000000000000000000000000000000b2",
  orgFactory: "0x00000000000000000000000000000000000000e1",
  projectHook: "0x00000000000000000000000000000000000000f1",
} as never;
const storeClient = () =>
  ({
    readContract: async ({ functionName }: { functionName: string }) =>
      functionName === "fileExists" ? true : functionName === "directoryExists" ? false : { mimeType: "text/html" },
  }) as never;
const base: GatewayChain = { id: 84532, contracts, client: storeClient() };
const ens: GatewayChain = { id: 1, contracts, client: storeClient() };
const record = (id: number | string = 7, org = ORG, chain = 84532) => `eip155:${chain}/erc721:${org}/${id}`;
const projectHost = (id: number | string = 7) => `84532-${ORG.slice(2)}-${id}.${BASE}`;

function gateway(extra: Partial<Parameters<typeof createGateway>[0]> = {}) {
  const errors: string[] = [];
  const gw = createGateway({ chains: [base, ens], hostMode: { baseHost: BASE, ens: { chainId: 1 } }, onError: (d) => errors.push(d), ...extra });
  const get = (host: string, path = "/", headers: Record<string, string> = {}) =>
    gw(new Request(`http://${host}${path}`, { headers: { host, ...headers } }));
  return { get, errors };
}

beforeEach(() => {
  state.records.clear();
  state.recordReads = 0;
  state.recordError = null;
  state.directory = false;
  state.projectReads.length = 0;
  state.readOptions.length = 0;
  __resetResolveCaches();
});

afterEach(() => {
  vi.useRealTimers();
});

describe("direct ENS hosting", () => {
  const host = `heylinds.${BASE}`;
  const hostMode = { baseHost: BASE, ens: { chainId: 1, serve: true, parents: ["tinyuri"] } };

  it("revalidates the same URL, follows a changed record, and stops serving a cleared record", async () => {
    vi.useFakeTimers();
    state.records.set("heylinds.eth", record(7));
    const { get } = gateway({ hostMode });

    const first = await get(host);
    expect(first.status).toBe(200);
    expect(first.headers.get("location")).toBeNull();
    expect(first.headers.get("cache-control")).toBe("private, no-cache");
    expect(first.headers.get("x-abxfs-root")).toBe(`0x${"11".repeat(32)}`);
    expect(await first.text()).toBe("from-chain");
    const conditional = { "if-none-match": first.headers.get("etag")! };

    state.records.set("heylinds.eth", record(8));
    const unchanged = await get(host, "/", conditional);
    expect(unchanged.status).toBe(304);
    expect(unchanged.headers.get("cache-control")).toBe("private, no-cache");
    expect(state.recordReads).toBe(1);

    vi.advanceTimersByTime(30_001);
    const moved = await get(host, "/", conditional);
    expect(moved.status).toBe(200);
    expect(moved.headers.get("x-abxfs-root")).toBe(`0x${"22".repeat(32)}`);
    expect(await moved.text()).toBe("new-target");
    expect(state.projectReads.at(-1)).toBe("8");

    state.records.delete("heylinds.eth");
    vi.advanceTimersByTime(30_001);
    const cleared = await get(host);
    expect(cleared.status).toBe(404);
    expect(cleared.headers.get("cache-control")).toBe("no-store");
  });

  it("serves paths at a configured ENS subname and keeps directory redirects on that host", async () => {
    state.directory = true;
    state.records.set("project.tinyuri.eth", record(7));
    const { get } = gateway({ hostMode });
    const subname = `project.tinyuri.${BASE}`;
    const redirect = await get(subname, "/docs?x=1");
    expect(redirect.status).toBe(307);
    expect(redirect.headers.get("location")).toBe("/docs/?x=1");
    const file = await get(subname, "/docs/?x=1");
    expect(file.status).toBe(200);
    expect(await file.text()).toBe("from-chain");
  });

  it.each([
    "ens:1:heylinds.eth",
    `project:84532:${ORG}:7`,
    `org:84532:${ORG}`,
    `root:0x${"11".repeat(32)}`,
    `root:0x${"33".repeat(32)}`,
    `root:0x${"44".repeat(32)}`,
  ])("refuses a blocked subject %s, including a directory and its index file", async (subject) => {
    state.directory = true;
    state.records.set("heylinds.eth", record(7));
    const { get } = gateway({ hostMode, filter: denylistFilter([subject]) });
    const res = await get(host, "/docs/");
    expect(res.status).toBe(451);
    expect(res.headers.get("cache-control")).toBe("no-store");
  });
});

describe("ENS short links", () => {
  it("redirects to the project's own host (its latest version), and serves nothing on the alias", async () => {
    state.records.set("heylinds.eth", record(7));
    const { get, errors } = gateway();
    const res = await get(`heylinds.${BASE}`);
    expect(errors).toEqual([]);
    expect(res.status).toBe(307);
    expect(res.headers.get("location")).toBe(`//${projectHost(7)}/`);
    expect(await res.text()).toBe("");
    expect(state.projectReads).toEqual([]);
  });

  it("keeps the path and the query", async () => {
    state.records.set("heylinds.eth", record(7));
    const res = await gateway().get(`heylinds.${BASE}`, "/a/b.html?x=1&y=%2F");
    expect(res.headers.get("location")).toBe(`//${projectHost(7)}/a/b.html?x=1&y=%2F`);
  });

  it("lets a shared cache hold the redirect for 30 s and a browser not at all, so a repoint shows within a minute", async () => {
    vi.useFakeTimers();
    state.records.set("heylinds.eth", record(7));
    const { get } = gateway();
    const first = await get(`heylinds.${BASE}`);
    expect(first.headers.get("cache-control")).toBe("public, max-age=0, s-maxage=30");
    state.records.set("heylinds.eth", record(8));
    expect((await get(`heylinds.${BASE}`)).headers.get("location")).toBe(`//${projectHost(7)}/`);
    vi.advanceTimersByTime(30_001);
    expect((await get(`heylinds.${BASE}`)).headers.get("location")).toBe(`//${projectHost(8)}/`);
    state.records.delete("heylinds.eth");
    vi.advanceTimersByTime(30_001);
    expect((await get(`heylinds.${BASE}`)).status).toBe(404);
  });

  it("reads the record with the name lowercased, as the host is", async () => {
    state.records.set("heylinds.eth", record(7));
    expect((await gateway().get(`HeyLinds.${BASE}`)).status).toBe(307);
  });

  it("accepts a checksummed org in the record, and judges it as the lowercase org", async () => {
    const checksummed = "0x00000000000000000000000000000000000000A1";
    state.records.set("heylinds.eth", record(7, checksummed));
    const deny = denylistFilter([`org:84532:${ORG}`]);
    expect((await gateway({ filter: deny }).get(`heylinds.${BASE}`)).status).toBe(451);
  });

  it("404s a name with no record, a record that is not a project, and one with a bad checksum, and lets the edge hold it briefly", async () => {
    state.records.set("notaproject.eth", "https://example.com");
    state.records.set("leadingzero.eth", record("07"));
    state.records.set("badsum.eth", record(7, "0x00000000000000000000000000000000000000aA"));
    for (const name of ["nobody", "notaproject", "leadingzero", "badsum"]) {
      const res = await gateway().get(`${name}.${BASE}`);
      expect(res.status, name).toBe(404);
      expect(res.headers.get("cache-control"), name).toMatch(/s-maxage=30\b/);
    }
    expect(state.projectReads).toEqual([]);
  });

  it("remembers a record (and its absence) instead of reading it on every request", async () => {
    state.records.set("heylinds.eth", record(7));
    const { get } = gateway();
    await get(`heylinds.${BASE}`);
    await get(`heylinds.${BASE}`, "/about.html");
    await get(`nobody.${BASE}`);
    await get(`nobody.${BASE}`);
    expect(state.recordReads).toBe(2);
  });

  it("is a retryable 503, never a 404, when the ENS chain cannot be read", async () => {
    state.recordError = Object.assign(new Error("fetch failed"), { name: "HttpRequestError" });
    const res = await gateway().get(`heylinds.${BASE}`);
    expect(res.status).toBe(503);
    expect(res.headers.get("cache-control")).toBe("no-store");
  });

  it("404s a project on a chain this gateway does not serve", async () => {
    state.records.set("heylinds.eth", record(7, ORG, 8453));
    expect((await gateway().get(`heylinds.${BASE}`)).status).toBe(404);
  });

  it("404s a token id no project host can spell", async () => {
    state.records.set("heylinds.eth", record("12345678901"));
    expect((await gateway().get(`heylinds.${BASE}`)).status).toBe(404);
  });

  it("does not parse names at all unless ENS is enabled", async () => {
    state.records.set("heylinds.eth", record(7));
    const { get } = gateway({ hostMode: { baseHost: BASE } });
    expect((await get(`heylinds.${BASE}`)).status).toBe(404);
    expect(state.recordReads).toBe(0);
  });

  it("never reads a name for a host shaped like a project, or one no .eth name can be", async () => {
    const { get } = gateway();
    await get(`84532-${ORG.slice(2)}-1.${BASE}`);
    for (const label of ["xn--bcher-kva", "-lead", "trail-", "under_score", "a.b"]) {
      expect((await get(`${label}.${BASE}`)).status, label).toBe(404);
    }
    expect(state.recordReads).toBe(0);
  });

  it("refuses to start when the ENS chain is not served", () => {
    expect(() => createGateway({ chains: [base], hostMode: { baseHost: BASE, ens: { chainId: 1 } } })).toThrow(/not among the chains/);
  });
});

describe("ENS short links and the filter", () => {
  it("asks the filter with the name, the project it points at and that project's org, all at once", async () => {
    state.records.set("heylinds.eth", record(7));
    const seen: string[][] = [];
    const filter: Filter = ({ subjects }) => (seen.push(subjects), { allow: true });
    await gateway({ filter }).get(`heylinds.${BASE}`);
    expect(seen).toEqual([[ensSubject(1, "heylinds.eth"), `project:84532:${ORG}:7`, `org:84532:${ORG}`]]);
  });

  it("does not redirect a denied name, nor any name to a denied project", async () => {
    state.records.set("heylinds.eth", record(7));
    state.records.set("other.eth", record(7));
    expect((await gateway({ filter: denylistFilter(["ens:1:heylinds.eth"]) }).get(`heylinds.${BASE}`)).status).toBe(451);
    const project = denylistFilter([`project:84532:${ORG}:7`]);
    expect((await gateway({ filter: project }).get(`other.${BASE}`)).status).toBe(451);
  });

  it("redirects only to what an org or project allowlist admits", async () => {
    state.records.set("heylinds.eth", record(7));
    expect((await gateway({ filter: orgAllowlistFilter([ORG]) }).get(`heylinds.${BASE}`)).status).toBe(307);
    expect((await gateway({ filter: orgAllowlistFilter(["0x00000000000000000000000000000000000000b9"]) }).get(`heylinds.${BASE}`)).status).toBe(451);
    expect((await gateway({ filter: allowlistFilter([`project:84532:${ORG}:7`]) }).get(`heylinds.${BASE}`)).status).toBe(307);
  });

  it("validates ens: subjects as strictly as the hosts they come from", () => {
    expect(isValidSubject("ens:1:heylinds.eth")).toBe(true);
    expect(isValidSubject("ens:1:my-project.tinyuri.eth")).toBe(true);
    expect(parseSubject(" ENS:1:HeyLinds.eth ")).toBe("ens:1:heylinds.eth");
    for (const bad of [
      "ens:heylinds.eth",
      "ens:01:heylinds.eth",
      "ens:1:a.sub.heylinds.eth",
      "ens:1:heylinds.xyz",
      "ens:1:-a.eth",
      "ens:1:xn--a.eth",
      "ens:1:.eth",
      "ens:1:xn--a.tinyuri.eth",
      "ens:1:a.xn--b.eth",
      "ens:1:.tinyuri.eth",
    ]) {
      expect(isValidSubject(bad), bad).toBe(false);
    }
  });
});

describe("ENS short links under a listed parent", () => {
  const withParents = (extra: Partial<Parameters<typeof createGateway>[0]> = {}) =>
    gateway({ hostMode: { baseHost: BASE, ens: { chainId: 1, parents: ["tinyuri"] } }, ...extra });

  it("redirects <label>.<parent> through <label>.<parent>.eth's record, path and query kept", async () => {
    state.records.set("my-project.tinyuri.eth", record(7));
    const { get, errors } = withParents();
    const res = await get(`my-project.tinyuri.${BASE}`, "/a.html?x=1");
    expect(errors).toEqual([]);
    expect(res.status).toBe(307);
    expect(res.headers.get("location")).toBe(`//${projectHost(7)}/a.html?x=1`);
    expect(res.headers.get("cache-control")).toBe("public, max-age=0, s-maxage=30");
    expect(state.projectReads).toEqual([]);
  });

  it("still answers the parent itself as a .eth short link", async () => {
    state.records.set("tinyuri.eth", record(9));
    expect((await withParents().get(`tinyuri.${BASE}`)).headers.get("location")).toBe(`//${projectHost(9)}/`);
  });

  it("404s an unlisted parent, a deeper name and a subname with no record, reading only the last", async () => {
    const { get } = withParents();
    expect((await get(`my-project.other.${BASE}`)).status).toBe(404);
    expect((await get(`a.my-project.tinyuri.${BASE}`)).status).toBe(404);
    expect(state.recordReads).toBe(0);
    const res = await get(`nobody.tinyuri.${BASE}`);
    expect(res.status).toBe(404);
    expect(res.headers.get("cache-control")).toMatch(/s-maxage=30\b/);
    expect(state.recordReads).toBe(1);
  });

  it("parses no subname when no parent is listed", async () => {
    state.records.set("my-project.tinyuri.eth", record(7));
    expect((await gateway().get(`my-project.tinyuri.${BASE}`)).status).toBe(404);
    expect(state.recordReads).toBe(0);
  });

  it("asks the filter with the full name, and a deny line takes one subname down", async () => {
    state.records.set("my-project.tinyuri.eth", record(7));
    const seen: string[][] = [];
    await withParents({ filter: ({ subjects }) => (seen.push(subjects), { allow: true }) }).get(`my-project.tinyuri.${BASE}`);
    expect(seen).toEqual([[ensSubject(1, "my-project.tinyuri.eth"), `project:84532:${ORG}:7`, `org:84532:${ORG}`]]);
    const deny = denylistFilter(["ens:1:my-project.tinyuri.eth"]);
    expect((await withParents({ filter: deny }).get(`my-project.tinyuri.${BASE}`)).status).toBe(451);
  });

  it("refuses to start with a parent that is not one label", () => {
    for (const parent of ["tinyuri.eth", "a.b", "-a", "", "Tiny"]) {
      expect(
        () => createGateway({ chains: [base, ens], hostMode: { baseHost: BASE, ens: { chainId: 1, parents: [parent] } } }),
        parent,
      ).toThrow(/single labels/);
    }
  });
});

describe("ENS short links under a parent read offchain (pinned CCIP-Read)", () => {
  const PIN = { resolver: "0x00000000000000000000000000000000000000aa", gatewayHost: "ccip.example" } as const;
  const offchainGateway = () =>
    gateway({ hostMode: { baseHost: BASE, ens: { chainId: 1, parents: ["tinyuri", "other"], offchain: { tinyuri: PIN } } } });

  it("pins the read for a subname of that parent only", async () => {
    state.records.set("my-project.tinyuri.eth", record(7));
    state.records.set("my-project.other.eth", record(7));
    state.records.set("heylinds.eth", record(7));
    const { get } = offchainGateway();
    expect((await get(`my-project.tinyuri.${BASE}`)).headers.get("location")).toBe(`//${projectHost(7)}/`);
    expect((await get(`my-project.other.${BASE}`)).status).toBe(307);
    expect((await get(`heylinds.${BASE}`)).status).toBe(307);
    expect(state.readOptions).toEqual([{ offchain: PIN }, {}, {}]);
  });

  it("answers a failed fetch at the pinned gateway with a 503 that is not cached", async () => {
    const { EnsOffchainLookupError } = await import("@artblocks/abxfs-sdk");
    state.recordError = new EnsOffchainLookupError("offchain lookup through ccip.example failed: ccip.example answered 500");
    const { get } = offchainGateway();
    const res = await get(`my-project.tinyuri.${BASE}`);
    expect(res.status).toBe(503);
    expect(res.headers.get("cache-control")).not.toMatch(/s-maxage=[1-9]/);
    state.recordError = null;
    state.records.set("my-project.tinyuri.eth", record(7));
    expect((await get(`my-project.tinyuri.${BASE}`)).status).toBe(307);
    expect(state.recordReads).toBe(2);
  });

  it("refuses an offchain parent that is not listed, or a bad pin", () => {
    const make = (offchain: Record<string, unknown>) => () =>
      createGateway({ chains: [base, ens], hostMode: { baseHost: BASE, ens: { chainId: 1, parents: ["tinyuri"], offchain: offchain as never } } });
    expect(make({ other: PIN })).toThrow(/not in hostMode\.ens\.parents/);
    expect(make({ tinyuri: { ...PIN, gatewayHost: "https://ccip.example" } })).toThrow(/offchain\.tinyuri: .*gatewayHost/);
    expect(make({ tinyuri: { ...PIN, resolver: "0x12" } })).toThrow(/offchain\.tinyuri: .*resolver/);
  });
});
