# @artblocks/abxfs-sdk

## 0.9.2

### Patch Changes

- f9d4412: Apply the sponsored upload and update bundle limit on Base, Arbitrum, and both Sepolia testnets. Split oversized content before submission, including an estimate refused locally by the shared signer.

## 0.9.1

### Patch Changes

- 5605f1d: Split large creator-wallet uploads and updates on Base Sepolia before submission. Previews and writes use smaller batches to leave room for bundler overhead, and the content writer can split a batch when the RPC estimate is higher than planned.

## 0.9.0

### Minor Changes

- 137888f: ENS short links for subnames, one level deep, under parents a gateway lists. SDK: `parseContentHost(host, base, { ens: true, ensParents: ["tinyuri"] })` parses `<label>.tinyuri.<content domain>` as the name `<label>.tinyuri.eth`; `ensContentLabel` accepts `<label>.<parent>.eth`; new `isEnsHostLabel`, `ensLabelFromTitle` (a title as a short-link label) and `ensLabelCandidate` (`-2`, `-3`, … suffixes for collisions). `readEnsProjectRecord(client, name, { offchain: { resolver, gatewayHost } })` follows CCIP-Read for that one read, only for lookups `resolver` raises and only over https to `gatewayHost` (redirects refused; a lowercase `host[:port]` as a URL spells it, so `:443` and IPv4 shorthand are refused); a failed fetch throws the new `EnsOffchainLookupError` instead of reading as no record. Without `offchain`, CCIP-Read stays off. Gateway: `--ens-parents <name>,…` (`ABXFS_ENS_PARENTS`, or `hostMode.ens.parents`) redirects those hosts through the subname's `io.abx.fs` record, with the filter subject `ens:<chain>:<label>.<parent>.eth`; without parents, a dotted label is a 404 as before. `--ens-offchain <parent>=<resolver>@<host>` (`ABXFS_ENS_OFFCHAIN`, or `hostMode.ens.offchain`) reads a parent whose subnames live on an L2 through that pin; a failed fetch there is an uncached 503. CLI: `abxfs ens show` takes `<label>.<parent>.eth`, and `--offchain <resolver>@<host>` for one kept on an L2.

## 0.8.0

### Minor Changes

- e270d9c: ENS short links. `parseContentHost(host, base, { ens: true })` and `parseContentLabel(label, { ens: true })` also parse `<label>.<content domain>` as the name `<label>.eth` (opt-in, and only after the project and root forms), returning the new `ParsedEnsLabel`; without `{ ens: true }` their return type is unchanged. Also `ensNameForLabel`, `ensContentLabel` and `contentOrigin({ ensName })`. New `ens.ts`: the `io.abx.fs` record key, `formatEnsProjectRecord` / `parseEnsProjectRecord` for its CAIP-19 value (`eip155:<chain>/erc721:<org>/<token id>`), and `readEnsProjectRecord` / `readEnsProject` (Universal Resolver, CCIP-Read off). The SDK does not write ENS records.

## 0.7.0

### Minor Changes

- 8fab973: List `ContentReaderV2` in the address book: it is deployed and verified at `0xF4375c699bBBb0eD6F2F837e5cFb0b4aFe64DDAd` on all eight canonical chains, so `contentReaderV2` is now set on every one of them, and `readNativeFile`, `readNativePath` and `readNativeFileRange` read through it instead of `ContentReader`.
- 4198968: Add `ContentReaderV2` (`ContentReader`'s interface and, for content in ABX FS's own backends, its results and revert data, usually for a fraction of the gas) to the SDK and CLI: `ContractAddresses.contentReaderV2`, which `readNativeFile`, `readNativePath` and `readNativeFileRange` now use whenever the address book names it, else `contentReader` as before; `nativeContentReader(addresses)` names the reader they call. No chain lists `contentReaderV2` until a deployment there is verified, so no read changes until then. The CLI accepts a `contentReaderV2` address in config, and `abxfs dev --companion` deploys it locally.

### Patch Changes

- f9b3329: Detect state gas from the marginal cost of storing contract code so a rollup's fixed posting fee cannot select the wrong gas schedule. Upload and update use the same schedule for previews and writes, including overlay updates.
  
  Single-file uploads check that each missing chunk fits the supplied simulation and block limits before sending.

## 0.6.0

### Minor Changes

