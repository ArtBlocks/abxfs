import { resolve } from "node:path";
import * as creatorWallet from "@artblocks/abx-creator-wallet";
import {
  ABX_SERVICES_API_KEY_VAR,
  CreatorOperationRecoveryError,
  CreatorSponsorshipBudgetError,
  openSponsoredSession,
  pendingCreatorOperationId,
  readCreatorAccountToken,
  sponsoredPreviewAccount,
  sponsoredWalletAddress,
  type SponsoredSession,
} from "@artblocks/abx-creator-wallet";
import { AbxfsClient, BundleGasLimitError } from "@artblocks/abxfs-sdk";
import { createWalletClient, custom, encodeFunctionData, type Abi, type WalletClient } from "viem";

import { sponsoredBundleGasLimit, sponsoredChainKeys } from "./bundle-gas.js";
import { createClient } from "./client.js";
import type { ChainConfig } from "./config.js";
import type { Report } from "./json-action.js";
import { CliRefusal, registerSecret } from "./redact.js";

// The current dependency also supports signer builds from before this typed refusal existed.
const compatibleCreatorWallet = creatorWallet as typeof creatorWallet & {
  CreatorSponsorshipGasLimitError?: new (gas: bigint) => Error & { gas: bigint; limit: bigint };
};
const SponsorshipGasLimitError = "CreatorSponsorshipGasLimitError" in compatibleCreatorWallet
  ? compatibleCreatorWallet.CreatorSponsorshipGasLimitError
  : undefined;

export function accountEnvPath(): string {
  return resolve(".env");
}

export function creatorToken(): string | undefined {
  const token = readCreatorAccountToken(process.env, accountEnvPath());
  registerSecret(token);
  return token;
}

const budgetWindowMs = 24 * 60 * 60 * 1_000;
const usd = new Intl.NumberFormat("en-US", {
  style: "currency",
  currency: "USD",
  maximumFractionDigits: 6,
});

async function readSponsorshipBudget(chainId: number): Promise<{ remainingMicros: number; checkedAt: string } | null> {
  const chainKey = sponsoredChainKeys.get(chainId);
  if (!chainKey) return null;
  const token = creatorToken();
  if (!token) return null;

  const account = await sponsoredPreviewAccount(chainKey, { env: { [ABX_SERVICES_API_KEY_VAR]: token } }).catch(() => undefined);
  if (!account?.capabilities.sponsorship || !account.capabilities.sponsorshipBudget ||
      !account.capabilities.sponsoredChains.includes(chainId)) return null;

  const snapshot = account.sponsorshipBudget;
  if (!snapshot) return null;
  const age = Date.now() - Date.parse(snapshot.checkedAt);
  if (!Number.isFinite(age) || age < -60_000 || age >= budgetWindowMs) return null;

  const balance = snapshot.balances.find(({ chainIds }) => chainIds.includes(chainId));
  return balance ? { remainingMicros: balance.remainingMicros, checkedAt: snapshot.checkedAt } : null;
}

/** An optional account read for the plan. Signing still enforces budget-backed sponsorship. */
export async function showCreatorSponsorshipPreview(chainId: number, report: Report, dryRun: boolean): Promise<void> {
  const sponsorshipBudget = await readSponsorshipBudget(chainId);
  report({ paymentPolicy: "require-sponsorship", sponsorshipBudget });
  if (dryRun) console.log("Who pays: sponsorship required for every transaction.");
  const amount = sponsorshipBudget
    ? `${usd.format(sponsorshipBudget.remainingMicros / 1_000_000)} USD (checked at ${sponsorshipBudget.checkedAt})`
    : "unknown";
  console.log(`Remaining sponsorship budget: ${amount} · rechecked on submit.`);
}

export interface CreatorWriteWallet extends AsyncDisposable {
  client: AbxfsClient;
  close(): Promise<void>;
}

