import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const ORG = "0x00000000000000000000000000000000000000a1";
const h = vi.hoisted(() => ({
  assertCanPublish: vi.fn(), update: vi.fn(), publishUpdate: vi.fn(), planUpdate: vi.fn(),
  resolveOrg: vi.fn(), close: vi.fn(), creatorWriteWallet: vi.fn(), createOrgClient: vi.fn(),
  showCreatorSponsorshipPreview: vi.fn(),
}));
vi.mock("../src/creator-wallet.js", () => ({
  creatorWriteWallet: h.creatorWriteWallet,
  showCreatorSponsorshipPreview: h.showCreatorSponsorshipPreview,
}));
vi.mock("../src/client.js", () => ({ createOrgClient: h.createOrgClient }));
import { CreatorSponsorshipBudgetError } from "@artblocks/abx-creator-wallet";
import { asAbxfsCid, PublishedPartialError } from "@artblocks/abxfs-sdk";
import * as review from "../src/write-plan.js";
import { updateCommand } from "../src/commands/update.js";
import { mockClient } from "./helpers/mock-client.js";

const saved = { ...process.env };
let dir: string;
const root = asAbxfsCid(`0x${"cd".repeat(32)}`);
const previous = `0x${"ab".repeat(32)}` as const;
const hash = `0x${"01".repeat(32)}` as const;
const files = [
  { path: "index.html", kind: "changed", newCid: root },
  { path: "keep.webp", kind: "unchanged", newCid: previous },
];
const bound = () => mockClient({
  readProject: async () => ({ cid: previous, kind: 1, name: "project" }),
  readTokenLinks: async () => ({}),
  assertCanPublish: h.assertCanPublish, update: h.update, publishUpdate: h.publishUpdate, planUpdate: h.planUpdate,
});
beforeEach(() => {
  dir = mkdtempSync(join(tmpdir(), "abxfs-update-embedded-"));
  writeFileSync(join(dir, "index.html"), "<p>x</p>");
  process.env["ABXFS_CONFIG"] = join(dir, "missing.json");
  process.env["ABXFS_CHAIN"] = "base-sepolia";
  for (const m of Object.values(h)) m.mockReset();
  h.update.mockResolvedValue({ newRootCid: root, txHash: "0x01", versionNumber: 2n });
  h.publishUpdate.mockResolvedValue({ newRootCid: root, publishTxHash: "0x01", versionNumber: 2n });
  h.planUpdate.mockResolvedValue({ applied: { newRootCid: root, emptyDirectories: [], files } });
  h.resolveOrg.mockImplementation(async () => bound());
  h.creatorWriteWallet.mockResolvedValue({ client: { resolveOrg: h.resolveOrg }, [Symbol.asyncDispose]: h.close });
  h.createOrgClient.mockImplementation(async () => bound());
  process.exitCode = 0;
  vi.spyOn(console, "error").mockImplementation(() => {});
  vi.spyOn(console, "log").mockImplementation(() => {});
  vi.spyOn(console, "warn").mockImplementation(() => {});
});
afterEach(() => { rmSync(dir, { recursive: true, force: true }); process.env = { ...saved }; process.exitCode = 0; vi.restoreAllMocks(); });
const run = (...extra: string[]) =>
  updateCommand().parseAsync([dir, "--project-id", "3", "--org", ORG, "--yes", "--json", ...extra], { from: "user" });

