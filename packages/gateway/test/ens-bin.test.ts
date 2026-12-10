/**
 * `--ens-parents` through the real executable, from `dist` as installed: build first
 * (`pnpm --filter @artblocks/abxfs-gateway build`). A missing `dist` skips these.
 */
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const BIN = resolve(__dirname, "../dist/bin/gateway.js");
const run = (args: string[], env: Record<string, string> = {}) =>
  spawnSync(process.execPath, [BIN, ...args], { encoding: "utf8", timeout: 30_000, env: { ...process.env, ABXFS_RPC_URL: "", ...env } });

describe.skipIf(!existsSync(BIN))("abxfs-gateway --ens-parents", () => {
  it("is documented", () => {
    const r = run(["--help"]);
    expect(r.status).toBe(0);
    expect(r.stdout).toMatch(/--ens-parents <name>,…/);
    expect(r.stdout).toMatch(/ens:<chain>:<name>\.<parent>\.eth/);
  });

  it("refuses a parent that is not one label, naming the flag or the variable it came from", () => {
    for (const bad of ["tinyuri.eth", "-a", "Tiny", "a,,b"]) {
      const r = run(["--content-domain", "c.example", "--ens", "ethereum", `--ens-parents=${bad}`, "--port", "0"]);
      expect(r.status, bad).toBe(2);
      expect(r.stderr, bad).toMatch(/--ens-parents expects single labels/);
    }
    const r = run(["--content-domain", "c.example", "--ens", "ethereum", "--port", "0"], { ABXFS_ENS_PARENTS: "a.b" });
    expect(r.status).toBe(2);
    expect(r.stderr).toMatch(/ABXFS_ENS_PARENTS expects single labels/);
  });

  it("refuses parents without --ens", () => {
    const r = run(["--content-domain", "c.example", "--ens-parents", "tinyuri", "--port", "0"]);
    expect(r.status).toBe(2);
    expect(r.stderr).toMatch(/--ens-parents answers subnames of ENS names, and --ens is not given/);
  });
});
