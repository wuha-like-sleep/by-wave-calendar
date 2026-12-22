/** US storefront used by the public download button. Apple only lists
 * released versions here. TestFlight and App Review have separate states. */
export const IOS_APP_STORE_URL = "https://apps.apple.com/us/app/bywavecalendar/id6772655143";
const lookup = "https://itunes.apple.com/lookup?id=6772655143&country=us";
const minute = 60_000;
const maxAge = 24 * 60 * minute;
let cached: { version: string; checkedAt: number } | null = null;
let nextCheck = 0;
let lastAttempt = -Infinity;
let lastLookupFailed = false;
let checking: Promise<void> | undefined;

export async function iosStoreStatus(refresh = false) {
  const now = Date.now();
  // Manual checks can refresh the shared download page cache, but repeated
  // clicks and concurrent admin tabs still share the same Apple request.
  if (!checking && (now >= nextCheck || (refresh && now - lastAttempt >= minute))) {
    lastAttempt = now;
    checking = (async () => {
      try {
        const response = await fetch(lookup, { redirect: "error", signal: AbortSignal.timeout(1800) });
        if (!response.ok) throw new Error("store_lookup_unavailable");
        const data = await response.json() as { results?: { trackId?: number; bundleId?: string; version?: string }[] };
        const app = Array.isArray(data.results) ? data.results.find(row =>
          row?.trackId === 6772655143 && row.bundleId === "cn.bywave.calendar" && typeof row.version === "string" && /^\d+(?:\.\d+){1,3}$/.test(row.version)) : undefined;
        cached = app?.version ? { version: app.version, checkedAt: Date.now() } : null;
        lastLookupFailed = !cached;
        nextCheck = Date.now() + (cached ? 15 : 5) * minute;
      } catch {
        lastLookupFailed = true;
        nextCheck = Date.now() + 5 * minute;
      }
    })().finally(() => { checking = undefined; });
  }
  if (refresh || !cached || now - cached.checkedAt >= maxAge) await checking;
  const valid = cached && Date.now() - cached.checkedAt < maxAge ? cached : null;
  return { version: valid?.version ?? null, checkedAt: valid?.checkedAt ?? null, stale: lastLookupFailed };
}

export async function publicIosStoreVersion(): Promise<string | null> {
  return (await iosStoreStatus()).version;
}
