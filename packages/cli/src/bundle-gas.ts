import * as creatorWallet from "@artblocks/abx-creator-wallet";
import { arbitrum, arbitrumSepolia, base, baseSepolia } from "viem/chains";

export const sponsoredChainKeys = new Map<number, string>([
  [base.id, "base"],
  [baseSepolia.id, "base-sepolia"],
  [arbitrum.id, "arbitrum"],
  [arbitrumSepolia.id, "arbitrum-sepolia"],
]);

// Older supported versions of the shared signer do not export their planning budget.
// 10M with 25% padding leaves 1.9M for overhead under the assumed bundler ceiling.
const sponsoredCallGasBudget =
  "SPONSORED_CALL_GAS_BUDGET" in creatorWallet && typeof creatorWallet.SPONSORED_CALL_GAS_BUDGET === "number"
    ? creatorWallet.SPONSORED_CALL_GAS_BUDGET
    : 10_000_000;

export function sponsoredBundleGasLimit(chainId: number): number | undefined {
  return sponsoredChainKeys.has(chainId) ? sponsoredCallGasBudget : undefined;
}

export function resolveCliBundleGas(chainId: number, requested: number | undefined, sponsored: boolean): number | undefined {
  const limit = sponsored ? sponsoredBundleGasLimit(chainId) : undefined;
  return limit === undefined ? requested : Math.min(requested ?? limit, limit);
}
