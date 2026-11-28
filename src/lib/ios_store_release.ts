/** US storefront used by the public download button. Apple only lists
 * released versions here. TestFlight and App Review have separate states. */
export const IOS_APP_STORE_URL = "https://apps.apple.com/us/app/bywavecalendar/id6772655143";
const lookup = "https://itunes.apple.com/lookup?id=6772655143&country=us";
const hour = 3600000;
let cached: { version: string; checkedAt: number } | null = null;
let nextCheck = 0;
let checking: Promise<void> | undefined;

export async function publicIosStoreVersion(): Promise<string | null> {
  const now = Date.now();
  if (now >= nextCheck && !checking) {
    checking = (async () => {
      try {
        const response = await fetch(lookup, { redirect: "error", signal: AbortSignal.timeout(1800) });
        if (!response.ok) throw new Error("store_lookup_unavailable");
        const data = await response.json() as { results?: { trackId?: number; bundleId?: string; version?: string }[] };
        const app = Array.isArray(data.results) ? data.results.find(row =>
          row?.trackId === 6772655143 && row.bundleId === "cn.bywave.calendar" && typeof row.version === "string" && /^\d+(?:\.\d+){1,3}$/.test(row.version)) : undefined;
        cached = app?.version ? { version: app.version, checkedAt: Date.now() } : null;
        nextCheck = Date.now() + (cached ? hour : 5 * 60000);
      } catch {
        nextCheck = Date.now() + 5 * 60000;
      }
    })().finally(() => { checking = undefined; });
  }
  if (!cached || now - cached.checkedAt >= 24 * hour) await checking;
  return cached && Date.now() - cached.checkedAt < 24 * hour ? cached.version : null;
}
