import { readFileSync } from "node:fs";
import { afterEach, expect, it, vi } from "vitest";
import { JSDOM } from "jsdom";
import ejs from "ejs";
import { makeT } from "../src/lib/i18n.js";

const template = readFileSync("src/views/admin/update.ejs", "utf8")
  .replace(/<%- include\('_nav(_end)?'\) %>/g, "");
let page: JSDOM;
afterEach(() => page?.window.close());

function mount(stream: string, setupPending = false) {
  const html = ejs.render(template, {
    t: makeT("zh-CN"), remote: "origin", branch: "main", pkgVersion: "1", nodeVersion: "22",
    uptimeSeconds: 60, hasGitee: true, hasGithub: true, pm2Name: "test", cspNonce: "n", csrfToken: "test",
    remotes: [{ name: "origin", url: "https://gitee.com/example" }, { name: "github", url: "https://github.com/example" }],
  });
  const requests: [string, string | null][] = [];
  page = new JSDOM('<meta name="csrf-token" content="test">' + html, {
    url: "https://calendar.test/admin/update", runScripts: "dangerously",
    beforeParse(window) {
      Object.assign(window, { TextDecoder, bwc: { confirm: async () => true, toast: vi.fn() } });
      window.AbortSignal.timeout = AbortSignal.timeout;
      window.fetch = async (url, options) => {
        const remote = new URLSearchParams(String(options?.body)).get("remote");
        requests.push([String(url), remote]);
        if (url === "/admin/update/check") return Response.json({ ok: true, status: {
          remote, behind: setupPending ? 0 : 1, setupPending, currentSha: "123", remoteSha: setupPending ? "123" : "456", newCommits: [],
          hasLocalChanges: true, localChanges: ["M <example>"],
        } });
        if (url === "/admin/update/apply-stream") return new Response(stream);
        if (url === "/admin/update/restart") return Response.json({ ok: false, error: "offline" }, { status: 409 });
        throw new Error("Unexpected request " + url);
      };
    },
  });
  const doc = page.window.document;
  const button = (name: string) => doc.querySelector<HTMLButtonElement>("#btn-" + name)!;
  async function check() {
    button("check").click();
    await vi.waitFor(() => expect(button("apply").disabled).toBe(false));
  }
  return { doc, button, requests, check };
}

it("安装中断但 Git 已拉到最新时仍可重试，继续提示未提交的本地改动", async () => {
  const { doc, check } = mount("", true);
  await check();
  expect(doc.getElementById("status-up-to-date")!.classList.contains("hidden")).toBe(true);
  expect(doc.getElementById("status-incomplete")!.classList.contains("hidden")).toBe(false);
  expect(doc.getElementById("dirty-line")!.closest(".hidden")).toBeNull();
});

it("切换仓库必须重新检查，进度断流后可以重试且不会重启", async () => {
  const { doc, button, requests, check } = mount('data: {"type":"start","step":"build","index":0,"total":1}\n\n');
  await check();
  expect(doc.getElementById("local-changes")!.textContent).toBe("M <example>");
  doc.querySelector<HTMLInputElement>('input[value="github"]')!.click();
  expect(button("apply").disabled).toBe(true);
  await check();
  button("apply").click();
  await vi.waitFor(() => expect(doc.getElementById("apply-final")!.textContent).toBeTruthy());
  expect(requests.at(-1)).toEqual(["/admin/update/apply-stream", "github"]);
  expect(button("apply").disabled).toBe(false);
  expect(button("check").disabled).toBe(false);
});

it("安装成功但重启被拒后可以单独重启，不能重复应用旧检查结果", async () => {
  const { doc, button, check } = mount('data: {"type":"final","ok":true}\n\n');
  await check();
  button("apply").click();
  await vi.waitFor(() => expect(doc.getElementById("apply-final")!.textContent).toContain("offline"));
  expect(button("restart").disabled).toBe(false);
  expect(button("check").disabled).toBe(false);
  expect(button("apply").disabled).toBe(true);
  expect(doc.querySelector<HTMLInputElement>('input[value="github"]')!.disabled).toBe(false);
});
