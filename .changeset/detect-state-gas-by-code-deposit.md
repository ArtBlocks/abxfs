---
"@artblocks/abxfs-sdk": patch
"@artblocks/abxfs-cli": patch
---

Detect state gas from the marginal cost of storing contract code so a rollup's fixed posting fee cannot select the wrong gas schedule. Upload and update use the same schedule for previews and writes, including overlay updates.

Single-file uploads check that each missing chunk fits the supplied simulation and block limits before sending.