/** The native provider sees the same creator wallet as ABX. Open its grant lazily after FS review. */
export async function creatorWriteWallet(chain: ChainConfig, operation: "upload" | "update" = "upload"): Promise<CreatorWriteWallet> {
  const chainKey = sponsoredChainKeys.get(chain.chainId);
  if (!chainKey) {
    throw new CliRefusal("Sponsored creator-wallet writes are available on Base, Arbitrum, and their Sepolia testnets.");
  }
  const token = creatorToken();
  if (!token) throw new CliRefusal("Sign in with abxfs auth login to use the creator wallet.");
  // Keep the account credential scoped to the first-party provider.
  const env = { [ABX_SERVICES_API_KEY_VAR]: token };

  const read = createClient(chain);
  const address = await sponsoredWalletAddress(chainKey, { env, requireSponsorshipBudget: true });
  if (await read.publicClient.getChainId() !== chain.chainId) throw new CliRefusal("The FS RPC is on the wrong chain.");
  const bundleGasLimit = sponsoredBundleGasLimit(chain.chainId);
  let session: Promise<SponsoredSession> | undefined;
  let closed = false;
  const walletClient = createWalletClient({
    account: address,
    chain: read.publicClient.chain,
    transport: custom({ async request() {
      throw new CliRefusal("This creator-wallet client supports FS contract writes only.");
    } }, { retryCount: 0 }),
  });
  const writeContract: WalletClient["writeContract"] = async (request) => {
    const sender = typeof request.account === "string" ? request.account : request.account?.address;
    if (closed || (sender && sender.toLowerCase() !== address.toLowerCase()) ||
        (request.chain && request.chain.id !== chain.chainId) || (request.value ?? 0n) !== 0n) {
      throw new CliRefusal("The FS transaction must match the reviewed creator wallet, chain, and zero-value call.");
    }
    const data = encodeFunctionData({
      abi: request.abi as Abi,
      functionName: request.functionName as string,
      args: request.args as readonly unknown[] | undefined,
    });
    const tx = {
      op: `abxfs-${operation}`,
      to: request.address,
      data,
      value: "0x0" as const,
      chainId: chain.chainId,
      summary: "Store ABX FS content or publish the reviewed project",
      fields: {},
    };
    if (bundleGasLimit !== undefined && request.functionName === "multicall") {
      // Use the estimate pinned by the content executor if it has a confirmed dependency block.
      const estimate = request.gas ?? await read.publicClient.estimateGas({ account: address, to: request.address, data });
      if (estimate > bundleGasLimit) {
        const pendingOperationId: (wallet: Parameters<typeof pendingCreatorOperationId>[0], request: typeof tx, command?: string) =>
          ReturnType<typeof pendingCreatorOperationId> = pendingCreatorOperationId;
        const operationId = pendingOperationId(address, tx, "abxfs auth operation");
        if (operationId) {
          throw new CreatorOperationRecoveryError(
            `Check creator-wallet operation ${operationId} with \`abxfs auth operation ${operationId}\` before splitting this bundle.`,
            { operationId, recoveryCommand: "abxfs auth operation" },
          );
        }
        throw new BundleGasLimitError(estimate, BigInt(bundleGasLimit));
      }
    }
    session ??= openSponsoredSession(chainKey, {
      env,
      recoveryCommand: "abxfs auth operation",
      requireSponsorshipBudget: true,
    });
    try {
      const signer = await session;
      if (signer.address.toLowerCase() !== address.toLowerCase()) {
        throw new CliRefusal("The creator wallet changed after review. Review the project write again.");
      }
      const sent = await signer.send(tx, { recover: true });
      return sent.txHash;
    } catch (error) {
      if (error instanceof CreatorSponsorshipBudgetError || error instanceof CreatorOperationRecoveryError) throw error;
      if (request.functionName === "multicall" && SponsorshipGasLimitError && error instanceof SponsorshipGasLimitError) {
        throw new BundleGasLimitError(error.gas, error.limit);
      }
      const message = error instanceof Error ? error.message : "Creator-wallet operation failed.";
      throw new CliRefusal(message);
    }
  };

  const close = async () => {
    if (closed) return;
    closed = true;
    const opened = await session?.catch(() => undefined);
    opened?.close();
  };
  // Pass refusals straight back to FS. A viem transaction error without revert data can be treated
  // as a gas-estimation failure and trigger a bundle split, which is unsafe for an unknown submit.
  return {
    client: new AbxfsClient({ publicClient: read.publicClient, addresses: read.addresses,
      walletClient: { ...walletClient, writeContract } as WalletClient }),
    close,
    [Symbol.asyncDispose]: close,
  };
}
