/**
 * Where a project's content is served: one HOST per project.
 *
 * A website hosted on ABX FS uses root-absolute links (`/style.css`), and project code is attacker
 * controlled. Both are solved by giving every project its own origin, so a project is served at
 *
 *     https://<chain>-<org>-<id>.<content domain>/            the project's latest version
 *     https://<chain>-<org>-<id>-v<n>.<content domain>/       a pinned version (permalink)
 *     https://<chain>-<base32 root>.<content domain>/         raw content by root, no project
 *
 * and the app's own origin serves none of it. The label is the project's whole identity (token ids
 * repeat across orgs and orgs across chains), it is a single DNS label so ONE wildcard certificate
 * covers every project, and it is at most 63 characters:
 *
 *     chain (1-10 digits) + '-' + org (40 hex, lowercase, no 0x) + '-' + id (1-10 digits) + '-v' + n
 *     chain (1-10 digits) + '-' + root (52 base32 characters)
 *
 * A root names the chain it is read from, like a project does. The same bytes have the same root on every chain, so
 * the chain does not identify the content; it says where to read it, so a gateway asks one chain, not every one.
 *
 * Parsing is deliberately strict and canonical: a single spelling per project. A second spelling
 * (`+84532`, `0x14a34`, leading zeros, a `0x` prefix on the address) is how a deny list gets walked around,
 * so none is accepted here, and everything that needs "which project is this?" derives it from THIS parse and
 * nowhere else. (Hostnames are case-insensitive on the wire, so the host is lowercased first: an uppercase spelling
 * is the same project, with the same filter subjects, not a second spelling.)
 *
 * Tags are not addressable by host (a tag may contain characters a hostname cannot); a tag's content is
 * reachable at the version it points to.
 *
 * A gateway may also serve ENS short links, `https://<label>.<content domain>/` for `<label>.eth` (`ens.ts`). That form
 * is opt-in (`{ ens: true }`) and parsed LAST: a label shaped like a project or a root is always that, never a name.
 * It is the one host that names no chain: the gateway reads the name on the ENS chain it was configured with, and the
 * name's `io.abx.fs` record names the project's chain. A gateway may also list parent names (`{ ensParents:
 * ["tinyuri"] }`): then `https://<label>.tinyuri.<content domain>/` stands for `<label>.tinyuri.eth`. Only listed
 * parents parse, so every other two-label host stays a 404.
 */
import type { Address } from "viem";

import { asAbxfsCid, type AbxfsCid } from "./types.js";

export interface ContentProject {
  chainId: number;
  org: Address | string;
  tokenId: bigint | number;
  /** Pin a version (1-based). Omit to follow the head. */
  version?: number;
}

export type ParsedContentLabel =
  | { kind: "project"; chainId: number; org: Address; tokenId: bigint; version?: number }
  | { kind: "root"; chainId: number; rootCid: AbxfsCid };

/**
 * An ENS short link: `name` is `<label>.eth`, or `<label>.<parent>.eth` under a listed parent. Only when parsing with
 * `{ ens: true }`.
 */
export type ParsedEnsLabel = { kind: "ens"; name: string };

export interface ContentHostOptions {
  /** Also parse ENS short links (`<label>.<content domain>` for `<label>.eth`). Off unless asked for. */
  ens?: boolean;
  /**
   * With `ens`, also parse `<label>.<parent>.<content domain>` as `<label>.<parent>.eth` for these parents (single
   * labels, e.g. `tinyuri` for `tinyuri.eth`).
   */
  ensParents?: readonly string[];
}

const MAX_CHAIN_DIGITS = 10;
const MAX_ID_DIGITS = 10;

/** DNS: a label is at most 63 octets. */
const MAX_LABEL = 63;

const PROJECT_LABEL = new RegExp(
  `^([1-9][0-9]{0,${MAX_CHAIN_DIGITS - 1}})-([0-9a-f]{40})-(0|[1-9][0-9]{0,${MAX_ID_DIGITS - 1}})(?:-v([1-9][0-9]{0,8}))?$`,
);
const ROOT_LABEL = new RegExp(`^([1-9][0-9]{0,${MAX_CHAIN_DIGITS - 1}})-([a-z2-7]{52})$`);
/**
 * A `.eth` label that is also one hostname label: letters, digits and hyphens, no hyphen at either end. ENSIP-15
 * normalizes such a label to itself, except one with `--` as its 3rd and 4th characters (`xn--…`), which it refuses.
 */
const ENS_LABEL = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;

/** Whether `label` is one ENS label that is also one hostname label, and that ENSIP-15 leaves unchanged. */
export function isEnsHostLabel(label: string): boolean {
  return ENS_LABEL.test(label) && label.slice(2, 4) !== "--";
}

/** The `.eth` name a short-link label stands for, or null when the label cannot be one. */
export function ensNameForLabel(label: string): string | null {
  if (!isEnsHostLabel(label)) return null;
  if (PROJECT_LABEL.test(label) || ROOT_LABEL.test(label)) return null;
  return `${label}.eth`;
}

