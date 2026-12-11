import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { createPublicClient, createWalletClient, decodeFunctionData, defineChain, encodeFunctionData, http, parseAbi, type Hex } from "viem";
import { arbitrum, arbitrumSepolia, base, baseSepolia, mainnet } from "viem/chains";
import {
  CreatorOperationRecoveryError,
  CreatorSponsorshipBudgetError,
  openSponsoredSession,
  pendingCreatorOperationId,
  sponsoredWalletAddress,
  type SponsoredSession,
} from "@artblocks/abx-creator-wallet";
import { AbxfsClient, BundleGasLimitError, sendBundles } from "@artblocks/abxfs-sdk";
import { ANVIL_POLLING_MS, startAnvilWithAbxfs } from "../../sdk/test/helpers/anvil.js";
import { resolveCliBundleGas } from "../src/bundle-gas.js";
import { createClient } from "../src/client.js";
import { creatorWriteWallet } from "../src/creator-wallet.js";

const { SignerGasLimitError } = vi.hoisted(() => ({
  SignerGasLimitError: class extends Error {
    readonly limit = 12_500_000n;
    constructor(readonly gas: bigint) { super("fresh estimate exceeded sponsorship limit"); }
  },
}));

vi.mock("@artblocks/abx-creator-wallet", async (load) => ({
  ...await load<typeof import("@artblocks/abx-creator-wallet")>(),
  CreatorSponsorshipGasLimitError: SignerGasLimitError,
  openSponsoredSession: vi.fn(),
  pendingCreatorOperationId: vi.fn(),
  sponsoredWalletAddress: vi.fn(),
  readCreatorAccountToken: () => "mock-account-token",
}));
vi.mock("../src/client.js", () => ({ createClient: vi.fn() }));

const address = "0x1111111111111111111111111111111111111111";
const target = "0x2222222222222222222222222222222222222222";
const txHash = `0x${"33".repeat(32)}` as const;
const chain = { chainId: baseSepolia.id, rpcUrl: "https://rpc.example.test" };
const abi = parseAbi(["function multicall(bytes[] data)"]);
const request = { address: target, functionName: "multicall", args: [["0x1234"]], abi } as const;
const read = { chain: baseSepolia, getChainId: async () => baseSepolia.id, estimateGas: async () => 80_000n };

beforeEach(() => {
  vi.mocked(createClient).mockReturnValue({ publicClient: read, addresses: {} } as never);
  vi.mocked(sponsoredWalletAddress).mockResolvedValue(address);
});
afterEach(() => vi.clearAllMocks());

test.each([
  ["base", base],
  ["base-sepolia", baseSepolia],
  ["arbitrum", arbitrum],
  ["arbitrum-sepolia", arbitrumSepolia],
] as const)("uses the approved wallet and opens one session for multiple upload stages on %s", async (key, network) => {
  const publicClient = { ...read, chain: network, getChainId: async () => network.id };
  vi.mocked(createClient).mockReturnValue({ publicClient, addresses: {} } as never);
  const send = vi.fn().mockResolvedValue({ txHash });
  const close = vi.fn();
  vi.mocked(openSponsoredSession).mockResolvedValue({ address, send, close });
  const wallet = await creatorWriteWallet({ ...chain, chainId: network.id });
  expect(wallet.client.walletClient?.account?.address).toBe(address);
  expect(sponsoredWalletAddress).toHaveBeenCalledWith(key, expect.objectContaining({ requireSponsorshipBudget: true }));
  expect(openSponsoredSession).not.toHaveBeenCalled();

  const signer = wallet.client.walletClient!;
  expect(await signer.writeContract({ ...request, account: signer.account!, chain: network })).toBe(txHash);
  expect(await signer.writeContract({ ...request, account: signer.account!, chain: network })).toBe(txHash);

  expect(openSponsoredSession).toHaveBeenCalledTimes(1);
  expect(openSponsoredSession).toHaveBeenCalledWith(key, expect.objectContaining({
    requireSponsorshipBudget: true, recoveryCommand: "abxfs auth operation",
  }));
  expect(send).toHaveBeenCalledWith(expect.objectContaining({
    to: target,
    data: encodeFunctionData(request),
    chainId: network.id,
    value: "0x0",
  }), { recover: true });
  await wallet.close();
  expect(close).toHaveBeenCalledTimes(1);
});

