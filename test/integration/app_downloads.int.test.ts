// 三端 App 的更新接口 + 从本站发安装包 —— 从 HTTP 打进去。
//
// ── 这四条路由以前一次都没被测过 ──────────────────────────────────────
//
// 它们原来写在 src/server.ts 顶层、不属于任何 plugin，集成测试注册不了。
// 后果很具体：「站长把安装包传到自己服务器上，而 App 的自动更新仍然去
// GitHub 拉 109MB」这条 bug 活了很久，期间门禁全绿 —— 因为断言全落在
// /download 那个 HTML 页面上，而真正决定 App 去哪下的是这两条 latest 接口。
//
// 所以这一档最要紧的一条是：**放一个文件进去，然后看 /api/app/*/latest
// 返回的 url 变没变**。不是看 lib 函数的返回值。

import { vi, beforeAll, afterAll, beforeEach, afterEach, describe, it, expect } from "vitest";

vi.mock("../../src/db/client.js", async () => {
  const h = await import("./harness.js");
  return { db: h.db, schema: h.schema };
});

import Fastify, { type FastifyInstance } from "fastify";
import { createHash } from "node:crypto";
import path from "node:path";
import { writeFile, rm, mkdir, symlink } from "node:fs/promises";
import { ensureSchema, resetDb, pg } from "./harness.js";

process.env.PUBLIC_BASE_URL ??= "http://localhost:3000";
process.env.DATABASE_URL ??= "postgres://integration-test/unused";
process.env.SESSION_SECRET ??= "0123456789abcdef0123456789abcdef0123456789";

const { appDownloadRoutes } = await import("../../src/web/app_downloads.js");

const DESKTOP_DIR = path.resolve("data/desktop-binaries");
const MANIFEST = path.resolve("data/app-desktop-manifest.json");
const DMG = "ByWaveCalendar-9.9.9-arm64.dmg";
const GITHUB_URL = `https://github.com/example/repo/releases/download/v9.9.9/${DMG}`;
/** 造一个够大的假包 —— Range 用例要能切出有意义的区间。 */
const CONTENT = Buffer.from("A".repeat(10_000));
const SHA256 = createHash("sha256").update(CONTENT).digest("hex");

let app: FastifyInstance;

async function buildApp(): Promise<FastifyInstance> {
  const a = Fastify({ logger: false });
  // **必须真的注册 @fastify/compress，而且要把安装包那几种 MIME 配成可压缩。**
  //
  // 两个坑叠在一起：
  //  · 不注册插件的话，「不压缩」那条测的是「一个没有压缩功能的实例没有压缩」。
  //  · 注册了但不配 customTypes 的话，它**仍然**恒绿 —— DMG/MSI/DEB 的 MIME
  //    在 mime-db 里 compressible 不为 true，插件本来就不压它们。也就是说
  //    有没有路由上的 compress:false，结果一模一样。A/B 当场证实：把
  //    compress:false 删掉，13 条照样全绿。
  //
  // 配上 customTypes 之后，**唯一**还在挡着压缩的就是路由 config 里的
  // compress:false —— 这才是要守的那件事。这也正好复刻了那个未来场景：
  // 有人为了支持 .zip/.exe 放宽扩展名，安装包落到 application/octet-stream，
  // 而那个类型命中插件的默认可压缩正则。
  const compress = await import("@fastify/compress");
  await a.register(compress.default, {
    global: true,
    threshold: 1,
    customTypes: /^application\/(x-apple-diskimage|x-msi|vnd\.debian\.binary-package|vnd\.android\.package-archive|octet-stream)/,
  });
  await a.register(appDownloadRoutes);
  await a.ready();
  return a;
}

async function writeManifest() {
  await mkdir(path.dirname(MANIFEST), { recursive: true });
  await writeFile(MANIFEST, JSON.stringify({
    versionCode: 999, versionName: "9.9.9", releasedAt: "2026-01-01T00:00:00Z",
    notes: "", mandatory: false, minSupportedVersionCode: 42,
    assets: { mac: { filename: DMG, downloadUrl: GITHUB_URL, sha256: SHA256, sizeBytes: CONTENT.length } },
  }), "utf8");
}

async function putBinary(body: Buffer = CONTENT) {
  await mkdir(DESKTOP_DIR, { recursive: true });
  await writeFile(path.join(DESKTOP_DIR, DMG), body);
}

async function macUrl(): Promise<string> {
  const res = await app.inject({ method: "GET", url: "/api/app/desktop/latest" });
  expect(res.statusCode, `更新接口没回 200。响应: ${res.body.slice(0, 200)}`).toBe(200);
  const b = JSON.parse(res.body) as { assets: { mac?: { url: string } } };
  return b.assets.mac?.url ?? "";
}

