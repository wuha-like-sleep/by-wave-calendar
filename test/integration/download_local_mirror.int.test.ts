// 下载页给的是本站链接还是 GitHub 链接 —— 从 HTTP 打进去看真实 HTML。
//
// ── 为什么这一档必须真的放一个文件进去 ────────────────────────────────
//
// 判据是「这台服务器上到底有没有这个安装包」，**不能靠清单里有没有 filename
// 推断**：清单是上游给的，filename 一定有，而文件在不在这台服务器上完全是
// 另一回事。推断的话国内用户点了会撞 404 —— 比老老实实给 GitHub 链接还糟。
//
// 所以下面每一条都真的往 data/desktop-binaries/ 里落一个文件（或者不落），
// 再看页面上出来的是什么。

import { vi, beforeAll, afterAll, beforeEach, afterEach, describe, it, expect } from "vitest";

vi.mock("../../src/db/client.js", async () => {
  const h = await import("./harness.js");
  return { db: h.db, schema: h.schema };
});

vi.mock("../../src/lib/ios_store_release.js", async (original) => ({
  ...await original<typeof import("../../src/lib/ios_store_release.js")>(),
  publicIosStoreVersion: async () => "1.8.2",
}));

import Fastify, { type FastifyInstance } from "fastify";
import cookie from "@fastify/cookie";
import formbody from "@fastify/formbody";
import view from "@fastify/view";
import ejs from "ejs";
import { createHash } from "node:crypto";
import path from "node:path";
import { writeFile, rm, mkdir } from "node:fs/promises";
import { ensureSchema, resetDb, pg } from "./harness.js";

process.env.PUBLIC_BASE_URL ??= "http://localhost:3000";
process.env.DATABASE_URL ??= "postgres://integration-test/unused";
process.env.SESSION_SECRET ??= "0123456789abcdef0123456789abcdef0123456789";

const { webRoutes } = await import("../../src/web/index.js");

const VIEWS = path.resolve("src/views");
const DESKTOP_DIR = path.resolve("data/desktop-binaries");
const MANIFEST = path.resolve("data/app-desktop-manifest.json");
const DMG = "ByWaveCalendar-9.9.9-arm64.dmg";
const CONTENT = Buffer.from("desktop-installer-fixture");
const SHA256 = createHash("sha256").update(CONTENT).digest("hex");
const GITHUB_URL = `https://github.com/example/repo/releases/download/v9.9.9/${DMG}`;

let app: FastifyInstance;

async function buildApp(): Promise<FastifyInstance> {
  const instance = Fastify({ logger: false });
  await instance.register(cookie, { secret: "integration-test-cookie-secret-32-chars-min" });
  await instance.register(formbody);
  await instance.register(view, {
    engine: { ejs }, root: VIEWS, propertyName: "view", options: { async: false },
    defaultContext: {
      t: (key: string) => key, siteName: "ByWave Calendar", siteLogoUrl: null,
      icpNumber: null, icpUrl: "", assetVersion: "test", jsBasePath: "/static/js",
      cspNonce: "test-nonce", currentLocale: "zh-CN", locales: [], siteLocaleOptions: [],
      currentUser: null, themePalette: "indigo", themeDensity: "comfortable",
      currentPath: "/download",
    },
  });
  await instance.register(webRoutes);
  await instance.ready();
  return instance;
}

/** 写一份只有 mac 资产的桌面清单。downloadUrl 指向 GitHub —— 和真实发版一样。 */
async function writeManifest() {
  await mkdir(path.dirname(MANIFEST), { recursive: true });
  await writeFile(MANIFEST, JSON.stringify({
    versionCode: 999, versionName: "9.9.9", releasedAt: "2026-01-01T00:00:00Z",
    notes: "", mandatory: false,
    assets: { mac: { filename: DMG, downloadUrl: GITHUB_URL, sha256: SHA256, sizeBytes: CONTENT.length } },
  }), "utf8");
}

async function downloadHtml(): Promise<string> {
  const res = await app.inject({ method: "GET", url: "/download" });
  expect(res.headers["cache-control"]).toContain("no-store");
  expect(res.statusCode, `下载页打不开，这一档什么也测不到。响应: ${res.body.slice(0, 200)}`).toBe(200);
  return res.body;
}

beforeAll(async () => { await ensureSchema(); app = await buildApp(); });
afterAll(async () => { await app?.close(); await pg?.close(); });

beforeEach(async () => {
  await resetDb();
  await rm(path.join(DESKTOP_DIR, DMG), { force: true });
  await writeManifest();
});

