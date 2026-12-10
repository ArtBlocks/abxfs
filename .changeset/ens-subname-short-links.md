---
"@artblocks/abxfs-sdk": minor
"@artblocks/abxfs-gateway": minor
"@artblocks/abxfs-cli": minor
---

ENS short links for subnames, one level deep, under parents a gateway lists. SDK: `parseContentHost(host, base, { ens: true, ensParents: ["tinyuri"] })` parses `<label>.tinyuri.<content domain>` as the name `<label>.tinyuri.eth`; `ensContentLabel` accepts `<label>.<parent>.eth`; new `isEnsHostLabel`, `ensLabelFromTitle` (a title as a short-link label) and `ensLabelCandidate` (`-2`, `-3`, … suffixes for collisions). Gateway: `--ens-parents <name>,…` (`ABXFS_ENS_PARENTS`, or `hostMode.ens.parents` when embedded) redirects those hosts through the subname's `io.abx.fs` record, with the filter subject `ens:<chain>:<label>.<parent>.eth`; without parents, a dotted label is a 404 as before. CLI: `abxfs ens show` takes `<label>.<parent>.eth`.
