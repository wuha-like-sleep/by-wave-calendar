import { readFileSync } from "node:fs";
import path from "node:path";
import ejs from "ejs";
import { JSDOM } from "jsdom";
import { describe, expect, it } from "vitest";
import { LOCALES, makeT } from "../src/lib/i18n.js";

function header(role: "guest" | "member" | "admin", registrationOpen = true) {
  const filename = path.resolve("src/views/partials/nav.ejs");
  const html = ejs.render(readFileSync(filename, "utf8"), {
    user: role === "guest" ? null : { isAdmin: role === "admin", displayName: "Test" },
    registrationOpen, siteName: "ByWave Calendar", csrfToken: "sample",
    currentLocale: "fr", locales: LOCALES, t: makeT("fr"),
  }, { filename });
  return new JSDOM(html, { runScripts: "outside-only" });
}

describe("site navigation at compact widths", () => {
  it.each(["member", "admin"] as const)("opens the same destinations for a %s", role => {
    const { window } = header(role);
    const { document } = window;
    window.eval(readFileSync("src/public/app.js", "utf8"));
    const button = document.querySelector<HTMLButtonElement>('[aria-controls="mobile-menu"]')!;
    const menu = document.getElementById("mobile-menu")!;
    expect(menu.classList.contains("hidden")).toBe(true);
    button.click();
    expect(menu.classList.contains("hidden")).toBe(false);
    for (const href of ["/app", "/app/shopping-lists", "/app/settings", "/app/search", "/app/notifications"]) {
      expect(menu.querySelector(`a[href="${href}"]`)).not.toBeNull();
    }
    expect(menu.querySelector('a[href="/admin"]') !== null).toBe(role === "admin");
    expect(document.querySelectorAll('a[href="/admin"]')).toHaveLength(role === "admin" ? 2 : 0);
    for (const action of ["/locale", "/sign-out"]) {
      const form = menu.querySelector<HTMLFormElement>(`form[action="${action}"]`)!;
      expect(form.method).toBe("post");
      expect(form.querySelector<HTMLInputElement>('[name="_csrf"]')?.value).toBe("sample");
    }
    button.click();
    expect(menu.classList.contains("hidden")).toBe(true);
    window.close();
  });

  it.each([true, false])("keeps sign-in and language accessible with registrationOpen=%s", open => {
    const { window } = header("guest", open);
    const { document } = window;
    expect(document.querySelector('a[href="/"]')?.getAttribute("aria-label")).toBe("ByWave Calendar");
    expect(document.querySelector('a[href="/login"]')).not.toBeNull();
    expect(document.querySelector('a[href="/register"]') !== null).toBe(open);
    expect(document.querySelector<HTMLSelectElement>('select[name="locale"]')?.value).toBe("fr");
    expect(document.getElementById("mobile-menu")).toBeNull();
    window.close();
  });
});
