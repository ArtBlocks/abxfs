# @artblocks/abxfs-gateway

## 0.4.0

### Minor Changes

- 18cf076: Set `hostMode.ens.serve: true` to serve a project directly at its ENS hostname and follow changes to the name’s project record.

## 0.3.2

### Patch Changes

- Updated dependencies [f9d4412]
  - @artblocks/abxfs-sdk@0.9.2
  - @artblocks/abxfs-pinning@0.1.12

## 0.3.1

### Patch Changes

- Updated dependencies [5605f1d]
  - @artblocks/abxfs-sdk@0.9.1
  - @artblocks/abxfs-pinning@0.1.11

## 0.3.0

### Minor Changes

- 137888f: ENS short links for subnames, one level deep, under parents a gateway lists. SDK: `parseContentHost(host, base, { ens: true, ensParents: ["tinyuri"] })` parses `<label>.tinyuri.<content domain>` as the name `<label>.tinyuri.eth`; `ensContentLabel` accepts `<label>.<parent>.eth`; new `isEnsHostLabel`, `ensLabelFromTitle` (a title as a short-link label) and `ensLabelCandidate` (`-2`, `-3`, … suffixes for collisions). `readEnsProjectRecord(client, name, { offchain: { resolver, gatewayHost } })` follows CCIP-Read for that one read, only for lookups `resolver` raises and only over https to `gatewayHost` (redirects refused; a lowercase `host[:port]` as a URL spells it, so `:443` and IPv4 shorthand are refused); a failed fetch throws the new `EnsOffchainLookupError` instead of reading as no record. Without `offchain`, CCIP-Read stays off. Gateway: `--ens-parents <name>,…` (`ABXFS_ENS_PARENTS`, or `hostMode.ens.parents`) redirects those hosts through the subname's `io.abx.fs` record, with the filter subject `ens:<chain>:<label>.<parent>.eth`; without parents, a dotted label is a 404 as before. `--ens-offchain <parent>=<resolver>@<host>` (`ABXFS_ENS_OFFCHAIN`, or `hostMode.ens.offchain`) reads a parent whose subnames live on an L2 through that pin; a failed fetch there is an uncached 503. CLI: `abxfs ens show` takes `<label>.<parent>.eth`, and `--offchain <resolver>@<host>` for one kept on an L2.

### Patch Changes

- Updated dependencies [137888f]
  - @artblocks/abxfs-sdk@0.9.0
  - @artblocks/abxfs-pinning@0.1.10

## 0.2.0

### Minor Changes

- e270d9c: ENS short links, opt-in: with `--ens <network>` (`ABXFS_ENS_CHAIN`, or `hostMode.ens: { chainId }` when embedded), `https://<label>.<content domain>/` redirects (307, path and query kept) to the latest version of the project `<label>.eth`'s `io.abx.fs` text record points at, on that project's own host; the project is never served on the alias. The record is read through the Universal Resolver with CCIP-Read off and remembered for 30 seconds; a missing or malformed record is a 404. The redirect is `public, max-age=0, s-maxage=30`. Before redirecting, the filter is asked with the new `ens:<chain>:<label>.eth` subject together with the project and org the record points at, so org and project allowlists hold.

### Patch Changes

- Updated dependencies [e270d9c]
  - @artblocks/abxfs-sdk@0.8.0
  - @artblocks/abxfs-pinning@0.1.9

## 0.1.8

### Patch Changes

- Updated dependencies [8fab973]
- Updated dependencies [4198968]
- Updated dependencies [f9b3329]
  - @artblocks/abxfs-sdk@0.7.0
  - @artblocks/abxfs-pinning@0.1.8

## 0.1.7

### Patch Changes

- Updated dependencies [7213c62]
- Updated dependencies [74cf3b2]
  - @artblocks/abxfs-sdk@0.6.0
  - @artblocks/abxfs-pinning@0.1.7

## 0.1.6

### Patch Changes

- Updated dependencies [b67bebd]
  - @artblocks/abxfs-sdk@0.5.0
  - @artblocks/abxfs-pinning@0.1.6

## 0.1.5

### Patch Changes

- Updated dependencies [df91e7e]
  - @artblocks/abxfs-sdk@0.4.0
  - @artblocks/abxfs-pinning@0.1.5

## 0.1.4

### Patch Changes

- 23957df: Wait the configured poll interval when a replica reports a newer publish count but an empty ledger page, preserving the cursor and cancellation behavior. Other factory generations continue mirroring independently.
- Updated dependencies [23957df]
- Updated dependencies [23957df]
- Updated dependencies [23957df]
  - @artblocks/abxfs-sdk@0.3.0
  - @artblocks/abxfs-pinning@0.1.4

## 0.1.3

### Patch Changes

- c40ed96: Validate package publishing through the main-only npm-publish environment. Package runtime behavior is unchanged.
- Updated dependencies [c40ed96]
  - @artblocks/abxfs-sdk@0.2.1
  - @artblocks/abxfs-pinning@0.1.3

## 0.1.2

### Patch Changes

- Updated dependencies [f24c31f]
  - @artblocks/abxfs-sdk@0.2.0
  - @artblocks/abxfs-pinning@0.1.2

## 0.1.1

### Patch Changes

- Updated dependencies [47416ba]
  - @artblocks/abxfs-sdk@0.1.1
  - @artblocks/abxfs-pinning@0.1.1

## 0.1.0

First release on npm.
