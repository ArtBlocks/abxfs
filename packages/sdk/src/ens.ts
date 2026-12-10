/**
 * ENS short links: an ENS name points at a project with ONE text record.
 *
 *     key    io.abx.fs
 *     value  eip155:<chain id>/erc721:<org>/<token id>         a CAIP-19 asset id
 *
 * A gateway with ENS enabled redirects `https://<label>.<content domain>/` to the project `<label>.eth` names, at its
 * latest version (a record cannot pin one). The record is the whole link: whoever can set the name's records decides
 * where it points, and nothing on the ABX FS side records, approves or indexes it. ABX FS does not write records:
 * the name's owner sets this one in the ENS app or any tool that writes ENS records.
 *
 * A subname links the same way: `my-project.tinyuri.eth` with its own `io.abx.fs` record (on ENSv2, a record written
 * for the full name on the parent's resolver). A gateway that lists `tinyuri` as a parent serves it at
 * `https://my-project.tinyuri.<content domain>/`.
 *
 * Reads go through the ENS Universal Resolver with CCIP-Read OFF, so a name resolves only from chain state: an offchain
 * resolver would otherwise make every request fetch from a URL the name's owner chooses. The name's chain is the ENS
 * deployment's (Ethereum or its testnet); the project's chain is whatever the record says.
 *
 * The one exception is a read the caller pins ({@link EnsOffchainPin}): a parent whose subnames live on an L2 (Base,
 * say) is read through ONE gateway the caller names, and only when the lookup comes from the one resolver the caller
 * names. Nothing a name's owner sets can choose another URL.
 */
import { createPublicClient, custom, isAddress, isAddressEqual, isHex, type Address, type Hex, type PublicClient } from "viem";

/** The text record a name's link lives in (reverse-DNS, as ENSIP-5 asks of service-specific keys). */
export const ENS_PROJECT_RECORD_KEY = "io.abx.fs";

export interface EnsProjectTarget {
  chainId: number;
  /** Lowercase. */
  org: Address;
  tokenId: bigint;
}

const MAX_UINT256 = 2n ** 256n - 1n;
const RECORD = /^eip155:([1-9][0-9]{0,9})\/erc721:(0x[0-9a-fA-F]{40})\/(0|[1-9][0-9]{0,77})$/;

/** The record value for a project: `eip155:8453/erc721:0xfe83…d96b/0`. The address is written lowercase. */
export function formatEnsProjectRecord(target: { chainId: number; org: Address | string; tokenId: bigint | number }): string {
  const org = String(target.org).toLowerCase();
  if (!/^0x[0-9a-f]{40}$/.test(org)) throw new Error(`not an org address: ${String(target.org)}`);
  if (!Number.isSafeInteger(target.chainId) || target.chainId < 1 || String(target.chainId).length > 10) {
    throw new Error(`chain id out of range: ${target.chainId}`);
  }
  const id = BigInt(target.tokenId);
  if (id < 0n || id > MAX_UINT256) throw new Error(`token id out of range: ${target.tokenId}`);
  return `eip155:${target.chainId}/erc721:${org}/${id}`;
}

/**
 * The project a record value names, or null for anything else: an empty or missing record, another namespace or asset
 * type, leading zeros, whitespace, a mixed-case address whose EIP-55 checksum is wrong. The address may be lowercase or
 * checksummed (a value pasted from an explorer); it is returned lowercase, so the filter subjects built from it are one
 * string per org whichever way the record spells it.
 */
export function parseEnsProjectRecord(value: string | null | undefined): EnsProjectTarget | null {
  if (typeof value !== "string") return null;
  const m = RECORD.exec(value);
  if (!m) return null;
  const chainId = Number(m[1]);
  if (!Number.isSafeInteger(chainId)) return null;
  if (!isAddress(m[2]!)) return null;
  const tokenId = BigInt(m[3]!);
  if (tokenId > MAX_UINT256) return null;
  return { chainId, org: m[2]!.toLowerCase() as Address, tokenId };
}

const readers = new WeakMap<object, PublicClient>();

/** The same client with CCIP-Read off: requests still go through `client`'s own transport (its batching and checks). */
function ensReader(client: PublicClient): PublicClient {
  let reader = readers.get(client);
  if (!reader) {
    reader = createPublicClient({
      ...(client.chain ? { chain: client.chain } : {}),
      transport: custom({ request: (args) => client.request(args as never) }, { retryCount: 0 }),
      ccipRead: false,
    }) as PublicClient;
    readers.set(client, reader);
  }
  return reader;
}

/**
 * The one place a pinned read may fetch from: an EIP-3668 (CCIP-Read) lookup is followed only when the resolver that
 * raised it is `resolver`, and only to a URL of its own that is `https://<gatewayHost>/…`.
 */
export interface EnsOffchainPin {
  /** The parent's resolver, the only `OffchainLookup` sender followed. */
  resolver: Address;
  /** `host[:port]`, lowercase: the only gateway fetched from, over https, with redirects refused. */
  gatewayHost: string;
}

/** A pinned offchain lookup reached its gateway and failed (unreachable, an error status, a malformed answer). */
export class EnsOffchainLookupError extends Error {
  constructor(message: string, options?: { cause?: unknown }) {
    super(message, options);
    this.name = "EnsOffchainLookupError";
  }
}

