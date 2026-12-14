import { afterEach, expect, test, vi } from "vitest";
import { CreatorOperationRecoveryError } from "@artblocks/abx-creator-wallet";
import { jsonAction } from "../src/json-action.js";

const exitCode = process.exitCode;
afterEach(() => {
  vi.restoreAllMocks();
  process.exitCode = exitCode;
});

test("an uncertain creator-wallet operation retains its status command through a wrapped error", async () => {
  const output = vi.spyOn(console, "log").mockImplementation(() => {});
  const operation = { operationId: "op_test", recoveryCommand: "abxfs auth operation" };
  await jsonAction(true, async (report) => {
    report({ recovery: ["abxfs info --project-id 3"] });
    throw new Error("upload interrupted", { cause: new CreatorOperationRecoveryError("uncertain", operation) });
  });
  expect(JSON.parse(String(output.mock.calls[0]?.[0]))).toMatchObject({
    ok: false,
    outcome: "creator_operation_pending",
    retryPublish: false,
    operationRecovery: operation,
    recovery: ["abxfs auth operation op_test", "abxfs info --project-id 3"],
  });
  expect(process.exitCode).toBe(1);
});

test("a definitive pre-broadcast refusal keeps the original project and only proposes a reviewed resume", async () => {
  const output = vi.spyOn(console, "log").mockImplementation(() => {});
  const operation = {
    operationId: "op_rejected",
    recoveryCommand: "abxfs auth operation",
    nextAction: "review_and_retry" as const,
  };
  const resumeCommand = "abxfs upload ./art --embedded --project-id 3";
  await jsonAction(true, async (report) => {
    report({ org: "0x1111111111111111111111111111111111111111", tokenId: 3n, resumeCommand });
    throw new CreatorOperationRecoveryError("provider confirmed no broadcast", operation);
  });
  expect(JSON.parse(String(output.mock.calls[0]?.[0]))).toMatchObject({
    ok: false,
    outcome: "creator_operation_not_broadcast",
    tokenId: "3",
    retryPublish: false,
    resumeCommand,
    operationRecovery: operation,
    recovery: ["abxfs auth operation op_rejected"],
  });
});

test("a documented on-chain revert is distinct from a pending submission", async () => {
  const output = vi.spyOn(console, "log").mockImplementation(() => {});
  const operation = {
    operationId: "op_reverted",
    recoveryCommand: "abxfs auth operation",
    nextAction: "review_reverted" as const,
  };
  await jsonAction(true, async () => {
    throw new CreatorOperationRecoveryError("provider reported an on-chain revert", operation);
  });
  expect(JSON.parse(String(output.mock.calls[0]?.[0]))).toMatchObject({
    ok: false,
    outcome: "creator_operation_reverted",
    retryPublish: false,
    operationRecovery: operation,
  });
});
