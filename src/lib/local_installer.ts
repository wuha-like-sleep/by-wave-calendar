import { createHash } from "node:crypto";
import { constants, type BigIntStats } from "node:fs";
import { lstat, open } from "node:fs/promises";
import { dirname } from "node:path";

export interface InstallerIntegrity {
  sizeBytes?: number;
  sha256?: string;
}

export type InstallerStatus = "ok" | "missing" | "unsafe" | "sizeMismatch" | "shaMismatch" | "unreadable";

// Keep the actual digest, not the result of comparing it to a particular
// manifest. A release can change while the file on disk stays the same.
const digests = new Map<string, { stamp: string; result: Promise<string> }>();
const maxEntries = 64;

function fingerprint(file: BigIntStats): string {
  return [file.dev, file.ino, file.size, file.ctimeNs, file.mtimeNs].join(":");
}

async function readDigest(filePath: string, stamp: string): Promise<string> {
  const file = await open(filePath, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const opened = await file.stat({ bigint: true });
    if (!opened.isFile() || fingerprint(opened) !== stamp) throw new Error("Installer changed before reading");
    const hash = createHash("sha256");
    for await (const chunk of file.createReadStream({ autoClose: false })) hash.update(chunk);
    // A rename can leave the descriptor pointing to a perfectly intact old
    // file. Check the current directory entry before caching its digest.
    const current = await lstat(filePath, { bigint: true });
    if (!current.isFile() || fingerprint(current) !== stamp) throw new Error("Installer changed while reading");
    return hash.digest("hex");
  } finally {
    await file.close();
  }
}

async function cachedDigest(filePath: string, stamp: string): Promise<string> {
  const cached = digests.get(filePath);
  if (cached?.stamp === stamp) return cached.result;
  digests.delete(filePath);
  if (digests.size >= maxEntries) {
    const oldest = digests.keys().next().value;
    if (oldest !== undefined) digests.delete(oldest);
  }
  const result = readDigest(filePath, stamp);
  digests.set(filePath, { stamp, result });
  try {
    return await result;
  } catch (error) {
    if (digests.get(filePath)?.result === result) digests.delete(filePath);
    throw error;
  }
}

/** Callers resolve a platform-approved filename inside the installer directory.
 * For direct downloads, pass the stat of the descriptor used for streaming.
 * Old manifests can omit either check, with size 0 denoting unknown size. */
export async function checkLocalInstaller(
  filePath: string,
  expected: InstallerIntegrity = {},
  opened?: BigIntStats,
): Promise<InstallerStatus> {
  try {
    if (!(await lstat(dirname(filePath))).isDirectory()) return "unsafe";
    const file = await lstat(filePath, { bigint: true });
    if (!file.isFile() || (opened && !opened.isFile())) return "unsafe";
    const stamp = fingerprint(file);
    if (opened && fingerprint(opened) !== stamp) return "unreadable";
    const { sizeBytes, sha256 } = expected;
    if (file.size === 0n) return "sizeMismatch";
    if (sizeBytes != null && sizeBytes !== 0 &&
        (!Number.isSafeInteger(sizeBytes) || BigInt(sizeBytes) !== file.size)) return "sizeMismatch";
    if (!sha256) return "ok";
    if (!/^[a-f0-9]{64}$/i.test(sha256)) return "shaMismatch";
    const actual = await cachedDigest(filePath, stamp);
    return actual === sha256.toLowerCase() ? "ok" : "shaMismatch";
  } catch (error) {
    const code = (error as NodeJS.ErrnoException).code;
    if (code === "ENOENT") return "missing";
    return code === "ELOOP" ? "unsafe" : "unreadable";
  }
}