test("labels an update with the reviewed account and releases its one grant", async () => {
  const send = vi.fn().mockResolvedValue({ txHash });
  const close = vi.fn();
  vi.mocked(openSponsoredSession).mockResolvedValue({ address, send, close });
  const wallet = await creatorWriteWallet(chain, "update");
  expect(openSponsoredSession).not.toHaveBeenCalled();
  const signer = wallet.client.walletClient!;
  await signer.writeContract({ ...request, account: signer.account!, chain: baseSepolia });
  expect(send).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({
    op: "abxfs-update", chainId: baseSepolia.id, to: target, value: "0x0", data: encodeFunctionData(request),
  }), { recover: true });
  await wallet[Symbol.asyncDispose]();
  await wallet.close();
  expect(close).toHaveBeenCalledTimes(1);
});

test("refuses Ethereum sponsorship before accessing the provider", async () => {
  await expect(creatorWriteWallet({ ...chain, chainId: mainnet.id })).rejects.toThrow(/Base, Arbitrum, and their Sepolia testnets/);
  expect(sponsoredWalletAddress).not.toHaveBeenCalled();
  expect(openSponsoredSession).not.toHaveBeenCalled();
});

test("refuses an account outside the sponsorship budget before requesting a grant", async () => {
  vi.mocked(sponsoredWalletAddress).mockRejectedValueOnce(new Error("Budgeted ABX sponsorship is not available"));
  await expect(creatorWriteWallet({ ...chain, chainId: arbitrum.id })).rejects.toThrow(/Budgeted ABX sponsorship/);
  expect(openSponsoredSession).not.toHaveBeenCalled();
});

test("returns a sponsorship refusal without wrapping it as a gas failure or retrying the write", async () => {
  const denial = new CreatorSponsorshipBudgetError(10_000, null);
  const send = vi.fn().mockRejectedValue(denial);
  vi.mocked(openSponsoredSession).mockResolvedValue({ address, send, close: vi.fn() });
  const wallet = await creatorWriteWallet(chain);
  const signer = wallet.client.walletClient!;
  await expect(signer.writeContract({ ...request, account: signer.account!, chain: baseSepolia })).rejects.toBe(denial);
  expect(send).toHaveBeenCalledTimes(1);
  await wallet.close();
});

test("passes the operation ID through the FS wallet adapter without initiating another send", async () => {
  const pending = new CreatorOperationRecoveryError("submission uncertain", {
    operationId: "op_test", recoveryCommand: "abxfs auth operation",
  });
  const send = vi.fn().mockRejectedValue(pending);
  vi.mocked(openSponsoredSession).mockResolvedValue({ address, send, close: vi.fn() });
  const wallet = await creatorWriteWallet(chain, "update");
  const signer = wallet.client.walletClient!;
  await expect(signer.writeContract({ ...request, account: signer.account!, chain: baseSepolia })).rejects.toBe(pending);
  expect(send).toHaveBeenCalledExactlyOnceWith(expect.anything(), { recover: true });
  await wallet.close();
});

const sponsoredNetworks = [base, baseSepolia, arbitrum, arbitrumSepolia] as const;

test.each(sponsoredNetworks)("keeps the same creator-wallet planning budget on $name", (network) => {
  expect(resolveCliBundleGas(network.id, undefined, true)).toBe(10_000_000);
  expect(resolveCliBundleGas(network.id, 14_000_000, true)).toBe(10_000_000);
  expect(resolveCliBundleGas(network.id, 6_000_000, true)).toBe(6_000_000);
  expect(resolveCliBundleGas(network.id, 12_000_000, false)).toBe(12_000_000);
  expect(resolveCliBundleGas(mainnet.id, undefined, true)).toBeUndefined();
});

