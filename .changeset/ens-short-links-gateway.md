---
"@artblocks/abxfs-gateway": minor
---

ENS short links, opt-in: with `--ens <network>` (`ABXFS_ENS_CHAIN`, or `hostMode.ens: { chainId }` when embedded), `https://<label>.<content domain>/` redirects (307, path and query kept) to the latest version of the project `<label>.eth`'s `io.abx.fs` text record points at, on that project's own host; the project is never served on the alias. The record is read through the Universal Resolver with CCIP-Read off and remembered for 30 seconds; a missing or malformed record is a 404. The redirect is `public, max-age=0, s-maxage=30`. Before redirecting, the filter is asked with the new `ens:<chain>:<label>.eth` subject together with the project and org the record points at, so org and project allowlists hold.
