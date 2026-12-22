import { isServableApkName, type AndroidRelease } from "./android_release.js";
import { isServableBinaryName, type DesktopRelease } from "./desktop_release.js";

// Match the limits enforced by the installed updaters before accepting a
// new override. Keep old manifests readable and allow local files to be
// staged after the manifest has been saved.
export function canInstallRelease(release: AndroidRelease | DesktopRelease): boolean {
  const { versionCode, versionName, minSupportedVersionCode } = release;
  if (!Number.isInteger(versionCode) || versionCode <= 0 || versionCode > 2147483647 || !versionName.trim()
    || !Number.isInteger(minSupportedVersionCode) || minSupportedVersionCode < 1
    || minSupportedVersionCode > versionCode) return false;
  const extensions: Record<string, string> = { mac: ".dmg", macIntel: ".dmg", win: ".msi", linux: ".deb" };
  const assets = "assets" in release ? release.assets : { android: release };
  return Object.keys(assets).length > 0 && Object.entries(assets).every(([platform, asset]) => {
    const android = platform === "android";
    const limit = (android ? 512 : 1024) * 1024 * 1024;
    if (!Number.isInteger(asset.sizeBytes) || asset.sizeBytes <= 0 || asset.sizeBytes > limit
      || !/^[a-f0-9]{64}$/i.test(asset.sha256)) return false;
    if (!asset.downloadUrl && !asset.filename) return false;
    if (asset.filename && !(android ? isServableApkName(asset.filename)
      : isServableBinaryName(asset.filename) && asset.filename.toLowerCase().endsWith(extensions[platform]!))) return false;
    for (const raw of [asset.downloadUrl, asset.mirrorUrl]) {
      if (!raw) continue;
      try {
        const url = new URL(raw);
        if (url.protocol !== "https:" || !raw.startsWith("https://") || url.username || url.password
          || /[\\\s#]/.test(raw) || (!android && !url.pathname.toLowerCase().endsWith(extensions[platform]!))) return false;
      } catch { return false; }
    }
    return true;
  });
}
