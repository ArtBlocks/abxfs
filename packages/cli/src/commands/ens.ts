/**
 * `abxfs ens show` — ENS short links.
 *
 * A `.eth` name links to a project with one text record, `io.abx.fs` = `eip155:<chain>/erc721:<org>/<id>`, and a
 * gateway that serves ENS short links redirects `https://<name>.<content domain>/` to that project's latest version.
 * The record lives on the name's own resolver on the ENS chain (Ethereum, or Sepolia for testing). The name's owner
 * sets it in the ENS app or any tool that writes ENS records; the CLI only reads it. A subname such as
 * `my-project.tinyuri.eth` links the same way, served at `https://my-project.tinyuri.<content domain>/` by a gateway that
 * lists `tinyuri` as a parent.
 */
import { Command } from "commander";
import kleur from "kleur";
import { normalize } from "viem/ens";
import { ENS_PROJECT_RECORD_KEY, ensContentLabel, parseEnsProjectRecord, readEnsProjectRecord } from "@artblocks/abxfs-sdk";

import { chainDisplayName } from "../chains.js";
import { createClient } from "../client.js";
import { loadConfig, resolveChain } from "../config.js";
import { CliRefusal } from "../redact.js";
import { safe } from "../text.js";

const ENS_CHAIN_HELP = "the network the name is registered on: ethereum, or sepolia for a testnet name";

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

export function ensCommand(): Command {
  const cmd = new Command("ens").description("ENS short links: <name>.<content domain> for a .eth name that links to a project");

  cmd
    .command("show")
    .description(`Show the project <name>.eth (or <name>.<parent>.eth) links to (its ${ENS_PROJECT_RECORD_KEY} record)`)
    .argument("<name>", "the ENS name, e.g. abxfs.eth or my-project.tinyuri.eth")
    .requiredOption("--ens-chain <network>", ENS_CHAIN_HELP)
    .action(async (rawName: string, opts: { ensChain: string }) => {
      const { name, label } = shortLinkName(rawName);
      const chain = resolveChain(loadConfig(), opts.ensChain);
      const client = createClient(chain);
      if (!client.publicClient.chain?.contracts?.ensUniversalResolver) {
        throw new CliRefusal(`${chainDisplayName(chain.chainId)} has no ENS deployment: use --ens-chain ethereum (or sepolia for a testnet name)`);
      }
      const record = await readEnsProjectRecord(client.publicClient, name);
      if (record === null) {
        console.log(kleur.cyan(name), kleur.gray(`(no ${ENS_PROJECT_RECORD_KEY} record: it links to nothing)`));
        console.log(kleur.gray(`  set the ${ENS_PROJECT_RECORD_KEY} text record in the ENS app to eip155:<chain id>/erc721:<org>/<token id>`));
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
    });

  return cmd;
}