const GATEWAY_HOST = /^(?=.{1,253}(?::|$))[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*(?::[1-9][0-9]{0,4})?$/;

function urlHost(host: string): string | null {
  try {
    return new URL(`https://${host}/`).host;
  } catch {
    return null;
  }
}

/**
 * Throws unless `pin` is a resolver address and a lowercase `host[:port]` spelled exactly as `URL.host` spells it:
 * lookups are matched on `URL.host`, which drops `:443` and rewrites IPv4 shorthand (`0x7f.1` is `127.0.0.1`), so any
 * other spelling would start and then match no lookup.
 */
export function assertEnsOffchainPin(pin: EnsOffchainPin): void {
  if (typeof pin?.resolver !== "string" || !isAddress(pin.resolver, { strict: false })) {
    throw new Error(`EnsOffchainPin.resolver is not an address: ${JSON.stringify(pin?.resolver)}`);
  }
  if (typeof pin.gatewayHost !== "string" || !GATEWAY_HOST.test(pin.gatewayHost) || urlHost(pin.gatewayHost) !== pin.gatewayHost) {
    throw new Error(
      `EnsOffchainPin.gatewayHost must be a lowercase host[:port] as a URL spells it, such as ccip.example (no :443), got ${JSON.stringify(pin.gatewayHost)}`,
    );
  }
}

const CCIP_TIMEOUT_MS = 10_000;
const CCIP_MAX_RESPONSE_BYTES = 1 << 20;

async function readCapped(response: Response, max: number): Promise<string> {
  const reader = response.body?.getReader();
  if (!reader) return "";
  const parts: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel();
      throw new Error(`answer is over ${max} bytes`);
    }
    parts.push(value);
  }
  const all = new Uint8Array(size);
  let at = 0;
  for (const p of parts) {
    all.set(p, at);
    at += p.byteLength;
  }
  return new TextDecoder().decode(all);
}

/**
 * The `ccipRead.request` of a pinned read. A lookup from another sender, or with no URL on the pinned host, is refused
 * without fetching anything (the name then reads as having no record). `onFailure` is told when a fetch that WAS made
 * failed, so the caller can tell "the gateway is down" from "no record".
 */
export function pinnedCcipRequest(pin: EnsOffchainPin, onFailure: (err: Error) => void = () => undefined) {
  assertEnsOffchainPin(pin);
  return async ({ data, sender, urls }: { data: Hex; sender: Address; urls: readonly string[] }): Promise<Hex> => {
    if (!isAddressEqual(sender, pin.resolver)) throw new Error(`offchain lookup from ${sender} refused: only ${pin.resolver} is followed`);
    const allowed: { url: URL; get: boolean }[] = [];
    for (const template of urls) {
      let url: URL;
      try {
        url = new URL(template.replace("{sender}", sender.toLowerCase()).replace("{data}", data));
      } catch {
        continue;
      }
      // EIP-3668: a URL with `{data}` is a GET, any other a POST of `{ data, sender }`.
      if (url.protocol === "https:" && url.host === pin.gatewayHost && !url.username && !url.password) allowed.push({ url, get: template.includes("{data}") });
    }
    if (allowed.length === 0) throw new Error(`offchain lookup refused: no https URL on ${pin.gatewayHost}`);
    let failure: Error = new Error("no gateway answered");
    for (const { url, get } of allowed) {
      try {
        const response = await fetch(url, {
          method: get ? "GET" : "POST",
          redirect: "error",
          signal: AbortSignal.timeout(CCIP_TIMEOUT_MS),
          ...(get ? {} : { headers: { "content-type": "application/json" }, body: JSON.stringify({ data, sender: sender.toLowerCase() }) }),
        });
        const body = await readCapped(response, CCIP_MAX_RESPONSE_BYTES);
        if (!response.ok) throw new Error(`${url.host} answered ${response.status}`);
        const result = (JSON.parse(body) as { data?: unknown }).data;
        if (typeof result !== "string" || !isHex(result)) throw new Error(`${url.host} answered no hex data`);
        return result;
      } catch (err) {
        failure = new EnsOffchainLookupError(`offchain lookup through ${url.host} failed: ${err instanceof Error ? err.message : String(err)}`, { cause: err });
      }
    }
    onFailure(failure);
    throw failure;
  };
}

/** Read options: `offchain` follows CCIP-Read for this one read, pinned. */
export interface ReadEnsProjectRecordOptions {
  offchain?: EnsOffchainPin;
}

/**
 * A name's `io.abx.fs` record, as a gateway reads it (CCIP-Read off), or null when the name has no resolver or no
 * record. `name` must already be ENSIP-15 normalized. Throws on a failed RPC call, never returns null for one. With
 * `offchain`, a lookup from the pinned resolver is followed to the pinned gateway, and a failed fetch there throws
 * {@link EnsOffchainLookupError} rather than reading as no record.
 */
export async function readEnsProjectRecord(client: PublicClient, name: string, options: ReadEnsProjectRecordOptions = {}): Promise<string | null> {
  if (!options.offchain) {
    const value = await ensReader(client).getEnsText({ name, key: ENS_PROJECT_RECORD_KEY });
    return value === null || value === "" ? null : value;
  }
  let failed: Error | null = null;
  const reader = createPublicClient({
    ...(client.chain ? { chain: client.chain } : {}),
    transport: custom({ request: (args) => client.request(args as never) }, { retryCount: 0 }),
    ccipRead: { request: pinnedCcipRequest(options.offchain, (err) => (failed = err)) },
  });
  let value: string | null;
  try {
    value = await reader.getEnsText({ name, key: ENS_PROJECT_RECORD_KEY });
  } catch (err) {
    throw failed ?? err;
  }
  if (failed) throw failed;
  return value === null || value === "" ? null : value;
}

/** {@link readEnsProjectRecord} and the project it names (null when the record is missing or not a project). */
export async function readEnsProject(
  client: PublicClient,
  name: string,
  options: ReadEnsProjectRecordOptions = {},
): Promise<{ record: string | null; target: EnsProjectTarget | null }> {
  const record = await readEnsProjectRecord(client, name, options);
  return { record, target: parseEnsProjectRecord(record) };
}
