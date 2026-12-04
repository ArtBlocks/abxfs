---
"@artblocks/abxfs-cli": minor
---

Add `abxfs update --embedded`: publish a full replacement or `--overlay` to an existing project with your ABX creator wallet, on the same networks as `upload --embedded`. The org is resolved through its factory generation, the wallet's ownership of the project is checked before any paid write, dry runs never open a signer, and the wallet session is released when the command ends.
