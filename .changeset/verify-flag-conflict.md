---
"@artblocks/abxfs-cli": patch
---

`abxfs verify` now rejects `--on-chain` combined with `--local` up front, with an error naming both flags.
