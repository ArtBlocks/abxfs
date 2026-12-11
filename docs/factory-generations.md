# Factory generations

`OrgFactory` keeps its wiring in immutables. When it creates an org, it locks and renounces it: `lockTokenURI`,
`lockContractURI`, every contract field, param hooks, script and dependencies. An org therefore keeps, forever, what
its factory froze:

- the ABX series factory, the token metadata renderer and the seed source (`OrgFactory` constructor arguments);
- the content stores and `OrgMeta`;
- the project hook, enumeration, minter, card, traits and links bound to the factory;
- the presentation (`ProjectPresentation`) and the reader it was built over.

A better version of any of these reaches **only orgs created by a new factory**, the next generation. Existing orgs
keep working unchanged, and their generation stays in the registry's `previousGenerations` (see `AGENTS.md`,
"Supported factory generations stay in the registry"). The steps to ship a generation are in the deploy runbook.

This file is the changelog of generations: what each one changed, and what has merged since the current one that
only a new factory can ship. Candidates still under discussion are tracked in GitHub Issues
([#61](https://github.com/ArtBlocks/abxfs/issues/61) for the next generation), not here.

## History

| Generation | Source | Networks | Changed |
| --- | --- | --- | --- |
| `abx-fs-freeze-3` | tag `abx-fs-freeze-3` (2026-11-04) | six (not Robinhood or Robinhood Testnet) | The original factory. Kept in `previousGenerations`. |
| `abx-fs-presentation-2` (current) | tag `abx-fs-presentation-2` (2026-11-10); the same sources landed on main through #26 | all eight | Added `ContentReader`, `ProjectPresentation` and `AbxContentReader`. `OrgFactory` gained its seventh argument, `presentation`, which serves `animation_url`. |

## Unreleased

Merged changes that can only reach orgs through a new factory, waiting for the next generation. Each entry names the
frozen component, what changes and why, and links its pull request.

None yet. The open candidates (a `ContentReaderV2`-based presentation, and ABX's token metadata renderer v2) are on
#61; each adds its entry here in the pull request that merges it.

## Outside generations

Merged changes that ship without a new factory, because nothing an org froze depends on them.

- **`FileDataReader`** (#49; deployed on all eight networks, #58): a file's stored data for any codec, in one call.
- **`ContentReaderV2`** (#59; deployed on all eight networks): `ContentReader`'s interface and, for content in ABX FS's own backends,
  its results, usually for a fraction of the gas. Clients and new contracts move to it by changing an address. The
  current generation's presentation stays on `ContentReader`, which keeps working; a presentation over
  `ContentReaderV2` needs the next generation (#61).
- **The IPFS CID resolver**: a replaceable companion; no contract stores its address.
- **`EnsSubnameIssuer`** (not deployed): write-once ENS short links under one parent name (`<label>.<parent>.eth`'s
  `io.abx.fs` record, written only when the name has none), deployed on Ethereum by the parent's owner. Nothing an org
  froze calls it.

## Keeping this current

When a pull request changes anything listed at the top, or adds a replacement for one, it adds an entry under
"Unreleased" in the same pull request and links itself on the next generation's tracking issue. Companions and
off-chain changes that need no new factory go under "Outside generations". When a generation ships, add its row to the
history (its tag, networks and what changed), move the entries it shipped into that row, and open the next tracking
issue.
