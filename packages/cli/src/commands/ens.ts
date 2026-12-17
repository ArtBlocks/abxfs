/**
 * `abxfs ens show` — ENS short links.
 *
 * A `.eth` name links to a project with one text record, `io.abx.fs` = `eip155:<chain>/erc721:<org>/<id>`, and a
 * gateway can serve that project's latest version at `https://<name>.<content domain>/` or redirect to its project host.
 * The record lives on the name's own resolver on the ENS chain (Ethereum, or Sepolia for testing). The name's owner
 * sets it in the ENS app or any tool that writes ENS records; the CLI only reads it. A subname such as
 * `my-project.tinyuri.eth` links the same way, served at `https://my-project.tinyuri.<content domain>/` by a gateway that
 * lists `tinyuri` as a parent. A parent whose subnames are kept on an L2 is read with `--offchain <resolver>@<host>`,
 * the same pin the gateway takes (CCIP-Read followed only for that resolver, only to that https host).
 */
import { Command } from "commander";
import kleur from "kleur";
import { normalize } from "viem/ens";
import {
  ENS_PROJECT_RECORD_KEY,
  assertEnsOffchainPin,
  ensContentLabel,
  parseEnsProjectRecord,
  readEnsProjectRecord,
  type EnsOffchainPin,
} from "@artblocks/abxfs-sdk";

import { chainDisplayName } from "../chains.js";
import { createClient } from "../client.js";
import { loadConfig, resolveChain } from "../config.js";
import { CliRefusal } from "../redact.js";
import { safe } from "../text.js";

const ENS_CHAIN_HELP = "the network the name is registered on: ethereum, or sepolia for a testnet name";
const ENS_WALLET_WARNING =
  "Direct ENS hosting keeps browser state when the name is repointed. " +
  "Require fresh wallet confirmation for actions that can move assets. " +
  "Keep signing keys out of page storage and avoid sessions that can sign or spend unattended. " +
  "See https://docs.fs.abx.io/docs/using-abxfs/short-links";

/** The name as ENS stores it, or a refusal: one with no short link (a deeper subname, another TLD, a non-ASCII label). */
function shortLinkName(raw: string): { name: string; label: string } {
  let name: string;
  try {
    name = normalize(raw.trim());
  } catch (e) {
    throw new CliRefusal(`${safe(raw)} is not a valid ENS name: ${safe((e as Error).message.split("\n")[0]!)}`);
  }
  try {
    return { name, label: ensContentLabel(name) };
  } catch (e) {
    throw new CliRefusal((e as Error).message);
  }
}

/** `<resolver>@<host>` as a pin, or a refusal. */
function offchainPin(raw: string): EnsOffchainPin {
  const m = /^(0x[0-9a-fA-F]{40})@(.+)$/.exec(raw.trim());
  if (!m) throw new CliRefusal(`--offchain expects <resolver>@<host>, e.g. 0x…@ccip.example (got ${safe(raw)})`);
  const pin = { resolver: m[1] as `0x${string}`, gatewayHost: m[2]! };
  try {
    assertEnsOffchainPin(pin);
  } catch (e) {
    throw new CliRefusal(`--offchain: ${safe((e as Error).message)}`);
  }
  return pin;
}

export function ensCommand(): Command {
  const cmd = new Command("ens")
    .description("ENS short links: <name>.<content domain> for a .eth name that links to a project")
    .addHelpText("afterAll", `\n${ENS_WALLET_WARNING}`);

  cmd
    .command("show")
    .description(`Show the project <name>.eth (or <name>.<parent>.eth) links to (its ${ENS_PROJECT_RECORD_KEY} record)`)
    .argument("<name>", "the ENS name, e.g. abxfs.eth or my-project.tinyuri.eth")
    .requiredOption("--ens-chain <network>", ENS_CHAIN_HELP)
    .option("--offchain <resolver>@<host>", "for a subname kept on an L2: follow CCIP-Read, only for lookups this resolver raises, only over https to this host")
    .action(async (rawName: string, opts: { ensChain: string; offchain?: string }) => {
      const { name, label } = shortLinkName(rawName);
      const offchain = opts.offchain !== undefined ? offchainPin(opts.offchain) : undefined;
      const chain = resolveChain(loadConfig(), opts.ensChain);
      const client = createClient(chain);
      if (!client.publicClient.chain?.contracts?.ensUniversalResolver) {
        throw new CliRefusal(`${chainDisplayName(chain.chainId)} has no ENS deployment: use --ens-chain ethereum (or sepolia for a testnet name)`);
      }
      const record = await readEnsProjectRecord(client.publicClient, name, offchain ? { offchain } : {});
      if (record === null) {
        console.log(kleur.cyan(name), kleur.gray(`(no ${ENS_PROJECT_RECORD_KEY} record: it links to nothing)`));
        console.log(kleur.gray(`  set the ${ENS_PROJECT_RECORD_KEY} text record in the ENS app to eip155:<chain id>/erc721:<org>/<token id>`));
        console.warn(kleur.yellow(ENS_WALLET_WARNING));
        return;
      }
      const target = parseEnsProjectRecord(record);
      console.log(kleur.cyan(name), `${ENS_PROJECT_RECORD_KEY} = ${safe(record)}`);
      if (!target) {
        console.log(kleur.yellow("  ! not a project (eip155:<chain>/erc721:<org>/<token id>): gateways answer 404"));
        return;
      }
      console.log(`  project:    #${target.tokenId} in org ${target.org} on ${chainDisplayName(target.chainId)}`);
      const parent = label.includes(".") ? label.slice(label.indexOf(".") + 1) : null;
      console.log(
        `  short link: https://${label}.<content domain>/`,
        kleur.gray(parent ? `(on a gateway that serves ENS short links and lists ${parent} as a parent)` : "(on a gateway that serves ENS short links)"),
      );
      console.warn(kleur.yellow(ENS_WALLET_WARNING));
    });

  return cmd;
}
