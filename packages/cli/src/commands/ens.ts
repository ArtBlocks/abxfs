/**
 * `abxfs ens <subcommand>` — ENS short links.
 *
 * A `.eth` name links to a project with one text record, `io.abx.fs` = `eip155:<chain>/erc721:<org>/<id>`, and a
 * gateway that serves ENS short links answers `https://<name>.<content domain>/` with that project's latest version.
 * The record lives on the name's own resolver on the ENS chain (Ethereum, or Sepolia for testing): it is the name
 * owner's to set, in a transaction on that chain, and nothing on the ABX FS side approves or records it.
 */
import { Command } from "commander";
import kleur from "kleur";
import { normalize } from "viem/ens";
import {
  ENS_PROJECT_RECORD_KEY,
  EnsResolverNotWritableError,
  ensContentLabel,
  formatEnsProjectRecord,
  parseEnsProjectRecord,
  planEnsTextWrite,
  readEnsProjectRecord,
  sendEnsTextWrite,
  simulateEnsTextWrite,
  type AbxfsClient,
} from "@artblocks/abxfs-sdk";

import { parseTokenId } from "../args.js";
import { chainDisplayName } from "../chains.js";
import { createClient, createOrgClient } from "../client.js";
import { loadConfig, requireOrg, resolveChain, type CliConfig } from "../config.js";
import { CliRefusal } from "../redact.js";
import { safe, txHash } from "../text.js";
import { confirmWrite, describeOrg } from "../write-plan.js";

const ORG_HELP = "the org the project lives in (default: ABXFS_ORG or the chain's `org` in config)";
const YES_HELP = "send without asking (the plan is still printed). Required when there is no terminal to confirm on";
const ENS_CHAIN_HELP = "the network the name is registered on: ethereum, or sepolia for a testnet name";

/** The name as ENS stores it, or a refusal: one with no short link (a subname, another TLD, a non-ASCII label). */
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

/** A client on the ENS chain, refused when that chain has no ENS deployment viem knows. */
function ensClient(cfg: CliConfig, network: string, write: boolean): { client: AbxfsClient; chainId: number } {
  const chain = resolveChain(cfg, network);
  const client = createClient(chain, write ? { write: true } : {});
  if (!client.publicClient.chain?.contracts?.ensUniversalResolver) {
    throw new CliRefusal(`${chainDisplayName(chain.chainId)} has no ENS deployment: use --ens-chain ethereum (or sepolia for a testnet name)`);
  }
  return { client, chainId: chain.chainId };
}

/** Plan the record write and check, before anything is shown or signed, that this account may make it. */
async function planWrite(client: AbxfsClient, name: string, value: string) {
  const account = client.walletClient?.account;
  if (!account) throw new Error("no account to write with — set ABXFS_PRIVATE_KEY");
  let write;
  try {
    write = await planEnsTextWrite(client.publicClient, name, ENS_PROJECT_RECORD_KEY, value);
  } catch (e) {
    if (e instanceof EnsResolverNotWritableError) throw new CliRefusal(e.message);
    throw e;
  }
  try {
    const { gas } = await simulateEnsTextWrite(client.publicClient, write, account);
    return { write, gas };
  } catch (e) {
    throw new CliRefusal(
      `${account.address} cannot set records on ${name} (${write.version === "v2" ? "ENSv2: it needs the resolver's text-record role, which the name's owner has" : "it must be the name's manager"}). ` +
        `Nothing was sent. The resolver said: ${safe((e as { shortMessage?: string }).shortMessage ?? (e as Error).message.split("\n")[0]!)}`,
    );
  }
}

function printShortLink(label: string): void {
  console.log(`  short link: https://${label}.<content domain>/`, kleur.gray("(on a gateway that serves ENS short links)"));
}

