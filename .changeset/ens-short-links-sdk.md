---
"@artblocks/abxfs-sdk": minor
---

ENS short links. `parseContentHost(host, base, { ens: true })` and `parseContentLabel(label, { ens: true })` also parse `<label>.<content domain>` as the name `<label>.eth` (opt-in, and only after the project and root forms), returning the new `ParsedEnsLabel`; without `{ ens: true }` their return type is unchanged. Also `ensNameForLabel`, `ensContentLabel` and `contentOrigin({ ensName })`. New `ens.ts`: the `io.abx.fs` record key, `formatEnsProjectRecord` / `parseEnsProjectRecord` for its CAIP-19 value (`eip155:<chain>/erc721:<org>/<token id>`), and `readEnsProjectRecord` / `readEnsProject` (Universal Resolver, CCIP-Read off). The SDK does not write ENS records.