/**
 * The short-link host prefix for an ENS name: `abxfs` for `abxfs.eth`, `my-project.tinyuri` for
 * `my-project.tinyuri.eth`. A subname has a short link only on a gateway that lists its parent. Throws for a name that
 * has none: a deeper subname, another TLD, a label outside `a-z0-9-` (a gateway never serves it), or a `<label>.eth`
 * shaped like a project or root host.
 */
export function ensContentLabel(name: string): string {
  const m = /^(?:([^.]+)\.)?([^.]+)\.eth$/.exec(name);
  const ok = m && (m[1] === undefined ? ensNameForLabel(m[2]!) !== null : isEnsHostLabel(m[1]) && isEnsHostLabel(m[2]!));
  if (!ok) {
    throw new Error(
      `${JSON.stringify(name)} has no short link: only <label>.eth and <label>.<parent>.eth names whose labels are lowercase ` +
        "letters, digits and hyphens (no hyphen at either end, no '--' as the 3rd and 4th characters) are served",
    );
  }
  return name.slice(0, -".eth".length);
}

/**
 * A project title as a short-link label: `My awesome project!` becomes `my-awesome-project`. Accents are dropped,
 * every other run of characters outside `a-z0-9` becomes one hyphen, and the result is cut to `maxLength` (at most
 * 63). Null when nothing is left (an all-emoji or non-Latin title).
 */