test.each(sponsoredNetworks)("splits an underestimated bundle before opening the signer on $name", async (network) => {
  const calls = ["0x1111", "0x2222"] as const;
  const estimateGas = vi.fn(async ({ data }: { data: Hex }) => {
    const { args } = decodeFunctionData({ abi, data });
    if (args[0].length === 2) {
      expect(openSponsoredSession).not.toHaveBeenCalled();
      return 12_400_000n; // The shared signer's 25% buffer would turn this into 15.5M.
    }
    return 6_200_000n;
  });
  const publicClient = {
    chain: network,
    getChainId: async () => network.id,
    estimateGas,
    simulateContract: async (request: object) => ({ request }),
    waitForTransactionReceipt: async () => ({ status: "success" }),
  };
  vi.mocked(createClient).mockReturnValue({ publicClient, addresses: {} } as never);
  const send = vi.fn().mockResolvedValue({ txHash });
  vi.mocked(openSponsoredSession).mockResolvedValue({ address, send, close: vi.fn() });
  await using wallet = await creatorWriteWallet({ ...chain, chainId: network.id });
  const walletClient = wallet.client.walletClient!;
  await sendBundles({ publicClient: wallet.client.publicClient, walletClient }, [
    { target, estimatedGas: 9_900_000, calls: calls.map(data => ({ target, data, estimatedGas: 4_900_000 })) },
  ], abi);

  expect(estimateGas).toHaveBeenCalledTimes(3);
  expect(send).toHaveBeenCalledTimes(2);
  for (const [index, data] of calls.entries()) {
    expect(send).toHaveBeenNthCalledWith(index + 1, expect.objectContaining({
      data: encodeFunctionData({ ...request, args: [[data]] }),
    }), { recover: true });
  }
});

test("splits when the shared signer obtains a higher estimate before submission", async () => {
  const calls = ["0x1111", "0x2222"] as const;
  const publicClient = {
    ...read,
    simulateContract: async (request: object) => ({ request }),
    waitForTransactionReceipt: async () => ({ status: "success" }),
  };
  vi.mocked(createClient).mockReturnValue({ publicClient, addresses: {} } as never);
  const send = vi.fn().mockRejectedValueOnce(new SignerGasLimitError(15_500_000n)).mockResolvedValue({ txHash });
  vi.mocked(openSponsoredSession).mockResolvedValue({ address, send, close: vi.fn() });
  await using wallet = await creatorWriteWallet(chain);
  await sendBundles({ publicClient: wallet.client.publicClient, walletClient: wallet.client.walletClient! }, [
    { target, estimatedGas: 9_900_000, calls: calls.map(data => ({ target, data, estimatedGas: 4_900_000 })) },
  ], abi);
  expect(send.mock.calls.map(([tx]) => decodeFunctionData({ abi, data: tx.data }).args[0])).toEqual([calls, [calls[0]], [calls[1]]]);
});

test("preserves recovery when an oversized bundle has a saved operation", async () => {
  const operationId = "op_" + "a".repeat(32);
  vi.mocked(pendingCreatorOperationId).mockReturnValueOnce(operationId);
  await using wallet = await creatorWriteWallet(chain);
  await expect(wallet.client.walletClient!.writeContract({
    ...request, account: address, chain: baseSepolia, gas: 12_400_000n,
  })).rejects.toMatchObject({
    name: "CreatorOperationRecoveryError",
    recovery: { operationId, recoveryCommand: "abxfs auth operation" },
  });
  expect(openSponsoredSession).not.toHaveBeenCalled();
});