export function ensCommand(): Command {
  const cmd = new Command("ens").description("Link an ENS name to a project for a short link (<name>.<content domain>)");

  cmd
    .command("link")
    .description(`Point <name>.eth at a project by setting its ${ENS_PROJECT_RECORD_KEY} text record (a transaction on the ENS chain)`)
    .argument("<name>", "the ENS name, e.g. heylinds.eth")
    .argument("<projectId>", "project id")
    .requiredOption("--ens-chain <network>", ENS_CHAIN_HELP)
    .option("-c, --chain <name>", "the project's network (else ABXFS_CHAIN, else defaultChain)")
    .option("--org <address>", ORG_HELP)
    .option("--yes", YES_HELP)
    .action(async (rawName: string, projectId: string, opts: { ensChain: string; chain?: string; org?: string; yes?: boolean }) => {
      const { name, label } = shortLinkName(rawName);
      const id = parseTokenId("<projectId>", projectId);
      const cfg = loadConfig();
      const chain = resolveChain(cfg, opts.chain);
      const org = requireOrg(chain, opts.org);
      // The project must exist: a record pointing at nothing is a short link that 404s.
      const project = await createOrgClient(chain, { org });
      await project.readProject(id);
      const orgLabel = await describeOrg(project, org);
      const value = formatEnsProjectRecord({ chainId: chain.chainId, org, tokenId: id });

      const { client, chainId: ensChainId } = ensClient(cfg, opts.ensChain, true);
      if ((await readEnsProjectRecord(client.publicClient, name)) === value) {
        console.log(kleur.green("✓"), `${name} already links to project #${id} in org ${orgLabel}`);
        printShortLink(label);
        return;
      }
      const { write, gas } = await planWrite(client, name, value);
      const ok = await confirmWrite(
        client,
        {
          action: `link ${name} to project #${id} on ${chainDisplayName(chain.chainId)}`,
          chainId: ensChainId,
          org: orgLabel,
          steps: [{ what: `set ${name}'s ${ENS_PROJECT_RECORD_KEY} record`, txs: 1, gas: Number(gas), scheduled: true }],
          permanent: [],
          warnings: [`record: ${ENS_PROJECT_RECORD_KEY} = ${value} (on ${name}'s ${write.version} resolver ${write.resolver})`],
        },
        { yes: opts.yes },
      );
      if (!ok) return;
      const hash = await sendEnsTextWrite(client.publicClient, client.walletClient!, write);
      console.log(kleur.green("✓"), `${name} → project #${id} in org ${orgLabel}`, kleur.gray(txHash(hash)));
      printShortLink(label);
    });

  cmd
    .command("show")
    .description(`Show the project <name>.eth links to (its ${ENS_PROJECT_RECORD_KEY} record)`)
    .argument("<name>", "the ENS name, e.g. heylinds.eth")
    .requiredOption("--ens-chain <network>", ENS_CHAIN_HELP)
    .action(async (rawName: string, opts: { ensChain: string }) => {
      const { name, label } = shortLinkName(rawName);
      const { client } = ensClient(loadConfig(), opts.ensChain, false);
      const record = await readEnsProjectRecord(client.publicClient, name);
      if (record === null) {
        console.log(kleur.cyan(name), kleur.gray(`(no ${ENS_PROJECT_RECORD_KEY} record: it links to nothing)`));
        return;
      }
      const target = parseEnsProjectRecord(record);
      console.log(kleur.cyan(name), `${ENS_PROJECT_RECORD_KEY} = ${safe(record)}`);
      if (!target) {
        console.log(kleur.yellow("  ! not a project (eip155:<chain>/erc721:<org>/<token id>): gateways answer 404"));
        return;
      }
      console.log(`  project:    #${target.tokenId} in org ${target.org} on ${chainDisplayName(target.chainId)}`);
      printShortLink(label);
    });

  cmd
    .command("unlink")
    .description(`Clear <name>.eth's ${ENS_PROJECT_RECORD_KEY} record (a transaction on the ENS chain)`)
    .argument("<name>", "the ENS name, e.g. heylinds.eth")
    .requiredOption("--ens-chain <network>", ENS_CHAIN_HELP)
    .option("--yes", YES_HELP)
    .action(async (rawName: string, opts: { ensChain: string; yes?: boolean }) => {
      const { name } = shortLinkName(rawName);
      const { client, chainId: ensChainId } = ensClient(loadConfig(), opts.ensChain, true);
      if ((await readEnsProjectRecord(client.publicClient, name)) === null) {
        console.log(kleur.green("✓"), `${name} links to nothing already`);
        return;
      }
      const { write, gas } = await planWrite(client, name, "");
      const ok = await confirmWrite(
        client,
        {
          action: `unlink ${name}`,
          chainId: ensChainId,
          steps: [{ what: `clear ${name}'s ${ENS_PROJECT_RECORD_KEY} record`, txs: 1, gas: Number(gas), scheduled: true }],
          permanent: [],
        },
        { yes: opts.yes },
      );
      if (!ok) return;
      const hash = await sendEnsTextWrite(client.publicClient, client.walletClient!, write);
      console.log(kleur.green("✓"), `${name} unlinked`, kleur.gray(txHash(hash)));
    });

  return cmd;
}
