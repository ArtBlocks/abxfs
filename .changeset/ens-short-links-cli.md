---
"@artblocks/abxfs-cli": minor
---

`abxfs ens link <name> <projectId> | show <name> | unlink <name>`, each with `--ens-chain <network>`: point a `.eth` name at a project with its `io.abx.fs` text record, for a short link at `<name>.<content domain>`. `link` checks that the project exists, that the name has a short link, and (by simulating the write) that your account may set the name's records, before it shows the plan and asks.
