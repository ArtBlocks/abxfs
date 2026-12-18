# @artblocks/abxfs-cli

## 0.10.2

### Patch Changes

- 18cf076: Show wallet signing guidance in ENS help and when checking or setting up an ENS short link.

## 0.10.1

### Patch Changes

- a6c5e30: `abxfs verify` now rejects `--on-chain` combined with `--local` up front, with an error naming both flags.

## 0.10.0

### Minor Changes

- 33c8110: Expose read-only creator-wallet recovery status as JSON, distinguish verified no-broadcast
  outcomes from uncertain submissions, and keep the existing project ID in interrupted upload
  recovery.

## 0.9.2

### Patch Changes

- f9d4412: Apply the sponsored upload and update bundle limit on Base, Arbitrum, and both Sepolia testnets. Split oversized content before submission, including an estimate refused locally by the shared signer.
- Updated dependencies [f9d4412]
  - @artblocks/abxfs-sdk@0.9.2
  - @artblocks/abxfs-pinning@0.1.12

## 0.9.1

### Patch Changes

- 5605f1d: Split large creator-wallet uploads and updates on Base Sepolia before submission. Previews and writes use smaller batches to leave room for bundler overhead, and the content writer can split a batch when the RPC estimate is higher than planned.
- Updated dependencies [5605f1d]
  - @artblocks/abxfs-sdk@0.9.1
  - @artblocks/abxfs-pinning@0.1.11

## 0.9.0

### Minor Changes

- 137888f: ENS short links for subnames, one level deep, under parents a gateway lists. SDK: `parseContentHost(host, base, { ens: true, ensParents: ["tinyuri"] })` parses `<label>.tinyuri.<content domain>` as the name `<label>.tinyuri.eth`; `ensContentLabel` accepts `<label>.<parent>.eth`; new `isEnsHostLabel`, `ensLabelFromTitle` (a title as a short-link label) and `ensLabelCandidate` (`-2`, `-3`, … suffixes for collisions). `readEnsProjectRecord(client, name, { offchain: { resolver, gatewayHost } })` follows CCIP-Read for that one read, only for lookups `resolver` raises and only over https to `gatewayHost` (redirects refused; a lowercase `host[:port]` as a URL spells it, so `:443` and IPv4 shorthand are refused); a failed fetch throws the new `EnsOffchainLookupError` instead of reading as no record. Without `offchain`, CCIP-Read stays off. Gateway: `--ens-parents <name>,…` (`ABXFS_ENS_PARENTS`, or `hostMode.ens.parents`) redirects those hosts through the subname's `io.abx.fs` record, with the filter subject `ens:<chain>:<label>.<parent>.eth`; without parents, a dotted label is a 404 as before. `--ens-offchain <parent>=<resolver>@<host>` (`ABXFS_ENS_OFFCHAIN`, or `hostMode.ens.offchain`) reads a parent whose subnames live on an L2 through that pin; a failed fetch there is an uncached 503. CLI: `abxfs ens show` takes `<label>.<parent>.eth`, and `--offchain <resolver>@<host>` for one kept on an L2.

### Patch Changes

- Updated dependencies [137888f]
  - @artblocks/abxfs-sdk@0.9.0
  - @artblocks/abxfs-pinning@0.1.10

## 0.8.3

### Patch Changes

- 7da8112: Embedded upload and update use shared creator-wallet operation recovery. An uncertain send reports the saved operation ID and a read-only status command in JSON.
- f440179: `abxfs ens show --help` uses `abxfs.eth` as its example name.
- 09957c7: Explain when upload and update dry runs do not quote monetary fees, and explain a missing gas price in the write confirmation while retaining the fee ceiling.

## 0.8.2

### Patch Changes

- d876c73: Add `abxfs auth access` to show where to review or revoke shared creator-wallet grants and explain how to revoke the current API key.

## 0.8.1

### Patch Changes

- 0579598: Show the remaining shared creator-wallet sponsorship budget before embedded uploads and updates. Include the balance snapshot in dry-run and write-plan JSON.

## 0.8.0

### Minor Changes

- e270d9c: `abxfs ens show <name> --ens-chain <network>`: the project a `.eth` name links to with its `io.abx.fs` text record, and its short link at `<name>.<content domain>`. The record is set in the ENS app; the CLI only reads it.

### Patch Changes

- Updated dependencies [e270d9c]
  - @artblocks/abxfs-sdk@0.8.0
  - @artblocks/abxfs-pinning@0.1.9

## 0.7.0

### Minor Changes

- 4198968: Add `ContentReaderV2` (`ContentReader`'s interface and, for content in ABX FS's own backends, its results and revert data, usually for a fraction of the gas) to the SDK and CLI: `ContractAddresses.contentReaderV2`, which `readNativeFile`, `readNativePath` and `readNativeFileRange` now use whenever the address book names it, else `contentReader` as before; `nativeContentReader(addresses)` names the reader they call. No chain lists `contentReaderV2` until a deployment there is verified, so no read changes until then. The CLI accepts a `contentReaderV2` address in config, and `abxfs dev --companion` deploys it locally.
- a7ce09d: Add `abxfs update --embedded`: publish a full replacement or `--overlay` to an existing project with your ABX creator wallet, on the same networks as `upload --embedded`. The org is resolved through its factory generation, the wallet's ownership of the project is checked before any paid write, dry runs never open a signer, and the wallet session is released when the command ends.

### Patch Changes

