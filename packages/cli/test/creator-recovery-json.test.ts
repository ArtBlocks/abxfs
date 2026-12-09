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