- 7213c62: List `FileDataReader` in the address book: it is deployed and verified at `0xD8811C01eFa6d3dC74393e5d08331CC621d1B4F8` on all eight canonical chains, so `fileDataReader` is now set on every one of them.
- 74cf3b2: Add the `FileDataReader` companion to the SDK and CLI: `ContractAddresses.fileDataReader`, `fileDataReaderAbi`, `readNativeFileData`, `readNativePathData` and `readNativeFileDataRange` (a file's stored data for any codec, whole or as a range, in one call), and `decodeFileData`, the decode-and-check `readFile` now uses. No chain lists the reader until a deployment is verified; the CLI accepts a `fileDataReader` address in config, and `abxfs dev --companion` deploys it and `ContentReader` locally. Nothing existing changes.

## 0.5.0

### Minor Changes

- b67bebd: SDK callers of `lockPresentation` must now pass the reviewed preview (`previewPresentation` at the commitment's block) as a new last argument. Tooling now refuses, before sending anything, a presentation chain base containing `& ( ) [ ] ^ { | }` or an empty host, and a lock that would leave content and method both locked over a failing render.
  
  - `setPresentationEndpoints` and `abxfs presentation set-endpoints` check both endpoints against every rule the presentation contract applies and against the characters the token links renderer refuses, and name the offending character (`presentationEndpointProblem`).
  - `lockPresentation` refuses a lock that would leave content and method both locked over a `ReadFailed` or `IpfsFailed` status (`presentationLockProblem`). `abxfs presentation lock` also refuses when the preview itself reverts.
  - In orgs with presentation, `upload`, `update` and `info` no longer label the links renderer's `animation_url` as the token's own, and point to `abxfs presentation inspect` instead. `abxfs view` names only the page link (`external_url`) it sets there. The `abxfs.view` and `readTokenLinks` documentation now says `abxfs.view` drives `animation_url` only in orgs from the original factory.

## 0.4.0

### Minor Changes

- df91e7e: Validate explicit presentation paths before content writes and keep valid deep-directory Auto uploads on their gateway root when a suggested entrypoint cannot fit the presentation path grammar. Block known codec-incompatible on-chain IPFS choices and proven missing configured URL targets before content writes. Share presentation planning across local publishing workflows, distinguish first publication from later updates, and preserve deliberate owner choices. Add explicit entrypoint and method controls, directory overlay updates, structured CLI outcomes, and bounded complete tokenURI checks with presentation-only recovery after successful publication. Preserve confirmed publication identity through version-readback, tag and name followup failures instead of inviting another publish. Treat Auto size recommendations separately from native codec constraints and uncapped explicit Embedded in the current presentation generation. Explain retired intermediate factory orgs after canonical replacement promotion while preserving supported original generations.

## 0.3.0

### Minor Changes

- 23957df: Add optional native on-chain content reads and generation-specific presentation controls, inspection, preview, and conservative Auto method selection. Recover org creation from one receipt across all configured factory generations and refuse ambiguous receipts.
  
  Do not reuse the current native reader for an older org generation with a different immutable store pair.

### Patch Changes

- 23957df: Pin dependent content simulations and gas estimates to successful prerequisite receipt blocks to avoid stale-replica missing-file or missing-node errors after successful receipts. Keep retries bounded and read-only, and submit the exact gas estimate without repeating a successful write.
- 23957df: Register the verified reader/presentation factory generation on all eight supported networks. Preserve the complete original factory generation on its six original networks, while keeping Robinhood factory history empty because those chains first deployed the current generation.

## 0.2.1

### Patch Changes

- c40ed96: Validate package publishing through the main-only npm-publish environment. Package runtime behavior is unchanged.

## 0.2.0

### Minor Changes

- f24c31f: Drop-in for every consumer: the SDK only adds exports, and the CLI only prints more.
  
  - SDK: `readTokenLinks` (and `AbxfsClient.readTokenLinks`) reads a project's `animation_url` and `external_url` from
    the renderer its token's metadata uses, so they are exactly what a marketplace shows. `orgMetaAbi` and
    `projectLinksAbi` are exported, mirrored from the contracts and checked like the other ABIs.
  - CLI: `upload`, `update` and `info` print where a project is (its token's two links; a content-only upload prints
    the root's gateway URL). Every transaction's full hash is printed, publish, tag and name included. The plan shows
    the likely cost at the current gas price beside the fee-ceiling maximum. A dry run with `--name` or `--project-id`
    lists the project's own transactions, so its count matches the real run.

## 0.1.1

### Patch Changes

- 47416ba: The README links to the specs by full URL, so the links work on npm and in an installed package, which does not ship
  `specs/`.

## 0.1.0

First release on npm.
