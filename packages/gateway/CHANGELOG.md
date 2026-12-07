# @artblocks/abxfs-gateway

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
