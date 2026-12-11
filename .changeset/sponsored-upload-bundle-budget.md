---
"@artblocks/abxfs-cli": patch
"@artblocks/abxfs-sdk": patch
---

Split large creator-wallet uploads and updates on Base Sepolia before submission. Previews and writes use smaller batches to leave room for bundler overhead, and the content writer can split a batch when the RPC estimate is higher than planned.