describe("update --embedded", () => {
  function output() {
    const calls = vi.mocked(console.log).mock.calls;
    return JSON.parse(String(calls.at(-1)?.[0]));
  }

  it("publishes a replacement and tag through the owner's org-bound wallet", async () => {
    await run("--embedded", "--tag", "release");
    expect(h.creatorWriteWallet).toHaveBeenCalledWith(expect.objectContaining({ chainId: 84532 }), "update");
    expect(h.createOrgClient).not.toHaveBeenCalled();
    expect(h.resolveOrg).toHaveBeenCalledWith(ORG);
    expect(h.assertCanPublish).toHaveBeenCalledWith(3n, { expectedHead: previous });
    expect(h.assertCanPublish.mock.invocationCallOrder[0]).toBeLessThan(h.update.mock.invocationCallOrder[0]!);
    expect(h.showCreatorSponsorshipPreview.mock.invocationCallOrder[0]).toBeLessThan(h.update.mock.invocationCallOrder[0]!);
    expect(h.update).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({
      tokenId: 3n, tag: "release", existingRootCid: previous,
      opts: expect.objectContaining({ maxBundleGas: 10_000_000 }),
    }));
    expect(output()).toMatchObject({ ok: true, published: true, contentMode: "snapshot", root, versionNumber: "2" });
    expect(h.close).toHaveBeenCalledTimes(1);
  });

  it("publishes the reviewed overlay, retaining the existing file and forwarding the tag", async () => {
    await run("--embedded", "--overlay", "--tag", "release", "--max-bundle-gas", "12000000");
    expect(h.planUpdate).toHaveBeenCalledWith(expect.objectContaining({
      opts: expect.objectContaining({ maxBundleGas: 10_000_000 }),
    }));
    expect(h.publishUpdate).toHaveBeenCalledExactlyOnceWith(expect.objectContaining({
      baseRootCid: previous, tokenId: 3n, tag: "release", applied: expect.objectContaining({ newRootCid: root, files }),
      ops: [expect.objectContaining({ kind: "add", path: "index.html" })],
      opts: expect.objectContaining({ maxBundleGas: 10_000_000 }),
    }));
    expect(output()).toMatchObject({ ok: true, published: true, contentMode: "overlay", files, root, versionNumber: "2" });
    expect(h.close).toHaveBeenCalledTimes(1);
  });

  it("cancels before a write and closes the wallet", async () => {
    vi.spyOn(review, "confirmWrite").mockResolvedValue(false);
    await run("--embedded");
    expect(output()).toMatchObject({ outcome: "cancelled", published: false });
    expect(h.update).not.toHaveBeenCalled();
    expect(h.close).toHaveBeenCalledTimes(1);
  });

  it("reports stored content and a read-only recovery command when sponsorship runs out", async () => {
    h.update.mockImplementation(async ({ opts }) => {
      opts.onBundleSent({ callCount: 1, estimatedGas: 50000, txHash: hash });
      throw new CreatorSponsorshipBudgetError(0, null);
    });
    await run("--embedded", "--tag", "release");
    expect(output()).toMatchObject({
      ok: false, published: false, phase: "budget-refused", contentTransactions: [hash],
      recovery: [expect.stringMatching(/^abxfs info --project-id 3 /)],
    });
    expect(h.update).toHaveBeenCalledTimes(1);
    expect(h.close).toHaveBeenCalledTimes(1);
  });

  it("preserves a confirmed version when tagging runs out of sponsorship", async () => {
    h.update.mockRejectedValue(new PublishedPartialError("setting-tag", {
      root, org: ORG, tokenId: 3n, publishTxHash: hash, versionNumber: 2n, txHashes: [hash],
    }, new CreatorSponsorshipBudgetError(0, null)));
    await run("--embedded", "--tag", "release");
    expect(output()).toMatchObject({ published: true, outcome: "published_tag_pending", retryPublish: false, publishTxHash: hash });
    expect(h.update).toHaveBeenCalledTimes(1);
    expect(h.close).toHaveBeenCalledTimes(1);
  });

  it("preserves the operation lookup for an uncertain send without submitting again", async () => {
    h.update.mockRejectedValue(new Error("Check abxfs auth operation op_test before retrying."));
    await run("--embedded");
    expect(output()).toMatchObject({ ok: false, error: expect.stringContaining("abxfs auth operation op_test") });
    expect(output()).toMatchObject({ retryPublish: false, recovery: [expect.stringMatching(/^abxfs info --project-id 3 /)] });
    expect(h.update).toHaveBeenCalledTimes(1);
    expect(h.close).toHaveBeenCalledTimes(1);
  });
  it("sends nothing and still releases the session when the owner check fails", async () => {
    h.assertCanPublish.mockRejectedValue(new Error("not the owner"));
    await run("--embedded");
    expect(h.update).not.toHaveBeenCalled();
    expect(h.close).toHaveBeenCalledTimes(1);
    expect(process.exitCode).not.toBe(0);
  });
  it("keeps dry runs signer-free", async () => {
    await run("--embedded", "--dry-run");
    expect(output()).toMatchObject({ ok: true, outcome: "planned", dryRun: true });
    expect(h.creatorWriteWallet).not.toHaveBeenCalled();
    expect(h.createOrgClient).toHaveBeenCalledWith(expect.anything(), expect.objectContaining({ write: false }));
    expect(h.update).not.toHaveBeenCalled();
  });
  it("leaves key signing unchanged without --embedded", async () => {
    await run();
    expect(h.creatorWriteWallet).not.toHaveBeenCalled();
    expect(h.createOrgClient).toHaveBeenCalledWith(expect.anything(), expect.objectContaining({ write: true }));
    expect(h.assertCanPublish).not.toHaveBeenCalled();
  });
});
