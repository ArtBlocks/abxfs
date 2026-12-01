---
"@artblocks/abxfs-sdk": minor
---

ENS short links. `parseContentHost(host, base, { ens: true })` also parses `<label>.<content domain>` as the name `<label>.eth` (opt-in, and only after the project and root forms), with `ensNameForLabel`, `ensContentLabel` and `contentOrigin({ ensName })`. New `ens.ts`: the `io.abx.fs` record key, `formatEnsProjectRecord` / `parseEnsProjectRecord` for its CAIP-19 value (`eip155:<chain>/erc721:<org>/<token id>`), `readEnsProjectRecord` / `readEnsProject` (Universal Resolver, CCIP-Read off), and `planEnsTextWrite` / `simulateEnsTextWrite` / `sendEnsTextWrite`, which find the name's writable resolver (the ENSv2 setter, or the v1 resolver behind a name not yet migrated) and refuse a wallet client on another chain.
