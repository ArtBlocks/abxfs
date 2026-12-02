---
"@artblocks/abxfs-sdk": minor
---

List `ContentReaderV2` in the address book: it is deployed and verified at `0xF4375c699bBBb0eD6F2F837e5cFb0b4aFe64DDAd` on all eight canonical chains, so `contentReaderV2` is now set on every one of them, and `readNativeFile`, `readNativePath` and `readNativeFileRange` read through it instead of `ContentReader`.