export function ensLabelFromTitle(title: string, maxLength = MAX_LABEL): string | null {
  const max = Math.min(Math.max(1, Math.floor(maxLength)), MAX_LABEL);
  const slug = title
    .normalize("NFKD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, max)
    .replace(/-+$/, "");
  return slug === "" ? null : slug;
}

/**
 * The `n`th candidate for a label that may be taken: `base` for 1, then `base-2`, `base-3`, …, cutting `base` so the
 * result still fits 63 characters. Throws for a `base` that is not a label or an `n` below 1.
 */
export function ensLabelCandidate(base: string, n: number): string {
  if (!isEnsHostLabel(base)) throw new Error(`not a short-link label: ${JSON.stringify(base)}`);
  if (!Number.isSafeInteger(n) || n < 1) throw new Error(`candidate number must be 1 or more, got ${n}`);
  if (n === 1) return base;
  const suffix = `-${n}`;
  const stem = base.slice(0, MAX_LABEL - suffix.length).replace(/-+$/, "");
  return `${stem}${suffix}`;
}

const B32 = "abcdefghijklmnopqrstuvwxyz234567";

/** RFC 4648 base32, lowercase, no padding. 32 bytes is 52 characters, which fits one DNS label. */
function base32Encode(bytes: Uint8Array): string {
  let out = "";
  let bits = 0;
  let value = 0;
  for (const b of bytes) {
    value = (value << 8) | b;
    bits += 8;
    while (bits >= 5) {
      out += B32[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  if (bits > 0) out += B32[(value << (5 - bits)) & 31];
  return out;
}

function base32Decode(s: string): Uint8Array | null {
  let bits = 0;
  let value = 0;
  const out: number[] = [];
  for (const ch of s) {
    const v = B32.indexOf(ch);
    if (v < 0) return null;
    value = (value << 5) | v;
    bits += 5;
    if (bits >= 8) {
      out.push((value >>> (bits - 8)) & 255);
      bits -= 8;
    }
  }
  // The leftover bits must be zero, or two different strings would decode to the same bytes.
  if ((value & ((1 << bits) - 1)) !== 0) return null;
  return Uint8Array.from(out);
}

/** The single DNS label for a project (and optionally a pinned version). Throws on malformed input. */
export function contentLabel(p: ContentProject): string {
  const org = String(p.org).toLowerCase();
  if (!/^0x[0-9a-f]{40}$/.test(org)) throw new Error(`not an org address: ${String(p.org)}`);
  checkChainId(p.chainId);
  const id = BigInt(p.tokenId);
  if (id < 0n || id.toString().length > MAX_ID_DIGITS) throw new Error(`token id out of range: ${p.tokenId}`);
  let label = `${p.chainId}-${org.slice(2)}-${id}`;
  if (p.version !== undefined) {
    if (!Number.isSafeInteger(p.version) || p.version < 1 || String(p.version).length > 9) {
      throw new Error(`version out of range: ${p.version}`);
    }
    label += `-v${p.version}`;
  }
  if (label.length > MAX_LABEL) throw new Error(`label would be ${label.length} characters; the DNS limit is ${MAX_LABEL}`);
  return label;
}

function checkChainId(chainId: number): void {
  if (!Number.isSafeInteger(chainId) || chainId < 1 || String(chainId).length > MAX_CHAIN_DIGITS) {
    throw new Error(`chain id out of range: ${chainId}`);
  }
}

/** The label for raw content by root CID, read on `chainId`: no project, no org. */
export function rootContentLabel(chainId: number, rootCid: AbxfsCid): string {
  checkChainId(chainId);
  const hex = asAbxfsCid(rootCid).slice(2);
  const bytes = new Uint8Array(32);
  for (let i = 0; i < 32; i++) bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return `${chainId}-${base32Encode(bytes)}`;
}

/**
 * Parse one DNS label. `null` for anything that is not the canonical spelling of a project or root, or (with
 * `{ ens: true }`) of an ENS short link.
 */
export function parseContentLabel(label: string, options?: ContentHostOptions & { ens?: false }): ParsedContentLabel | null;
export function parseContentLabel(label: string, options: ContentHostOptions): ParsedContentLabel | ParsedEnsLabel | null;
export function parseContentLabel(label: string, options: ContentHostOptions = {}): ParsedContentLabel | ParsedEnsLabel | null {
  if (label.length > MAX_LABEL) return null;
  const parsed = parseAddressLabel(label);
  if (parsed || !options.ens) return parsed;
  const name = ensNameForLabel(label);
  return name ? { kind: "ens", name } : null;
}

function parseAddressLabel(label: string): ParsedContentLabel | null {
  const m = PROJECT_LABEL.exec(label);
  if (m) {
    const chainId = Number(m[1]);
    if (!Number.isSafeInteger(chainId)) return null;
    return {
      kind: "project",
      chainId,
      org: `0x${m[2]}` as Address,
      tokenId: BigInt(m[3]!),
      ...(m[4] !== undefined ? { version: Number(m[4]) } : {}),
    };
  }
  const r = ROOT_LABEL.exec(label);
  if (r) {
    const chainId = Number(r[1]);
    if (!Number.isSafeInteger(chainId)) return null;
    const bytes = base32Decode(r[2]!);
    if (!bytes || bytes.length !== 32) return null;
    const hex = `0x${Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("")}`;
    try {
      return { kind: "root", chainId, rootCid: asAbxfsCid(hex as `0x${string}`) };
    } catch {
      return null;
    }
  }
  return null;
}

/**
 * Parse a request `Host` into a project or root, given the content domain it is served under.
 *
 * `baseHost` is the content domain with its port when it has one (`abxfs-content.example`,
 * `localhost:3001`). The host must be EXACTLY one label under it (or, with `ens` and `ensParents`, a label under a
 * listed parent): any other `a.b.<base>`, `<base>` itself or another domain return `null`. Hostnames are case-insensitive on the wire, so the host is lowercased first: an
 * uppercase spelling parses as the same project, and only the canonical label (in lowercase) is ever built.
 */
export function parseContentHost(
  host: string | null | undefined,
  baseHost: string,
  options?: ContentHostOptions & { ens?: false },
): ParsedContentLabel | null;
export function parseContentHost(
  host: string | null | undefined,
  baseHost: string,
  options: ContentHostOptions,
): ParsedContentLabel | ParsedEnsLabel | null;
export function parseContentHost(
  host: string | null | undefined,
  baseHost: string,
  options: ContentHostOptions = {},
): ParsedContentLabel | ParsedEnsLabel | null {
  if (!host) return null;
  const h = host.toLowerCase();
  const base = baseHost.toLowerCase();
  const suffix = `.${base}`;
  if (!h.endsWith(suffix)) return null;
  const label = h.slice(0, h.length - suffix.length);
  if (label.length === 0) return null;
  const dot = label.indexOf(".");
  if (dot < 0) return parseContentLabel(label, options);
  // `<label>.<parent>`: a short link under a listed parent, and nothing else.
  if (!options.ens || !options.ensParents?.length) return null;
  const sub = label.slice(0, dot);
  const parent = label.slice(dot + 1);
  if (!isEnsHostLabel(sub) || !isEnsHostLabel(parent) || !options.ensParents.includes(parent)) return null;
  return { kind: "ens", name: `${sub}.${parent}.eth` };
}

/** A DNS name (labels of letters, digits, hyphens; no trailing dot) with an optional port. Nothing else may follow `<label>.`. */
export function isValidBaseHost(baseHost: string): boolean {
  if (typeof baseHost !== "string" || baseHost.length === 0 || baseHost.length > 253 + 6) return false;
  return /^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?::[0-9]{1,5})?$/i.test(baseHost);
}

/** `https://<label>.<base>` (no trailing slash). `scheme` defaults to https; `http` is for local dev only. */
export function contentOrigin(
  target: ContentProject | { chainId: number; rootCid: AbxfsCid } | { ensName: string },
  baseHost: string,
  scheme: "https" | "http" = "https",
): string {
  if (scheme !== "https" && scheme !== "http") throw new Error(`content scheme must be https or http, got ${String(scheme)}`);
  if (!isValidBaseHost(baseHost)) throw new Error(`not a valid content host: ${JSON.stringify(baseHost)}`);
  const label =
    "ensName" in target
      ? ensContentLabel(target.ensName)
      : "rootCid" in target
        ? rootContentLabel(target.chainId, target.rootCid)
        : contentLabel(target);
  return `${scheme}://${label}.${baseHost}`;
}
