import { expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { parseAndroidManifest } from "../src/lib/android_release.js";
import { parseDesktopManifest } from "../src/lib/desktop_release.js";
import { canInstallRelease } from "../src/lib/client_release_validation.js";

const at = new Date().toISOString();
const android = parseAndroidManifest(JSON.parse(readFileSync("apps/android/releases/latest.json", "utf8")), at)!;
const desktop = parseDesktopManifest(JSON.parse(readFileSync("apps/desktop/releases/latest.json", "utf8")), at)!;

it("接受已发布的真实安装包和等待上传的本地包", () => {
  expect(canInstallRelease(android)).toBe(true);
  expect(canInstallRelease(desktop)).toBe(true);
  expect(canInstallRelease({ ...android, downloadUrl: "", filename: "ByWave.apk" })).toBe(true);
});

it("拒绝客户端无法校验、下载或识别的安装包", () => {
  for (const patch of [
    { downloadUrl: "https://example.com/file#fragment" }, { mirrorUrl: "https://user@example.com/file" },
    { sha256: "abcd" }, { versionCode: 1.5 }, { minSupportedVersionCode: android.versionCode + 1 },
    { sizeBytes: 0 }, { sizeBytes: 512 * 1024 * 1024 + 1 }, { versionName: "  " },
    { downloadUrl: "", filename: "../app.apk" },
  ]) expect(canInstallRelease({ ...android, ...patch })).toBe(false);
  const win = desktop.assets.win!;
  for (const patch of [{ sizeBytes: 0 }, { downloadUrl: "https://example.com/win.dmg" }, { filename: "x.deb" }]) {
    expect(canInstallRelease({ ...desktop, assets: { ...desktop.assets, win: { ...win, ...patch } } })).toBe(false);
  }
});