afterEach(async () => {
  await rm(path.join(DESKTOP_DIR, DMG), { force: true });
  await rm(MANIFEST, { force: true });
});

describe("下载页：本站副本通过校验后优先，GitHub 作备选", () => {
  it("清单不可用时只提供发行页，不显示虚构的版本号和预计日期", async () => {
    const android = await import("../../src/lib/android_release.js");
    const desktop = await import("../../src/lib/desktop_release.js");
    vi.spyOn(android, "getLatestRelease").mockResolvedValueOnce(null);
    vi.spyOn(desktop, "getLatestRelease").mockResolvedValueOnce(null);
    try {
      const html = await downloadHtml();
      expect(html).toContain("v1.8.2");
      expect(html).not.toContain("v0.13.2");
      expect(html).not.toContain("v1.3.3");
      expect(html).not.toContain("download.etaPrefix");
      expect(html).toContain("github.com/wuha-like-sleep/by-wave-calendar/releases");
      expect(html).toContain("gitee.com/zhaorunsen/by-wave-calendar/releases");
    } finally { vi.restoreAllMocks(); }
  });

  it("只发布 Intel 安装包时仍有下载入口，显示正确架构、镜像、大小和校验值", async () => {
    await writeFile(MANIFEST, JSON.stringify({
      versionCode: 999, versionName: "9.9.9",
      assets: { macIntel: { downloadUrl: "https://example.org/mac-intel.dmg",
        mirrorUrl: "https://example.com/mirror.dmg", sha256: "b".repeat(64), sizeBytes: 10485760 } },
    }));
    const html = await downloadHtml();
    expect(html).toContain("macOS · Intel");
    expect(html).not.toContain("download.desktop.comingSoon");
    expect(html).toContain("10.0 MB");
    expect(html).toContain("b".repeat(64));
    expect(html).toContain('href="https://example.org/mac-intel.dmg"');
    expect(html).toContain('href="https://example.com/mirror.dmg"');
  });
  it("服务器上没有这个文件 → 只给 GitHub 链接，不给本站路径", async () => {
    const html = await downloadHtml();
    expect(html, "清单里有 filename 就给了本站路径 —— 而文件根本不在，用户点了是 404").not.toContain(`/downloads/desktop/${DMG}`);
    expect(html, "GitHub 链接也没给，那就什么都下不了了").toContain(GITHUB_URL);
  });

  it("把文件真的放上去 → 主链接变成本站路径", async () => {
    await mkdir(DESKTOP_DIR, { recursive: true });
    await writeFile(path.join(DESKTOP_DIR, DMG), CONTENT);
    const html = await downloadHtml();
    expect(
      html,
      "文件就在服务器上，页面却还在往 GitHub 送 —— 国内用户白等",
    ).toContain(`/downloads/desktop/${DMG}`);
  });

  it("本站有文件时，GitHub 仍然作为备选出现（下不动本站的人有退路）", async () => {
    await mkdir(DESKTOP_DIR, { recursive: true });
    await writeFile(path.join(DESKTOP_DIR, DMG), CONTENT);
    const html = await downloadHtml();
    expect(html).toContain(`/downloads/desktop/${DMG}`);
    expect(html, "本站优先之后就把 GitHub 那条路彻底藏了 —— 本站下不动的人没退路").toContain(GITHUB_URL);
  });

  it("本地副本截断或被同长度的其他文件替换时只展示上游链接", async () => {
    await mkdir(DESKTOP_DIR, { recursive: true });
    const file = path.join(DESKTOP_DIR, DMG);
    await writeFile(file, CONTENT);
    expect(await downloadHtml()).toContain(`/downloads/desktop/${DMG}`);
    for (const invalid of [CONTENT.subarray(0, -1), Buffer.alloc(CONTENT.length)]) {
      await writeFile(file, invalid);
      const html = await downloadHtml();
      expect(html).not.toContain(`/downloads/desktop/${DMG}`);
      expect(html).toContain(GITHUB_URL);
    }
  });

  it("0 字节的文件不算数", async () => {
    await mkdir(DESKTOP_DIR, { recursive: true });
    await writeFile(path.join(DESKTOP_DIR, DMG), "", "utf8");
    const html = await downloadHtml();
    expect(
      html,
      "0 字节的文件被当成「本站有」—— 用户下下来一个空文件，比 404 更难判断",
    ).not.toContain(`/downloads/desktop/${DMG}`);
  });
});
