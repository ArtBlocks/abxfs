---
"@artblocks/abxfs-gateway": minor
---

ENS short links, opt-in: `--ens <network>` (`ABXFS_ENS_CHAIN`, or `hostMode.ens: { chainId }` when embedded) serves `https://<label>.<content domain>/` as the project `<label>.eth`'s `io.abx.fs` text record points at, always its latest version. The record is read through the Universal Resolver with CCIP-Read off and remembered for 30 seconds; a missing or malformed record is a 404. The first filter call names the new `ens:<chain>:<label>.eth` subject together with the project and org the record points at, so org and project allowlists hold. A short link refuses service-worker scripts with 403.
