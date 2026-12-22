import { createHash, randomUUID } from "node:crypto";
import { mkdir, readFile, rename, rm, stat, writeFile } from "node:fs/promises";
import path from "node:path";
import type { RolloutPlatform } from "./rollout.js";

interface Release {
  versionCode: number;
  versionName: string;
  rolloutPercent: number;
}

interface Rollout extends Release {
  kind: "rollout";
}

function isRollout(value: unknown): value is Rollout {
  const policy = value as Partial<Rollout> | null;
  return policy?.kind === "rollout" && Number.isSafeInteger(policy.versionCode)
    && typeof policy.versionName === "string" && typeof policy.rolloutPercent === "number"
    && Number.isInteger(policy.rolloutPercent) && policy.rolloutPercent >= 0 && policy.rolloutPercent <= 100;
}

/** A full local manifest deliberately pins a release. A rollout applies only to
 * the indicated bundled release, so setting 100% cannot pin a previous build. */
export function clientReleaseStore<T extends Release>(
  platform: RolloutPlatform,
  parse: (value: unknown, fallbackReleasedAt: string) => T | null,
  root = process.cwd(),
) {
  const bundledPath = path.join(root, "apps", platform, "releases", "latest.json");
  const localPath = path.join(root, "data", `app-${platform}-manifest.json`);
  const cache = new Map<string, { stamp: string; raw: string; revision: string; release: T | null; rollout: Rollout | null }>();

  async function read(file: string) {
    try {
      const info = await stat(file, { bigint: true });
      const stamp = `${info.ino}:${info.size}:${info.mtimeNs}:${info.ctimeNs}`;
      const previous = cache.get(file);
      if (previous?.stamp === stamp) return previous;
      const raw = await readFile(file, "utf8");
      let value: unknown;
      try { value = JSON.parse(raw); } catch { value = null; }
      const rollout = file === localPath && isRollout(value) ? value : null;
      const release = rollout ? null : parse(value, info.mtime.toISOString());
      const revision = createHash("sha256").update(raw).digest("hex");
      const entry = { stamp, raw, release, rollout, revision };
      cache.set(file, entry);
      return entry;
    } catch (error) {
      cache.delete(file);
      if ((error as NodeJS.ErrnoException).code === "ENOENT") return null;
      // A damaged or unreadable override must not disable the bundled release.
      return { raw: "", release: null, rollout: null, revision: "unreadable" };
    }
  }

  async function state() {
    const [bundled, local] = await Promise.all([read(bundledPath), read(localPath)]);
    const committed = bundled?.release ?? null;
    const policy = local?.rollout;
    const rolloutOnly = !!policy && !!committed && policy.versionCode === committed.versionCode
      && policy.versionName === committed.versionName;
    const live = rolloutOnly ? { ...committed, rolloutPercent: policy.rolloutPercent } : local?.release ?? committed;
    return {
      live, committed, rolloutOnly,
      // Restoring the bundled release is safe only when both sides still
      // match what the administrator reviewed in the confirmation dialog.
      revision: createHash("sha256")
        .update([platform, bundled?.revision ?? "-", local?.revision ?? "-"].join(":")).digest("hex"),
      source: local?.release ? "override" : committed ? "committed" : "none",
      invalidOverride: !!local && !local.release && !policy,
      overrideRaw: policy ? null : local?.raw ?? null,
    };
  }

  // Serialize read-modify-write operations per platform, including concurrent
  // requests from two admin tabs. Readers only see complete files.
  let pending = Promise.resolve();
  function serialize<R>(work: () => Promise<R>): Promise<R> {
    const next = pending.then(work);
    pending = next.then(() => undefined, () => undefined);
    return next;
  }

  async function replace(value: T | Rollout | null) {
    if (value === null) {
      await rm(localPath, { force: true });
    } else {
      await mkdir(path.dirname(localPath), { recursive: true });
      const temp = localPath + "." + randomUUID() + ".tmp";
      try {
        await writeFile(temp, JSON.stringify(value, null, 2) + "\n", { flag: "wx", mode: 0o600 });
        await rename(temp, localPath);
      } finally {
        await rm(temp, { force: true });
      }
    }
    cache.delete(localPath);
  }

  function save(release: T | null, expectedRevision?: string) {
    return serialize(async () => {
      if (expectedRevision !== undefined && (await state()).revision !== expectedRevision) return false;
      await replace(release);
      return true;
    });
  }

  function setRollout(percent: number, expectedCode?: number, expectedRevision?: string) {
    return serialize(async () => {
      if (!Number.isInteger(percent) || percent < 0 || percent > 100) return "badRollout" as const;
      const { live, committed, source, invalidOverride, revision } = await state();
      if (!live) return "noManifestYet" as const;
      if (invalidOverride) return "currentUnreadable" as const;
      if (expectedCode !== undefined && live.versionCode !== expectedCode) return "versionChanged" as const;
      if (expectedRevision !== undefined && revision !== expectedRevision) return "versionChanged" as const;
      const { versionCode, versionName } = live;
      if (source === "override") {
        await replace({ ...live, rolloutPercent: percent });
      } else if (percent === committed?.rolloutPercent) {
        await replace(null);
      } else {
        await replace({ kind: "rollout", versionCode, versionName, rolloutPercent: percent });
      }
      return { versionCode };
    });
  }

  return {
    state, setRollout, save,
    getLatestRelease: async () => (await state()).live,
  };
}
