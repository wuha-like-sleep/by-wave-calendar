import { readFileSync } from "node:fs";
import ejs from "ejs";
import { JSDOM } from "jsdom";
import { describe, expect, it } from "vitest";
import { LOCALES, translate, type LocaleCode } from "../src/lib/i18n.js";

const template = ejs.compile(readFileSync("src/views/download.ejs", "utf8"));

const installers = [
  ["mac", "macOS · Apple Silicon"],
  ["macIntel", "macOS · Intel"],
  ["win", "Windows · x64"],
].map(([platform, label], i) => ({
  platform, label, action: "Download", size: "120 MB", sha256: String(i).repeat(64),
  url: "/downloads/" + platform, alternate: "https://github.com/" + platform,
  mirror: "https://gitee.com/" + platform,
}));

function render(userAgent: string, overrides: Record<string, unknown> = {}, locale: LocaleCode = "zh-CN") {
  const html = template({
    t: (key: string, vars?: Record<string, string>) => translate(locale, key, vars),
    siteName: "<em>Calendar</em>", cspNonce: "test-nonce",
    iosVersion: "1.8.2", iosAppStoreUrl: "https://apps.apple.com/app/",
    iosTestFlightUrl: "https://testflight.apple.com/join/test", iosEtaWeek: "",
    androidVersion: "0.14.1", androidApkUrl: "/downloads/android.apk", androidApkAltUrl: "",
    androidApkSize: "24 MB", androidMirrorUrl: "https://gitee.com/android.apk",
    androidApkSha256: "f".repeat(64), desktopVersion: "1.4.1", desktopDownloads: installers,
    desktopNotes: "<b>Notes</b>", ...overrides,
  });
  const { window } = new JSDOM(html, { runScripts: "outside-only" });
  Object.defineProperties(window.navigator, {
    userAgent: { value: userAgent },
    maxTouchPoints: { value: userAgent.includes("Mobile") ? 5 : 0 },
  });
  const { document } = window;
  const script = document.querySelector("script");
  expect(script?.nonce).toBe("test-nonce");
  window.eval(script!.textContent!);
  return document;
}

describe("download page", () => {
  it.each([
    ["iPhone", "ios", "https://apps.apple.com/app/"],
    ["Macintosh Mobile", "ios", "https://apps.apple.com/app/"],
    ["Linux Android", "android", "/downloads/android.apk"],
    ["Windows NT 10.0", "win", "/downloads/win"],
  ])("prioritizes %s without removing other downloads", (ua, system, url) => {
    const document = render(ua);
    const first = document.querySelector("[data-system]");
    expect(first?.getAttribute("data-system")).toBe(system);
    expect(first?.querySelector(".dl-action")?.getAttribute("href")).toBe(url);
    expect(document.querySelectorAll(".dl-preferred")).toHaveLength(1);
    expect(document.querySelectorAll("[data-system]")).toHaveLength(5);
  });

  it("does not guess the Mac chip and keeps architecture-specific mirrors and hashes paired", () => {
    const document = render("Macintosh Intel Mac OS X");
    const choices = document.querySelectorAll(".dl-preferred");
    expect(choices).toHaveLength(2);
    choices.forEach((choice, index) => {
      const item = installers[index]!;
      expect(choice.textContent).toContain(item.label);
      const button = choice.querySelector("a.dl-action")!;
      const action = index === 0 ? "下载 Apple Silicon DMG" : "下载 Intel DMG";
      expect(button.textContent?.trim()).toBe(action);
      expect(button.getAttribute("aria-label")).toContain(action);
      expect(Array.from(choice.querySelectorAll("a"), a => a.getAttribute("href")))
        .toEqual([item.alternate, item.mirror, item.url]);
      const copy = document.querySelector('[data-bwc-copy="' + item.sha256 + '"]');
      expect(copy?.closest("li")?.textContent).toContain(item.label);
    });
  });

  it("keeps the public version off TestFlight and omits it after an empty lookup", () => {
    for (const overrides of [{}, { iosVersion: null }, { iosAppStoreUrl: "" }]) {
      const ios = render("iPhone", overrides).querySelector('[aria-labelledby="download-ios"]')!;
      const version = overrides.iosVersion === null || overrides.iosAppStoreUrl === "" ? [] : ["v1.8.2"];
      expect(ios.textContent?.match(/v1\.8\.2/g) ?? []).toEqual(version);
      expect(ios.querySelector('a[href*="testflight"]')?.textContent).not.toContain("1.8.2");
    }
  });

  it("keeps the rolling-deploy fallback and does not rank a missing build", () => {
    const document = render("Windows NT 10.0", {
      desktopDownloads: undefined, desktopMacIntelUrl: "/mac-intel.dmg", desktopMacIntelSha256: "a".repeat(64),
    });
    expect(document.querySelector(".dl-preferred")).toBeNull();
    expect(document.querySelector('a[href="/mac-intel.dmg"]')?.closest(".dl-file")?.textContent).toContain("macOS · Intel");
    expect(document.querySelector('[data-bwc-copy="' + "a".repeat(64) + '"]')).not.toBeNull();
  });

  it.each(LOCALES.map(item => item.code))("renders %s without leaking keys or interpreting names and notes as HTML", locale => {
    const document = render("Macintosh", {}, locale);
    expect(document.querySelector(".downloads")?.textContent).not.toMatch(/download\.\w+|common\.copy/);
    const labels = Array.from(document.querySelectorAll(".dl-preferred a.dl-action"), a => a.textContent?.trim());
    expect(labels[0]).toMatch(/Apple Silicon/);
    expect(labels[1]).toMatch(/Intel/);
    expect(labels.every(label => label?.includes("DMG"))).toBe(true);
    expect(document.querySelector(".dl-notes")?.textContent).toBe("<b>Notes</b>");
    expect(document.querySelector(".dl-intro p")?.textContent).toContain("<em>Calendar</em>");
  });
});
