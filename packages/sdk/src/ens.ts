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
 */
import { createPublicClient, custom, isAddress, type Address, type PublicClient } from "viem";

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
 * A name's `io.abx.fs` record, as a gateway reads it (CCIP-Read off), or null when the name has no resolver or no
 * record. `name` must already be ENSIP-15 normalized. Throws on a failed RPC call, never returns null for one.
 */
export async function readEnsProjectRecord(client: PublicClient, name: string): Promise<string | null> {
  const value = await ensReader(client).getEnsText({ name, key: ENS_PROJECT_RECORD_KEY });
  return value === null || value === "" ? null : value;
}

/** {@link readEnsProjectRecord} and the project it names (null when the record is missing or not a project). */
export async function readEnsProject(
  client: PublicClient,
  name: string,
): Promise<{ record: string | null; target: EnsProjectTarget | null }> {
  const record = await readEnsProjectRecord(client, name);
  return { record, target: parseEnsProjectRecord(record) };
}