test("refuses a single oversized content call without opening a session", async () => {
  await using wallet = await creatorWriteWallet(chain);
  await expect(wallet.client.walletClient!.writeContract({
    ...request, account: address, chain: baseSepolia, gas: 12_160_000n,
  })).rejects.toBeInstanceOf(BundleGasLimitError);
  expect(openSponsoredSession).not.toHaveBeenCalled();
});

test("resumes an on-chain upload after the creator-wallet sponsorship budget denies a stage", async () => {
  const anvil = await startAnvilWithAbxfs({ anvilArgs: ["--chain-id", String(baseSepolia.id)] });
  try {
    const localTestnet = defineChain({
      id: baseSepolia.id,
      name: "Local Base Sepolia",
      nativeCurrency: baseSepolia.nativeCurrency,
      rpcUrls: { default: { http: [anvil.rpcUrl] } },
    });
    const connection = { chain: localTestnet, transport: http(), pollingInterval: ANVIL_POLLING_MS };
    const publicClient = createPublicClient(connection);
    const walletClient = createWalletClient({ ...connection, account: anvil.account });
    vi.mocked(createClient).mockReturnValue(new AbxfsClient({ publicClient, addresses: anvil.addresses }));
    vi.mocked(sponsoredWalletAddress).mockResolvedValue(anvil.account.address);

    const denial = new CreatorSponsorshipBudgetError(10_000, null);
    const relay: SponsoredSession["send"] = async (tx) => {
      const txHash = await walletClient.sendTransaction({ to: tx.to, data: tx.data, value: BigInt(tx.value) });
      const receipt = await publicClient.waitForTransactionReceipt({ hash: txHash });
      return { txHash, receipt, paymentMode: "sponsored" };
    };
    const firstSend = vi.fn(relay).mockImplementationOnce(relay).mockRejectedValue(denial);
    const resumeSend = vi.fn(relay);
    const close = vi.fn();
    vi.mocked(openSponsoredSession)
      .mockResolvedValueOnce({ address: anvil.account.address, send: firstSend, close })
      .mockResolvedValueOnce({ address: anvil.account.address, send: resumeSend, close });

    const bytes = new TextEncoder().encode("<h1>Creator wallet upload resumed</h1>");
    const file = { path: "pilot.html", bytes, mimeType: "text/html" };
    const opts = { maxBundleGas: 1 };
    const localChain = { ...chain, rpcUrl: anvil.rpcUrl };
    const first = await creatorWriteWallet(localChain);
    const reviewed = await first.client.uploadFile(file, { ...opts, dryRun: true });
    expect(openSponsoredSession).not.toHaveBeenCalled();
    try {
      await expect(first.client.uploadFile(file, opts)).rejects.toBe(denial);
    } finally {
      await first.close();
    }
    expect(firstSend).toHaveBeenCalledTimes(2);
    expect((await firstSend.mock.results[0]!.value).receipt.status).toBe("success");

    const resumed = await creatorWriteWallet(localChain);
    try {
      const result = await resumed.client.uploadFile(file, opts);
      expect(result.rootCid).toBe(reviewed.rootCid);
      expect(result.txHashes.length).toBeGreaterThan(0);
      expect(resumeSend).toHaveBeenCalledTimes(result.txHashes.length);
      const [{ to, data }] = firstSend.mock.calls[0]!;
      expect(resumeSend).not.toHaveBeenCalledWith(expect.objectContaining({ to, data }));
      expect((await resumed.client.readFile(result.rootCid)).bytes).toEqual(bytes);
      expect((await resumed.client.uploadFile(file, opts)).txHashes).toEqual([]);
      expect(resumeSend).toHaveBeenCalledTimes(result.txHashes.length);
    } finally {
      await resumed.close();
    }
    expect(openSponsoredSession).toHaveBeenCalledTimes(2);
    expect(close).toHaveBeenCalledTimes(2);
  } finally {
    await anvil.stop();
  }
});
