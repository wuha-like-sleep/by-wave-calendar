import { readFileSync } from "node:fs";
import { afterEach, expect, it, vi } from "vitest";
import { JSDOM } from "jsdom";
import ejs from "ejs";
import { makeT } from "../src/lib/i18n.js";

const template = readFileSync("src/views/admin/client-release.ejs", "utf8")
  .replace(/<%- include\('_nav(_end)?'\) %>/g, "");
const t = makeT("zh-CN");
let page: JSDOM;
afterEach(() => {
  vi.restoreAllMocks();
  page?.window.close();
});

function mount(files: object[] = []) {
  const html = ejs.render(template, {
    t, csrfToken: "test", maxBinaryBytes: 1024, disk: null, iosAnnouncement: {},
    platforms: ["android", "desktop"].map(platform => ({
      platform, label: platform, source: "committed", versionCode: 3, rolloutPercent: 80,
    })),
    binaries: { android: { files: [], totalBytes: 0 }, desktop: { files, totalBytes: 0 } },
  });
  const requests: XMLHttpRequest[] = [];
  const reload = vi.fn();
  page = new JSDOM(html, {
    url: "https://calendar.test/admin/client-release", runScripts: "dangerously",
    beforeParse(window) {
      Object.defineProperty(window, "location", { value: { reload } });
      vi.spyOn(window.XMLHttpRequest.prototype, "send").mockImplementation(function (this: XMLHttpRequest) {
        requests.push(this);
      });
    },
  });
  const { window } = page;
  const doc = window.document;
  const timer = vi.spyOn(window, "setTimeout");
  function platform(name: string) {
    const input = doc.querySelector<HTMLInputElement>(`[data-bwc-binary-upload="${name}"]`)!;
    const status = doc.querySelector<HTMLElement>(`[data-bwc-upload-status="${name}"]`)!;
    const refresh = doc.querySelector<HTMLButtonElement>(`[data-bwc-upload-refresh="${name}"]`)!;
    const reset = vi.spyOn(input, "value", "set");
    function select(size = 4) {
      const file = new window.File([new Uint8Array(size)], name === "android" ? "app.apk" : "app.msi");
      Object.defineProperty(input, "files", { configurable: true, value: [file] });
      input.dispatchEvent(new window.Event("change", { bubbles: true }));
    }
    return { input, status, refresh, reset, select };
  }
  function finish(index: number, body: object | string, status = 200, event = "load") {
    const xhr = requests[index]!;
    Object.defineProperties(xhr, {
      status: { value: status },
      responseText: { value: typeof body === "string" ? body : JSON.stringify(body) },
    });
    xhr.dispatchEvent(new window.Event(event));
    xhr.dispatchEvent(new window.Event("loadend"));
  }
  return { doc, android: platform("android"), desktop: platform("desktop"), requests, finish, reload, timer };
}

it("跨平台可以同时上传，同平台防重入，全部结束后才可手动刷新", () => {
  const { doc, android, desktop, finish, requests, reload, timer } = mount();
  const manifest = doc.querySelector<HTMLTextAreaElement>('textarea[name="manifest"]')!;
  const announcement = doc.querySelector<HTMLTextAreaElement>('textarea[name="body"]')!;
  const rollout = doc.querySelector<HTMLInputElement>('input[type="number"]')!;
  manifest.value = "清单草稿";
  android.select();
  android.select();
  expect(android.input.disabled).toBe(true);
  expect(desktop.input.disabled).toBe(false);
  desktop.select();
  expect(requests).toHaveLength(2);
  announcement.value = "未保存的公告";
  rollout.value = "45";
  finish(0, { ok: true, file: "app.apk", sizeBytes: 4, referenced: false, unverified: true });
  expect(android.status.textContent).toContain(t("adminClientRelease.js.savedUnreferenced"));
  expect(android.status.textContent).not.toContain(t("adminClientRelease.js.savedUnverified"));
  expect(android.input.disabled).toBe(false);
  expect(android.reset).toHaveBeenCalledWith("");
  expect(android.refresh.hidden).toBe(false);
  expect(android.refresh.disabled).toBe(true);
  android.refresh.click();
  expect(desktop.input.disabled).toBe(true);
  finish(1, { ok: true, file: "app.msi", sizeBytes: 4, referenced: true, unverified: true });
  expect(desktop.status.textContent).toContain(t("adminClientRelease.js.savedUnverified"));
  expect(timer).not.toHaveBeenCalled();
  expect(reload).not.toHaveBeenCalled();
  expect([manifest.value, announcement.value, rollout.value]).toEqual(["清单草稿", "未保存的公告", "45"]);
  expect(android.refresh.disabled).toBe(false);
  android.refresh.click();
  expect(reload).toHaveBeenCalledTimes(1);
});

it("超限、代理拦截、服务器拒绝和网络错误后都能重新选择同一安装包", () => {
  const { android, desktop, requests, finish } = mount();
  android.select(1025);
  expect(requests).toHaveLength(0);
  expect(android.reset).toHaveBeenCalledWith("");
  desktop.select();
  finish(0, { ok: true, file: "app.msi", sizeBytes: 4, referenced: true });
  for (const [event, status, body, message] of [
    ["load", 413, "<html>", t("adminClientRelease.js.proxyBlocked413")],
    ["load", 409, { error: "busy" }, "busy"],
    ["error", 0, "", t("adminClientRelease.js.networkError")],
    ["abort", 0, "", t("adminClientRelease.js.networkError")],
    ["timeout", 0, "", t("adminClientRelease.js.networkError")],
  ] as const) {
    android.reset.mockClear();
    android.select();
    expect(desktop.refresh.disabled).toBe(true);
    finish(requests.length - 1, body, status, event);
    expect(android.status.textContent).toContain(message);
    expect(android.input.disabled).toBe(false);
    expect(android.reset).toHaveBeenCalledWith("");
    expect(android.refresh.hidden).toBe(true);
    expect(desktop.refresh.disabled).toBe(false);
  }
  android.select();
  finish(requests.length - 1, { ok: true, file: "app.apk", sizeBytes: 4, referenced: true });
  expect(android.refresh.hidden).toBe(false);
});

it("发送请求时同步抛错也能解除上传锁", () => {
  const { android, requests } = mount();
  vi.mocked(page.window.XMLHttpRequest.prototype.send).mockImplementationOnce(() => {
    throw new Error("send failed");
  });
  android.select();
  expect(android.input.disabled).toBe(false);
  expect(android.status.textContent).toBe(t("adminClientRelease.js.networkError"));
  android.select();
  expect(requests).toHaveLength(1);
});

it("同大小但校验失败的文件不标为使用中，上传中的文件没有删除操作", () => {
  const { doc } = mount([
    { name: "app.msi", size: 4, servable: true, referenced: true, sizeMatches: true, shaMismatch: true },
    { name: "app.dmg.part", size: 3, partial: true, busy: true },
  ]);
  const [invalid, busy] = doc.querySelectorAll("li");
  expect(invalid!.textContent).toContain(t("adminClientRelease.badge.shaMismatch"));
  expect(invalid!.textContent).not.toContain(t("adminClientRelease.badge.inUse"));
  expect(invalid!.querySelector('form[action$="/delete"]')).not.toBeNull();
  expect(busy!.textContent).toContain(t("adminClientRelease.flash.uploadBusy", { name: "app.dmg.part" }));
  expect(busy!.querySelector("form")).toBeNull();
});
