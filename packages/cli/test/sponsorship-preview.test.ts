import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { ACCOUNT, mockClient } from "./helpers/mock-client.js";

const h = vi.hoisted(() => ({
  account: vi.fn(),
  createClient: vi.fn(),
  createOrgClient: vi.fn(),
  openSession: vi.fn(),
  resolveWallet: vi.fn(),
}));

vi.mock("@artblocks/abx-creator-wallet", async (load) => ({
  ...await load<typeof import("@artblocks/abx-creator-wallet")>(),
  readCreatorAccountToken: () => "test-only-account-token",
  sponsoredPreviewAccount: h.account,
  sponsoredWalletAddress: h.resolveWallet,
  openSponsoredSession: h.openSession,
}));
vi.mock("../src/client.js", () => ({ createClient: h.createClient, createOrgClient: h.createOrgClient }));

import { uploadCommand } from "../src/commands/upload.js";
import { updateCommand } from "../src/commands/update.js";

const ORG = "0x00000000000000000000000000000000000000a1";
const chainId = 84532;
let directory: string;
let checkedAt: string;
let originalExitCode: typeof process.exitCode;

beforeEach(() => {
  vi.resetAllMocks();
  directory = mkdtempSync(join(tmpdir(), "abxfs-sponsorship-preview-"));
  writeFileSync(join(directory, "index.html"), "<p>preview</p>");
  checkedAt = new Date().toISOString();
  originalExitCode = process.exitCode;
  vi.stubEnv("ABXFS_CONFIG", join(directory, "missing.json"));
  vi.stubEnv("ABXFS_CHAIN", "base-sepolia");
  vi.spyOn(console, "log").mockImplementation(() => {});
  vi.spyOn(console, "error").mockImplementation(() => {});
  const client = mockClient({ readTokenLinks: async () => ({}) });
  h.createClient.mockReturnValue({ ...client, resolveOrg: async () => client });
  h.createOrgClient.mockResolvedValue(client);
});

afterEach(() => {
  rmSync(directory, { recursive: true, force: true });
  vi.unstubAllEnvs();
  vi.restoreAllMocks();
  process.exitCode = originalExitCode;
});

async function preview(command: "upload" | "update", embedded = true) {
  const commandArgs = command === "update" ? ["--project-id", "3", "--org", ORG] : [];
  const program = command === "update" ? updateCommand() : uploadCommand();
  await program.parseAsync([directory, "--dry-run", "--json", ...commandArgs, ...(embedded ? ["--embedded"] : [])],
    { from: "user" });
  const stdout = vi.mocked(console.log).mock.calls;
  expect(stdout).toHaveLength(1);
  return { json: JSON.parse(String(stdout[0]?.[0])), stderr: vi.mocked(console.error).mock.calls.flat().join(" ") };
}

function mockBudget(remainingMicros: number, timestamp = checkedAt, balanceChain = chainId) {
  h.account.mockResolvedValue({
    accountId: "test-account",
    emailVerified: true,
    wallet: { address: ACCOUNT, provider: "privy", providerAppId: "test" },
    capabilities: { wallet: true, sponsorship: true, sponsoredChains: [chainId], sponsorshipBudget: true, selfPayment: true },
    sponsorshipBudget: { checkedAt: timestamp, balances: [{ chainIds: [balanceChain], remainingMicros }] },
  });
}

test.each(["upload", "update"] as const)("%s previews the payer and chain budget without requesting a signer", async (command) => {
  mockBudget(1_250_001);
  const { json, stderr } = await preview(command);
  expect(json).toMatchObject({
    ok: true, dryRun: true, outcome: "planned", chainId, paymentPolicy: "require-sponsorship",
    sponsorshipBudget: { remainingMicros: 1_250_001, checkedAt },
    feeQuote: { status: "unavailable", reason: "price-not-queried" },
  });
  expect(stderr).toContain("without looking up the gas price");
  expect(stderr).toContain("Who pays: sponsorship required");
  expect(stderr).toContain("$1.250001 USD");
  expect(stderr).toContain(checkedAt);
  expect(h.account).toHaveBeenCalledExactlyOnceWith("base-sepolia", expect.anything());
  expect(h.resolveWallet).not.toHaveBeenCalled();
  expect(h.openSession).not.toHaveBeenCalled();
});

test("reports an empty budget distinctly from an unavailable reading", async () => {
  mockBudget(0);
  const { json, stderr } = await preview("update");
  expect(json.sponsorshipBudget).toEqual({ remainingMicros: 0, checkedAt });
  expect(stderr).toContain("$0.00 USD");
});

test.each(["stale", "another chain", "offline"] as const)("keeps planning when the budget is %s", async (condition) => {
  if (condition === "offline") h.account.mockRejectedValue(new Error("account endpoint unavailable"));
  else if (condition === "stale") mockBudget(50, new Date(Date.now() - 25 * 60 * 60 * 1_000).toISOString());
  else mockBudget(50, checkedAt, 8453);

  const { json, stderr } = await preview("upload");
  expect(json).toMatchObject({ ok: true, outcome: "planned", sponsorshipBudget: null });
  expect(stderr).toContain("Remaining sponsorship budget: unknown");
  expect(stderr).not.toContain("account endpoint unavailable");
  expect(h.openSession).not.toHaveBeenCalled();
});

test("an upload preview with the default signing lane does not fetch an account budget", async () => {
  const { json } = await preview("upload", false);
  expect(json.ok).toBe(true);
  expect(json).not.toHaveProperty("sponsorshipBudget");
  expect(h.account).not.toHaveBeenCalled();
});