async function macAsset(): Promise<{ url: string; fallbackUrl: string }> {
  const res = await app.inject({ method: "GET", url: "/api/app/desktop/latest" });
  expect(res.statusCode, `更新接口没回 200。响应: ${res.body.slice(0, 200)}`).toBe(200);
  const b = JSON.parse(res.body) as { assets: { mac?: { url: string; fallbackUrl: string } } };
  return b.assets.mac ?? { url: "", fallbackUrl: "" };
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

describe("App 的更新接口要认本站的包", () => {
  it("本站没有这个文件 → 给 GitHub 地址（presence）", async () => {
    expect(await macUrl(), "本来就该给 GitHub").toBe(GITHUB_URL);
  });

  it("把文件放上去 → **更新接口返回本站地址**（这条是这个文件的核心）", async () => {
    await putBinary();
    const url = await macUrl();
    expect(
      url,
      "文件就在服务器上，而 App 的自动更新仍然被送去 GitHub —— " +
        "「从本站发包」只兑现了网页那一半，已装机的老用户一个都没受益",
    ).toContain("/downloads/desktop/");
    expect(url).not.toContain("github.com");
    const latest = await app.inject({ url: "/api/app/desktop/latest", headers: { host: "alt.example.test" } });
    expect(latest.json().assets.mac.url).toBe(new URL(`/downloads/desktop/${DMG}`, process.env.PUBLIC_BASE_URL).href);
  });

  it("0 字节的文件不算数（上传半途留下的壳）", async () => {
    await putBinary(Buffer.alloc(0));
    expect(await macUrl(), "空文件被当成「本站有」，用户会下到一个空包").toBe(GITHUB_URL);
  });

  it("副本损坏后改发上游地址，直接访问原下载地址也返回 404", async () => {
    await putBinary();
    expect(await macUrl()).toContain(`/downloads/desktop/${DMG}`);
    await putBinary(Buffer.alloc(CONTENT.length, 66));
    expect(await macAsset()).toMatchObject({ url: GITHUB_URL, fallbackUrl: "" });
    for (const method of ["GET", "HEAD"] as const) {
      const result = await app.inject({ method, url: `/downloads/desktop/${DMG}` });
      expect(result.statusCode).toBe(404);
    }
  });

  it("清单内容匹配的符号链接也不能用作安装包", async () => {
    await mkdir(DESKTOP_DIR, { recursive: true });
    const target = path.join(DESKTOP_DIR, DMG + ".source");
    await writeFile(target, CONTENT);
    try {
      await symlink(target, path.join(DESKTOP_DIR, DMG));
      expect(await macUrl()).toBe(GITHUB_URL);
      const response = await app.inject({ method: "GET", url: `/downloads/desktop/${DMG}` });
      expect(response.statusCode).toBe(404);
    } finally {
      await rm(target, { force: true });
    }
  });

  it("备选地址也要给到 App —— 网页早就两个都摆出来了，App 只拿主地址等于本站一断就没路", async () => {
    // 本站没有 → 主地址就是 GitHub，没有备选。
    const remote = await macAsset();
    expect(remote.url).toBe(GITHUB_URL);
    expect(remote.fallbackUrl, "主地址已经是 GitHub 时不该再给一个备选").toBe("");
    // 本站有 → 主地址走本站，GitHub 退为备选。
    await putBinary();
    const local = await macAsset();
    expect(local.url).toContain("/downloads/desktop/");
    expect(
      local.fallbackUrl,
      "本站是主地址时 GitHub 必须作为备选一起下发 —— 本站这条路一断，" +
        "App 手里没有任何第二条路，尽管同一份包在 GitHub 上好好的",
    ).toBe(GITHUB_URL);
  });

  it("minSupportedVersionCode 要透传 —— 桌面客户端靠它事后召回坏版本", async () => {
    const res = await app.inject({ method: "GET", url: "/api/app/desktop/latest" });
    const b = JSON.parse(res.body) as { minSupportedVersionCode?: number };
    expect(
      b.minSupportedVersionCode,
      "清单里写了 42，接口没带出来 —— 桌面端永远不知道自己低于最低支持版本",
    ).toBe(42);
  });
});

describe("安卓的更新接口同样要把备选地址给全", () => {
  const APK_DIR = path.resolve("data/android-apks");
  const APK_MANIFEST = path.resolve("data/app-android-manifest.json");
  const APK = "bywave-test.apk";
  const APK_GITHUB_URL = `https://github.com/example/repo/releases/download/v9.9.9/${APK}`;

  async function writeApkManifest() {
    await mkdir(path.dirname(APK_MANIFEST), { recursive: true });
    await writeFile(APK_MANIFEST, JSON.stringify({
      versionCode: 999, versionName: "9.9.9", filename: APK, downloadUrl: APK_GITHUB_URL,
      sha256: SHA256, sizeBytes: CONTENT.length, releasedAt: "2026-01-01T00:00:00Z",
      notes: "", mandatory: false, minSupportedVersionCode: 7,
    }), "utf8");
  }

  async function androidLatest(): Promise<{ url: string; fallbackUrl: string; minSupportedVersionCode: number }> {
    const res = await app.inject({ method: "GET", url: "/api/app/android/latest" });
    expect(res.statusCode, `更新接口没回 200。响应: ${res.body.slice(0, 200)}`).toBe(200);
    return JSON.parse(res.body) as { url: string; fallbackUrl: string; minSupportedVersionCode: number };
  }

  beforeEach(async () => {
    await writeApkManifest();
    await rm(path.join(APK_DIR, APK), { force: true });
  });
  afterEach(async () => {
    await rm(path.join(APK_DIR, APK), { force: true });
    await rm(APK_MANIFEST, { force: true });
  });

  it("本站没有 APK → 主地址是 GitHub，备选为空，minSupported 透传", async () => {
    const b = await androidLatest();
    expect(b.url).toBe(APK_GITHUB_URL);
    expect(b.fallbackUrl).toBe("");
    expect(b.minSupportedVersionCode).toBe(7);
  });

  it("本站有 APK → 主地址走本站，GitHub 作备选", async () => {
    await mkdir(APK_DIR, { recursive: true });
    await writeFile(path.join(APK_DIR, APK), CONTENT);
    const b = await androidLatest();
    expect(b.url).toContain(`/downloads/android/${APK}`);
    expect(b.fallbackUrl, "本站一断，App 必须还有 GitHub 这条路").toBe(APK_GITHUB_URL);
  });

  it("APK 的长度或内容不匹配时回退到上游，修复后恢复本站下载", async () => {
    await mkdir(APK_DIR, { recursive: true });
    const file = path.join(APK_DIR, APK);
    for (const invalid of [CONTENT.subarray(0, -1), Buffer.alloc(CONTENT.length)]) {
      await writeFile(file, invalid);
      expect(await androidLatest()).toMatchObject({ url: APK_GITHUB_URL, fallbackUrl: "" });
      const result = await app.inject({ method: "GET", url: `/downloads/android/${APK}` });
      expect(result.statusCode).toBe(404);
    }
    await writeFile(file, CONTENT);
    expect((await androidLatest()).url).toContain(`/downloads/android/${APK}`);
  });
});

describe("发文件这条路要能被 100MB 级别的下载真的用上", () => {
  beforeEach(async () => { await putBinary(); });

  it("整个文件下得下来（presence）", async () => {
    const res = await app.inject({ method: "GET", url: `/downloads/desktop/${DMG}` });
    expect(res.statusCode).toBe(200);
    expect(res.rawPayload.length, "发出去的字节数和文件大小对不上").toBe(CONTENT.length);
    expect(res.headers["content-length"]).toBe(String(CONTENT.length));
  });

  it("缓存命中免传文件，续传时版本变化则返回完整新包", async () => {
    const url = `/downloads/desktop/${DMG}`;
    const head = await app.inject({ method: "HEAD", url });
    const etag = String(head.headers.etag);
    expect(etag).toBe(`"sha256-${SHA256}"`);
    expect(head.headers["cache-control"]).toContain("must-revalidate");
    const retained = await app.inject({ url, headers: { "if-none-match": etag } });
    expect(retained.statusCode).toBe(304);
    expect(retained.rawPayload.length).toBe(0);
    const valid = await app.inject({ url, headers: { "if-range": etag, range: "bytes=42-" } });
    expect(valid.statusCode).toBe(206);
    expect(valid.rawPayload).toEqual(CONTENT.subarray(42));
    const updated = await app.inject({ url, headers: { "if-range": '"old"', range: "bytes=42-" } });
    expect(updated.statusCode).toBe(200);
    expect(updated.rawPayload).toEqual(CONTENT);
  });

  it("无条件发 Accept-Ranges —— 不发这个头，客户端根本不会尝试续传", async () => {
    const res = await app.inject({ method: "GET", url: `/downloads/desktop/${DMG}` });
    expect(
      res.headers["accept-ranges"],
      "没有 Accept-Ranges：109MB 的包网断一次就得从 0 重下，" +
        "而「从本站发包」存在的全部理由就是给从 GitHub 下不动的人一条路",
    ).toBe("bytes");
  });

  it("带 Range 的请求回 206 和正确的那一段", async () => {
    const res = await app.inject({
      method: "GET", url: `/downloads/desktop/${DMG}`,
      headers: { range: "bytes=100-199" },
    });
    expect(res.statusCode, "带了 Range 还回 200 —— 客户端会判定不可续传，从头重下").toBe(206);
    expect(res.headers["content-range"]).toBe(`bytes 100-199/${CONTENT.length}`);
    expect(res.headers["content-length"]).toBe("100");
    expect(res.rawPayload.length).toBe(100);
    expect(res.rawPayload.toString()).toBe(CONTENT.subarray(100, 200).toString());
  });

  it("bytes=N- （断点续传最常见的形状）从 N 一直发到结尾", async () => {
    const res = await app.inject({
      method: "GET", url: `/downloads/desktop/${DMG}`,
      headers: { range: "bytes=9000-" },
    });
    expect(res.statusCode).toBe(206);
    expect(res.rawPayload.length).toBe(CONTENT.length - 9000);
    expect(res.headers["content-range"]).toBe(`bytes 9000-${CONTENT.length - 1}/${CONTENT.length}`);
  });

  it("起点超出文件尾 → 416，并带 Content-Range 告诉客户端真实大小", async () => {
    const res = await app.inject({
      method: "GET", url: `/downloads/desktop/${DMG}`,
      headers: { range: `bytes=${CONTENT.length + 10}-` },
    });
    expect(res.statusCode).toBe(416);
    expect(res.headers["content-range"]).toBe(`bytes */${CONTENT.length}`);
  });

  it("HEAD 只发头、不发体（自动生成的那个会把整个文件读完丢掉）", async () => {
    const res = await app.inject({ method: "HEAD", url: `/downloads/desktop/${DMG}` });
    expect(res.statusCode).toBe(200);
    expect(res.headers["content-length"]).toBe(String(CONTENT.length));
    expect(
      res.rawPayload.length,
      "HEAD 把文件内容也发出来了 —— 那就不是 HEAD 了",
    ).toBe(0);
  });

  it("不压缩 —— 压了会删掉 Content-Length 并破坏 Range", async () => {
    // 第一版断言的是 `content-encoding === "identity"` —— 而那个头是路由
    // 自己刚设的，等于自己验自己；更糟的是它**关不掉** @fastify/compress
    //（插件读的是请求的 content-encoding，那是解压用的）。
    // 正确的关法是路由 config 里的 compress: false，而验它的唯一办法是
    // 真的装上插件、真的带 Accept-Encoding 来请求、看回来的是不是原文。
    const res = await app.inject({
      method: "GET", url: `/downloads/desktop/${DMG}`,
      headers: { "accept-encoding": "gzip, deflate, br" },
    });
    expect(
      res.headers["content-encoding"],
      "响应被压了 —— 压缩会删掉 Content-Length 并让 Range 失效，" +
        "109MB 的安装包既白烧 CPU 又断了续传",
    ).toBeUndefined();
    expect(res.rawPayload.length, "发出去的不是原文").toBe(CONTENT.length);
    expect(res.headers["content-length"]).toBe(String(CONTENT.length));
  });

  it("压缩插件确实是装着的（presence —— 没有这条，上面那条测的是「没有压缩功能的实例没有压缩」）", async () => {
    // 找一条**应该**被压的路由来证明插件在工作。/api/app/desktop/latest
    // 回的是 JSON，默认可压缩。
    const res = await app.inject({
      method: "GET", url: "/api/app/desktop/latest",
      headers: { "accept-encoding": "gzip" },
    });
    expect(
      res.headers["content-encoding"],
      "连 JSON 都没被压 —— 说明这个实例上压缩插件根本没生效，上面那条断言是空的",
    ).toBe("gzip");
  });

  it("文件名不合规 → 400，而且判据和上传共用一份", async () => {
    const res = await app.inject({ method: "GET", url: "/downloads/desktop/not%20an%20installer.dmg" });
    expect(res.statusCode).toBe(400);
  });

  it("目录穿越进不来", async () => {
    const res = await app.inject({ method: "GET", url: "/downloads/desktop/..%2F..%2Fpackage.json" });
    expect([400, 404]).toContain(res.statusCode);
  });
});
