/**
 * Pinned CCIP-Read for ENS short links: a parent whose subnames live on an L2 is read through one gateway, and only
 * for lookups its own resolver raises. The RPC plays the Universal Resolver (an `OffchainLookup` through viem's local
 * batch gateway, then the callback), so the lookup viem hands the pinned request is the real one.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  createPublicClient,
  custom,
  decodeAbiParameters,
  encodeAbiParameters,
  encodeErrorResult,
  encodeFunctionData,
  encodeFunctionResult,
  offchainLookupAbiItem,
  parseAbi,
  type Address,
  type Hex,
  type PublicClient,
} from "viem";
import { mainnet } from "viem/chains";

import { assertEnsOffchainPin, EnsOffchainLookupError, readEnsProjectRecord, type EnsOffchainPin } from "../src/ens.js";

const RESOLVER = "0x00000000000000000000000000000000000000aa" as Address;
const OTHER = "0x00000000000000000000000000000000000000bb" as Address;
const PIN: EnsOffchainPin = { resolver: RESOLVER, gatewayHost: "ccip.example" };
const RECORD = "eip155:8453/erc721:0x00000000000000000000000000000000000000a1/3";
const CALLBACK = "0x12345678";
const batchAbi = parseAbi(["function query((address sender, string[] urls, bytes data)[]) returns (bool[] failures, bytes[] responses)"]);
const urAbi = parseAbi(["function resolveWithGateways(bytes name, bytes data, string[] gateways) returns (bytes, address)", "error ResolverError(bytes)"]);

const chain = vi.hoisted(() => ({ sender: "" as string, urls: [] as string[] }));

function client(): PublicClient {
  return createPublicClient({
    chain: mainnet,
    transport: custom({
      async request({ method, params }: { method: string; params: [{ to: Address; data: Hex }] }) {
        if (method !== "eth_call") throw new Error(`unexpected ${method}`);
        const { to, data } = params[0];
        if (data.startsWith(CALLBACK)) {
          const [batch] = decodeAbiParameters([{ type: "bytes" }, { type: "bytes" }], `0x${data.slice(10)}`);
          const [failures, responses] = decodeAbiParameters(
            [{ type: "bool[]" }, { type: "bytes[]" }],
            batch,
          ) as unknown as [boolean[], Hex[]];
          if (failures[0]) throw Object.assign(new Error("execution reverted"), { code: 3, data: encodeErrorResult({ abi: urAbi, errorName: "ResolverError", args: [responses[0]!] }) });
          return encodeFunctionResult({ abi: urAbi, functionName: "resolveWithGateways", result: [responses[0]!, RESOLVER] });
        }
        const inner = encodeFunctionData({ abi: batchAbi, functionName: "query", args: [[{ sender: chain.sender as Address, urls: chain.urls, data: "0xfeed" }]] });
        throw Object.assign(new Error("execution reverted"), {
          code: 3,
          data: encodeErrorResult({ abi: [offchainLookupAbiItem], errorName: "OffchainLookup", args: [to, ["x-batch-gateway:true"], inner, CALLBACK, "0x"] }),
        });
      },
    }, { retryCount: 0 }),
  }) as PublicClient;
}

const answer = (value: string) => encodeAbiParameters([{ type: "string" }], [value]);
const fetchMock = vi.fn<typeof fetch>();

beforeEach(() => {
  chain.sender = RESOLVER;
  chain.urls = ["https://ccip.example/lookup"];
  fetchMock.mockReset();
  fetchMock.mockImplementation(async () => Response.json({ data: answer(RECORD) }));
  vi.stubGlobal("fetch", fetchMock);
});
afterEach(() => vi.unstubAllGlobals());

describe("pinned offchain reads", () => {
  it("follows a lookup from the pinned resolver to the pinned gateway (POST, redirects refused)", async () => {
    expect(await readEnsProjectRecord(client(), "my-project.tinyuri.eth", { offchain: PIN })).toBe(RECORD);
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(String(url)).toBe("https://ccip.example/lookup");
    expect(init).toMatchObject({ method: "POST", redirect: "error" });
    expect(JSON.parse(String(init!.body))).toEqual({ data: "0xfeed", sender: RESOLVER });
  });

  it("uses GET for a {sender}/{data} template", async () => {
    chain.urls = ["https://ccip.example/{sender}/{data}.json"];
    expect(await readEnsProjectRecord(client(), "a.tinyuri.eth", { offchain: PIN })).toBe(RECORD);
    const [url, init] = fetchMock.mock.calls[0]!;
    expect(String(url)).toBe(`https://ccip.example/${RESOLVER}/0xfeed.json`);
    expect(init).toMatchObject({ method: "GET" });
  });

  it("refuses a lookup from any other resolver without fetching (no record)", async () => {
    chain.sender = OTHER;
    expect(await readEnsProjectRecord(client(), "a.tinyuri.eth", { offchain: PIN })).toBeNull();
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("fetches nothing but https on the pinned host", async () => {
    for (const urls of [["http://ccip.example/x"], ["https://evil.example/x"], ["https://ccip.example.evil.example/x"], [["https://", "u:p", "@ccip.example/x"].join("")], ["https://ccip.example:8443/x"], ["not a url"]]) {
      chain.urls = urls;
      expect(await readEnsProjectRecord(client(), "a.tinyuri.eth", { offchain: PIN }), urls[0]).toBeNull();
    }
    expect(fetchMock).not.toHaveBeenCalled();
    chain.urls = ["https://evil.example/x", "https://ccip.example/x"];
    expect(await readEnsProjectRecord(client(), "a.tinyuri.eth", { offchain: PIN })).toBe(RECORD);
    expect(fetchMock.mock.calls.map(([u]) => String(u))).toEqual(["https://ccip.example/x"]);
  });

  it("throws, rather than reading as no record, when the pinned gateway fails", async () => {
    for (const fail of [
      async () => new Response("nope", { status: 500 }),
      async () => Response.json({ data: "not hex" }),
      async () => new Response("x".repeat((1 << 20) + 1)),
      async () => {
        throw new TypeError("fetch failed");
      },
    ]) {
      fetchMock.mockImplementationOnce(fail);
      await expect(readEnsProjectRecord(client(), "a.tinyuri.eth", { offchain: PIN })).rejects.toBeInstanceOf(EnsOffchainLookupError);
    }
  });

  it("never fetches without a pin (CCIP-Read stays off)", async () => {
    await readEnsProjectRecord(client(), "a.tinyuri.eth").catch(() => null);
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("matches a lookup URL that spells out :443 to the pin without it", async () => {
    chain.urls = ["https://ccip.example:443/x"];
    expect(await readEnsProjectRecord(client(), "a.tinyuri.eth", { offchain: PIN })).toBe(RECORD);
    expect(fetchMock).toHaveBeenCalledTimes(1);
  });

  it("validates the pin", () => {
    assertEnsOffchainPin(PIN);
    for (const gatewayHost of ["ccip.example:8443", "ccip.example:65535", "127.0.0.1"]) assertEnsOffchainPin({ resolver: RESOLVER, gatewayHost });
    for (const gatewayHost of [
      "",
      "CCIP.example",
      "https://ccip.example",
      "ccip.example/",
      "ccip.example:0",
      "ccip.example:65536",
      "ccip.example:70000",
      "-a.example",
      // Spellings URL.host rewrites, which would then match no lookup.
      "ccip.example:443",
      "0x7f.1",
      "010.0.0.1",
      "1.2.3",
    ]) {
      expect(() => assertEnsOffchainPin({ resolver: RESOLVER, gatewayHost }), gatewayHost).toThrow(/gatewayHost/);
    }
    expect(() => assertEnsOffchainPin({ resolver: "0x12" as Address, gatewayHost: "ccip.example" })).toThrow(/resolver/);
  });
});