- f9b3329: Detect state gas from the marginal cost of storing contract code so a rollup's fixed posting fee cannot select the wrong gas schedule. Upload and update use the same schedule for previews and writes, including overlay updates.
  
  Single-file uploads check that each missing chunk fits the supplied simulation and block limits before sending.
- Updated dependencies [8fab973]
- Updated dependencies [4198968]
- Updated dependencies [f9b3329]
  - @artblocks/abxfs-sdk@0.7.0
  - @artblocks/abxfs-pinning@0.1.8

## 0.6.0

### Minor Changes

- 74cf3b2: Add the `FileDataReader` companion to the SDK and CLI: `ContractAddresses.fileDataReader`, `fileDataReaderAbi`, `readNativeFileData`, `readNativePathData` and `readNativeFileDataRange` (a file's stored data for any codec, whole or as a range, in one call), and `decodeFileData`, the decode-and-check `readFile` now uses. No chain lists the reader until a deployment is verified; the CLI accepts a `fileDataReader` address in config, and `abxfs dev --companion` deploys it and `ContentReader` locally. Nothing existing changes.

### Patch Changes

- Updated dependencies [7213c62]
- Updated dependencies [74cf3b2]
  - @artblocks/abxfs-sdk@0.6.0
  - @artblocks/abxfs-pinning@0.1.7

## 0.5.0

### Minor Changes

- 9505e53: Enable creator-wallet uploads on Base, Arbitrum, and their Sepolia testnets for accounts with budgeted sponsorship.

### Patch Changes

- a4e6636: Keep RPC-filled fees at the quoted amount when enforcing `ABXFS_MAX_FEE_GWEI`.

## 0.4.0

### Minor Changes

- 2acb262: Add shared ABX account login and an opt-in creator-wallet lane for eligible Base Sepolia uploads.

### Patch Changes

- 112b8b3: Include required presentation target and method writes in the upload dry-run transaction total.

## 0.3.1

### Patch Changes

- b67bebd: SDK callers of `lockPresentation` must now pass the reviewed preview (`previewPresentation` at the commitment's block) as a new last argument. Tooling now refuses, before sending anything, a presentation chain base containing `& ( ) [ ] ^ { | }` or an empty host, and a lock that would leave content and method both locked over a failing render.
  
  - `setPresentationEndpoints` and `abxfs presentation set-endpoints` check both endpoints against every rule the presentation contract applies and against the characters the token links renderer refuses, and name the offending character (`presentationEndpointProblem`).
  - `lockPresentation` refuses a lock that would leave content and method both locked over a `ReadFailed` or `IpfsFailed` status (`presentationLockProblem`). `abxfs presentation lock` also refuses when the preview itself reverts.
  - In orgs with presentation, `upload`, `update` and `info` no longer label the links renderer's `animation_url` as the token's own, and point to `abxfs presentation inspect` instead. `abxfs view` names only the page link (`external_url`) it sets there. The `abxfs.view` and `readTokenLinks` documentation now says `abxfs.view` drives `animation_url` only in orgs from the original factory.
- Updated dependencies [b67bebd]
  - @artblocks/abxfs-sdk@0.5.0
  - @artblocks/abxfs-pinning@0.1.6

## 0.3.0

### Minor Changes

- df91e7e: Validate explicit presentation paths before content writes and keep valid deep-directory Auto uploads on their gateway root when a suggested entrypoint cannot fit the presentation path grammar. Block known codec-incompatible on-chain IPFS choices and proven missing configured URL targets before content writes. Share presentation planning across local publishing workflows, distinguish first publication from later updates, and preserve deliberate owner choices. Add explicit entrypoint and method controls, directory overlay updates, structured CLI outcomes, and bounded complete tokenURI checks with presentation-only recovery after successful publication. Preserve confirmed publication identity through version-readback, tag and name followup failures instead of inviting another publish. Treat Auto size recommendations separately from native codec constraints and uncapped explicit Embedded in the current presentation generation. Explain retired intermediate factory orgs after canonical replacement promotion while preserving supported original generations.

### Patch Changes

- Updated dependencies [df91e7e]
  - @artblocks/abxfs-sdk@0.4.0
  - @artblocks/abxfs-pinning@0.1.5

## 0.2.0

### Minor Changes

- 23957df: Add generation-aware project presentation inspect, preview, configuration and immutable lock commands with JSON results and signer-free dry runs. Configure new supported projects through the SDK's auto presentation choice, preserve existing methods on updates, limit implicit new-project org choices to the current factory, and add a no-write update preview.
  
  Warn after a successful update when the preserved presentation is not ready or cannot be previewed, with presentation-only recovery commands and no repeated publish.

### Patch Changes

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

- f24c31f: Drop-in for every consumer: the SDK only adds exports, and the CLI only prints more.
  
  - SDK: `readTokenLinks` (and `AbxfsClient.readTokenLinks`) reads a project's `animation_url` and `external_url` from
    the renderer its token's metadata uses, so they are exactly what a marketplace shows. `orgMetaAbi` and
    `projectLinksAbi` are exported, mirrored from the contracts and checked like the other ABIs.
  - CLI: `upload`, `update` and `info` print where a project is (its token's two links; a content-only upload prints
    the root's gateway URL). Every transaction's full hash is printed, publish, tag and name included. The plan shows
    the likely cost at the current gas price beside the fee-ceiling maximum. A dry run with `--name` or `--project-id`
    lists the project's own transactions, so its count matches the real run.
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
