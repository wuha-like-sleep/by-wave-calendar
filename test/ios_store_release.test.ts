import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const official = { trackId: 6772655143, bundleId: "cn.bywave.calendar", version: "1.8.1" };
describe("public iOS download version", () => {
  beforeEach(() => { vi.resetModules(); vi.useFakeTimers({ toFake: ["Date"] }); });
  afterEach(() => { vi.unstubAllGlobals(); vi.useRealTimers(); });

  it("shares a storefront lookup and refreshes an older version when Apple publishes", async () => {
    const lookup = vi.fn()
      .mockResolvedValueOnce(Response.json({ results: [official] }))
      .mockResolvedValueOnce(Response.json({ results: [{ ...official, version: "1.8.2" }] }));
    vi.stubGlobal("fetch", lookup);
    const { publicIosStoreVersion } = await import("../src/lib/ios_store_release.js");
    expect(await Promise.all([publicIosStoreVersion(), publicIosStoreVersion()])).toEqual(["1.8.1", "1.8.1"]);
    expect(lookup).toHaveBeenCalledTimes(1);
    vi.setSystemTime(Date.now() + 25 * 3600000);
    expect(await publicIosStoreVersion()).toBe("1.8.2");
  });
  it("does not advertise a different application or guess a TestFlight version on failure", async () => {
    const lookup = vi.fn().mockResolvedValueOnce(Response.json({ results: [{ ...official, bundleId: "example.other" }] })).mockRejectedValueOnce(new Error("offline"));
    vi.stubGlobal("fetch", lookup);
    const { publicIosStoreVersion } = await import("../src/lib/ios_store_release.js");
    expect(await publicIosStoreVersion()).toBeNull();
    vi.setSystemTime(Date.now() + 3600000);
    expect(await publicIosStoreVersion()).toBeNull();
  });
  it("shares manual checks, marks failed refreshes and drops stale versions after a day", async () => {
    const lookup = vi.fn().mockResolvedValueOnce(Response.json({ results: [official] }))
      .mockRejectedValue(new Error("offline"));
    vi.stubGlobal("fetch", lookup);
    const { iosStoreStatus, publicIosStoreVersion } = await import("../src/lib/ios_store_release.js");
    const observed = await iosStoreStatus(true);
    expect(observed).toEqual({ version: "1.8.1", checkedAt: Date.now(), stale: false });
    expect(await iosStoreStatus(true)).toEqual(observed);
    expect(lookup).toHaveBeenCalledTimes(1);
    vi.setSystemTime(Date.now() + 60001);
    const pair = await Promise.all([iosStoreStatus(true), iosStoreStatus(true)]);
    expect(lookup).toHaveBeenCalledTimes(2);
    expect(pair[0]).toEqual({ ...observed, stale: true });
    expect(pair[1]).toEqual(pair[0]);
    expect(await publicIosStoreVersion()).toBe("1.8.1");
    vi.setSystemTime(Date.now() + 24 * 3600000);
    expect(await publicIosStoreVersion()).toBeNull();
  });
});
