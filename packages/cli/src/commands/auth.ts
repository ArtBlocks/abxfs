import { Command } from "commander";
import {
  ABX_SERVICES_API_KEY_VAR,
  ABX_SERVICES_URL,
  CREATOR_GRANTS_URL,
  creatorAccountPath,
  deviceLogin,
  oauthLogout,
  provisionCreatorWallet,
  readCreatorProjectToken,
  sponsoredOperationStatus,
} from "@artblocks/abx-creator-wallet";

import { accountEnvPath, creatorToken } from "../creator-wallet.js";

export function authCommand(): Command {
  const auth = new Command("auth").description("Manage the shared ABX creator account");
  auth.addCommand(new Command("login")
    .description("Sign in or create an ABX creator account in your browser")
    .option("--no-open", "print the approval URL for a browser you open yourself")
    .action(async (opts: { open: boolean }) => {
      if (!creatorToken()) {
        await deviceLogin({
          baseUrl: ABX_SERVICES_URL,
          envVar: ABX_SERVICES_API_KEY_VAR,
          envPath: creatorAccountPath(true),
          noOpen: !opts.open,
          loginCommand: "abxfs auth login",
        });
      }
      const token = creatorToken();
      if (!token) throw new Error("No creator account credential was saved.");
      const wallet = await provisionCreatorWallet({ env: { [ABX_SERVICES_API_KEY_VAR]: token } });
      console.log(`Creator wallet ${wallet.address}`);
    }));
  auth.addCommand(new Command("logout")
    .description("Revoke the current ABX account API key")
    .action(async () => {
      const token = creatorToken();
      const local = readCreatorProjectToken(accountEnvPath()) === token && token !== undefined;
      const savedPath = local ? accountEnvPath() : creatorAccountPath();
      const result = await oauthLogout({
        baseUrl: ABX_SERVICES_URL,
        envPath: savedPath,
        envVar: ABX_SERVICES_API_KEY_VAR,
        token,
      });
      console.log(result.status === "revoked" ? "Revoked the ABX account API key." : "Already signed out.");
    }));
  auth.addCommand(new Command("access")
    .description("Show where to review or revoke creator-wallet grants")
    .action(() => {
      console.log(`Manage agent access: ${CREATOR_GRANTS_URL}`);
      console.log("Sign in to review or revoke creator-wallet grants. Access tokens already issued can remain valid for up to 15 minutes.");
      console.log("To revoke the current API key, use abxfs auth logout.");
    }));
  auth.addCommand(new Command("operation")
    .description("Read durable status and the next recovery action")
    .argument("<id>")
    .option("--json", "print one machine-readable status result")
    .action(async (id: string, opts: { json?: boolean }) => {
      const token = creatorToken();
      if (!token) throw new Error("Sign in with abxfs auth login first.");
      // The shared provider looks up the operation by account and ID regardless of the transaction's chain.
      const op = await sponsoredOperationStatus("base-sepolia", id, { env: { [ABX_SERVICES_API_KEY_VAR]: token } });
      const { operationId, state, chainId, paymentMode, transactionHash, userOperationHash, errorCode } = op;
      // Older shared wallets preserve the service's stable state and error code.
      const nextAction = "nextAction" in op ? op.nextAction
        : state === "confirmed" && transactionHash ? "verify_receipt"
        : state === "failed" && errorCode === "provider_transaction_execution_reverted" ? "review_reverted"
        : state === "failed" && errorCode === "provider_transaction_not_broadcast" ? "review_and_retry"
        : "check_status";
      if (opts.json) {
        console.log(JSON.stringify({ operationId, state, chainId, paymentMode, transactionHash, userOperationHash, errorCode, nextAction }));
        return;
      }
      console.log(`Creator-wallet operation ${operationId} is ${state}.`);
      if (transactionHash) console.log(`Transaction: ${transactionHash}`);
      if (userOperationHash) console.log(`User operation: ${userOperationHash}`);
      if (errorCode) console.log(`Error: ${errorCode}`);
      console.log(`Next action: ${String(nextAction).replaceAll("_", " ")}.`);
    }));
  return auth;
}
