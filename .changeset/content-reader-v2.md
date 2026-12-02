---
"@artblocks/abxfs-sdk": minor
"@artblocks/abxfs-cli": minor
---

Add `ContentReaderV2` (`ContentReader`'s interface and, for content in ABX FS's own backends, its results and revert data, usually for a fraction of the gas) to the SDK and CLI: `ContractAddresses.contentReaderV2`, which `readNativeFile`, `readNativePath` and `readNativeFileRange` now use whenever the address book names it, else `contentReader` as before; `nativeContentReader(addresses)` names the reader they call. No chain lists `contentReaderV2` until a deployment there is verified, so no read changes until then. The CLI accepts a `contentReaderV2` address in config, and `abxfs dev --companion` deploys it locally.
