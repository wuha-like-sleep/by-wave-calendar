import { mkdir, mkdtemp, readFile, rename, rm, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, beforeEach, expect, it } from "vitest";
import { parseAndroidManifest } from "../src/lib/android_release.js";
import { clientReleaseStore } from "../src/lib/client_release_store.js";

let root: string;
let bundled: string;
const first = { versionCode: 25, versionName: "0.13.2", filename: "calendar.apk" };

beforeEach(async () => {
  root = await mkdtemp(path.join(tmpdir(), "bywave-release-"));
  bundled = path.join(root, "apps/android/releases/latest.json");
  await mkdir(path.dirname(bundled), { recursive: true });
  await writeFile(bundled, JSON.stringify(first));
});
afterEach(async () => { await rm(root, { recursive: true, force: true }); });

it("部署后读取同大小且时间戳相同的新清单，旧版暂停策略不再生效", async () => {
  const store = clientReleaseStore("android", parseAndroidManifest, root);
  const date = new Date("2026-11-15T00:00:00Z");
  await utimes(bundled, date, date);
  await store.setRollout(0, 25);
  expect((await store.getLatestRelease())?.rolloutPercent).toBe(0);
  const next = { ...first, versionCode: 27, versionName: "0.14.1" };
  await writeFile(bundled + ".new", JSON.stringify(next));
  await utimes(bundled + ".new", date, date);
  await rename(bundled + ".new", bundled);
  expect(await store.getLatestRelease()).toMatchObject({ ...next, rolloutPercent: 100 });
  expect(await store.setRollout(50, 25)).toBe("versionChanged");
});

it("同时编辑时只接受一次原始版本，保留管理员固定清单及后续放量", async () => {
  const store = clientReleaseStore("android", parseAndroidManifest, root);
  const pinned = parseAndroidManifest({ ...first, versionCode: 99, versionName: "1.0.0" }, new Date().toISOString())!;
  const results = await Promise.all([store.save(pinned, ""), store.setRollout(0, 25, ""), store.save(null, "")]);
  expect(results).toEqual([true, "versionChanged", false]);
  const { revision } = await store.state();
  await store.setRollout(20, 99, revision);
  const saved = JSON.parse(await readFile(path.join(root, "data/app-android-manifest.json"), "utf8"));
  expect(saved).toEqual({ ...pinned, rolloutPercent: 20 });
  expect((await store.state()).source).toBe("override");
});
