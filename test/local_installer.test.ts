import { createHash } from "node:crypto";
import { mkdtemp, open, rename, rm, symlink, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { checkLocalInstaller } from "../src/lib/local_installer.js";

vi.mock("node:fs/promises", async (load) => {
  const fs = await load<typeof import("node:fs/promises")>();
  return { ...fs, open: vi.fn(fs.open) };
});

const content = Buffer.from("local installer");
const sha256 = createHash("sha256").update(content).digest("hex");
const expected = { sizeBytes: content.length, sha256 };
let directory: string;
let file: string;

beforeEach(async () => {
  directory = await mkdtemp(path.join(tmpdir(), "bywave-installer-"));
  file = path.join(directory, "app.apk");
  await writeFile(file, content);
  vi.mocked(open).mockClear();
});

afterEach(async () => {
  await rm(directory, { recursive: true, force: true });
});

describe("local installer integrity", () => {
  it("supports legacy manifests and checks size before reading contents", async () => {
    expect(await checkLocalInstaller(file)).toBe("ok");
    expect(await checkLocalInstaller(file, { sizeBytes: 0, sha256: "" })).toBe("ok");
    expect(await checkLocalInstaller(file, { sizeBytes: 1 })).toBe("sizeMismatch");
    expect(await checkLocalInstaller(file, { sha256: "invalid" })).toBe("shaMismatch");
    await writeFile(file, "");
    expect(await checkLocalInstaller(file)).toBe("sizeMismatch");
    expect(open).not.toHaveBeenCalled();
  });

  it("shares a single hash across requests and rechecks the current manifest", async () => {
    const all = await Promise.all(Array.from({ length: 20 }, () => checkLocalInstaller(file, expected)));
    expect(all.every(result => result === "ok")).toBe(true);
    expect(await checkLocalInstaller(file, { sha256: sha256.toUpperCase() })).toBe("ok");
    expect(await checkLocalInstaller(file, { sha256: "0".repeat(64) })).toBe("shaMismatch");
    expect(open).toHaveBeenCalledTimes(1);
  });

  it("detects same-length overwrites and atomic replacements with a restored mtime", async () => {
    const date = new Date("2020-01-01T00:00:00Z");
    await utimes(file, date, date);
    expect(await checkLocalInstaller(file, expected)).toBe("ok");
    await writeFile(file, Buffer.alloc(content.length));
    await utimes(file, date, date);
    expect(await checkLocalInstaller(file, expected)).toBe("shaMismatch");
    const replacement = file + ".part";
    await writeFile(replacement, content);
    await utimes(replacement, date, date);
    await rename(replacement, file);
    expect(await checkLocalInstaller(file, expected)).toBe("ok");
    expect(open).toHaveBeenCalledTimes(3);
  });

  it("rejects symlinks, directories and missing files even without a checksum", async () => {
    const alias = path.join(directory, "link.apk");
    await symlink(file, alias);
    expect(await checkLocalInstaller(alias, expected)).toBe("unsafe");
    expect(await checkLocalInstaller(alias)).toBe("unsafe");
    const linkedDir = path.join(directory, "link-dir");
    await symlink(directory, linkedDir, "dir");
    expect(await checkLocalInstaller(path.join(linkedDir, "app.apk"), expected)).toBe("unsafe");
    expect(await checkLocalInstaller(directory)).toBe("unsafe");
    expect(await checkLocalInstaller(file + ".missing")).toBe("missing");
    expect(open).not.toHaveBeenCalled();
  });

  it("retries a failed read without caching the error", async () => {
    vi.mocked(open).mockRejectedValueOnce(new Error("busy"));
    expect(await checkLocalInstaller(file, expected)).toBe("unreadable");
    expect(await checkLocalInstaller(file, expected)).toBe("ok");
    expect(open).toHaveBeenCalledTimes(2);
  });

  it("binds a direct download to the checked file even when a replacement has identical bytes", async () => {
    const handle = await open(file, "r");
    try {
      const opened = await handle.stat({ bigint: true });
      expect(await checkLocalInstaller(file, expected, opened)).toBe("ok");
      const replacement = file + ".part";
      await writeFile(replacement, content);
      await rename(replacement, file);
      expect(await checkLocalInstaller(file, expected)).toBe("ok");
      expect(await checkLocalInstaller(file, expected, opened)).toBe("unreadable");
      expect(await checkLocalInstaller(file, {}, opened)).toBe("unreadable");
    } finally {
      await handle.close();
    }
  });

  it("does not cache an open descriptor after the path changes", async () => {
    const fs = await vi.importActual<typeof import("node:fs/promises")>("node:fs/promises");
    const replacement = file + ".part";
    await writeFile(replacement, Buffer.alloc(content.length));
    vi.mocked(open).mockImplementationOnce(async (...args) => {
      const handle = await fs.open(...args);
      await rename(replacement, file);
      return handle;
    });
    expect(await checkLocalInstaller(file, expected)).toBe("unreadable");
    expect(await checkLocalInstaller(file, expected)).toBe("shaMismatch");
  });
});
