/**
 * ENS short links: an ENS name points at a project with ONE text record.
 *
 *     key    io.abx.fs
 *     value  eip155:<chain id>/erc721:<org>/<token id>         a CAIP-19 asset id
 *
 * A gateway with ENS enabled serves `https://<label>.<content domain>/` as the project `<label>.eth` names, always its
 * latest version (a record cannot pin one). The record is the whole link: whoever can set the name's records decides
 * where it points, and nothing on the ABX FS side records, approves or indexes it.
 *
 * Reads go through the ENS Universal Resolver with CCIP-Read OFF, so a name resolves only from chain state: an offchain
 * resolver would otherwise make every request fetch from a URL the name's owner chooses. The name's chain is the ENS
 * deployment's (Ethereum or its testnet); the project's chain is whatever the record says.
 */
import {
  createPublicClient,
  custom,
  isAddress,
  parseAbi,
  toHex,
  zeroAddress,
  type Account,
  type Address,
  type Hash,
  type PublicClient,
  type WalletClient,
} from "viem";
import { namehash, packetToBytes } from "viem/ens";

import { assertWalletChain } from "./wallet-chain.js";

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

/** The ENS registry of names not yet migrated to ENSv2: the same address on Ethereum and its ENS testnets. */
export const ENS_V1_REGISTRY: Address = "0x00000000000C2E074eC69A0dFb2997BA6C7d2e1e";

/** ENSv2's text setter, `setText(bytes dnsName, string, string)` (the Permissioned Resolver's). */
const INTERFACE_TEXT_V2 = "0xc7279f88";
/** ENSIP-5 text, which a v1 resolver with `setText(bytes32 node, string, string)` (the Public Resolver) declares. */
const INTERFACE_TEXT_V1 = "0x59d1d43c";

const erc165Abi = parseAbi(["function supportsInterface(bytes4) view returns (bool)"]);
const registryAbi = parseAbi(["function resolver(bytes32 node) view returns (address)"]);
export const ensTextSetterV2Abi = parseAbi(["function setText(bytes name, string key, string value)"]);
export const ensTextSetterV1Abi = parseAbi(["function setText(bytes32 node, string key, string value)"]);

/** The name's resolvers accept neither text setter ABX FS knows: set the record in the ENS app instead. */
export class EnsResolverNotWritableError extends Error {
  constructor(
    readonly ensName: string,
    readonly resolver: Address | null,
  ) {
    super(
      resolver
        ? `${ensName}'s resolver (${resolver}) has neither the ENSv2 nor the v1 text setter: set the ${ENS_PROJECT_RECORD_KEY} record in the ENS app`
        : `${ensName} has no resolver: it is not registered, or its owner has not set one`,
    );
    this.name = "EnsResolverNotWritableError";
  }
}

async function supports(client: PublicClient, address: Address, id: `0x${string}`): Promise<boolean> {
  try {
    return (await client.readContract({ address, abi: erc165Abi, functionName: "supportsInterface", args: [id] })) === true;
  } catch {
    return false;
  }
}

export type EnsTextWrite =
  | {
      version: "v2";
      resolver: Address;
      request: { address: Address; abi: typeof ensTextSetterV2Abi; functionName: "setText"; args: readonly [`0x${string}`, string, string] };
    }
  | {
      version: "v1";
      resolver: Address;
      request: { address: Address; abi: typeof ensTextSetterV1Abi; functionName: "setText"; args: readonly [`0x${string}`, string, string] };
    };

/**
 * Which resolver takes a text write for `name`, and with which setter. ENS asks writers to discover the resolver and
 * check its interface rather than assume one:
 *
 *  - the Universal Resolver's answer, when it declares the ENSv2 setter (a name on ENSv2) or ENSIP-5 text (a v1
 *    resolver it reaches directly);
 *  - otherwise the v1 registry's resolver: a name not yet migrated resolves through a read-only v1 mirror, and its
 *    records are written where they always were.
 *
 * Whether the account may write is the resolver's to say: simulate the request before sending it.
 */
export async function planEnsTextWrite(client: PublicClient, name: string, key: string, value: string): Promise<EnsTextWrite> {
  let found: Address | null = null;
  try {
    found = await client.getEnsResolver({ name });
  } catch {
    found = null;
  }
  if (found && found !== zeroAddress) {
    if (await supports(client, found, INTERFACE_TEXT_V2)) {
      const request = { address: found, abi: ensTextSetterV2Abi, functionName: "setText", args: [toHex(packetToBytes(name)), key, value] } as const;
      return { version: "v2", resolver: found, request };
    }
    if (await supports(client, found, INTERFACE_TEXT_V1)) {
      const request = { address: found, abi: ensTextSetterV1Abi, functionName: "setText", args: [namehash(name), key, value] } as const;
      return { version: "v1", resolver: found, request };
    }
  }
  const legacy = await client.readContract({ address: ENS_V1_REGISTRY, abi: registryAbi, functionName: "resolver", args: [namehash(name)] }).catch(() => zeroAddress);
  if (legacy !== zeroAddress && (await supports(client, legacy, INTERFACE_TEXT_V1))) {
    const request = { address: legacy, abi: ensTextSetterV1Abi, functionName: "setText", args: [namehash(name), key, value] } as const;
    return { version: "v1", resolver: legacy, request };
  }
  throw new EnsResolverNotWritableError(name, found && found !== zeroAddress ? found : null);
}

/**
 * Simulate `write` from `account` and estimate its gas. Throws (nothing sent) when the resolver refuses the account:
 * on ENSv2 it needs `ROLE_SET_TEXT` on the resolver, on v1 it must manage the name.
 */
export async function simulateEnsTextWrite(
  client: PublicClient,
  write: EnsTextWrite,
  account: Account | Address,
): Promise<{ gas: bigint }> {
  await client.simulateContract({ ...write.request, account } as never);
  const gas = await client.estimateContractGas({ ...write.request, account } as never);
  return { gas };
}

/**
 * Send `write` and wait for it to succeed. Refuses a wallet client set up for another chain than `publicClient` reads
 * (`assertWalletChain`): ENS has the same addresses on its testnet.
 */
export async function sendEnsTextWrite(publicClient: PublicClient, walletClient: WalletClient, write: EnsTextWrite): Promise<Hash> {
  assertWalletChain(publicClient, walletClient);
  const account = walletClient.account;
  if (!account) throw new Error("the wallet client has no account");
  const hash = await walletClient.writeContract({ ...write.request, account, chain: walletClient.chain } as never);
  const receipt = await publicClient.waitForTransactionReceipt({ hash });
  if (receipt.status !== "success") throw new Error(`transaction ${hash} reverted`);
  return hash;
}
