import { baseSepolia } from "viem/chains";

// A 10M contract estimate leaves 1.9M below the 14.4M bundler cap after the
// shared signer adds its 25% buffer. That remaining room is for UserOperation overhead.
const BASE_SEPOLIA_SPONSORED_BUNDLE_GAS = 10_000_000;

export function sponsoredBundleGasLimit(chainId: number): number | undefined {
  return chainId === baseSepolia.id ? BASE_SEPOLIA_SPONSORED_BUNDLE_GAS : undefined;
}

export function resolveCliBundleGas(chainId: number, requested: number | undefined, sponsored: boolean): number | undefined {
  const limit = sponsored ? sponsoredBundleGasLimit(chainId) : undefined;
  return limit === undefined ? requested : Math.min(requested ?? limit, limit);
}
