/** Migration is mandatory on spaces hosts and shared by concurrent requests in one OAuth session. */
export type StorageMode = "space" | "public";
type MigrationPage = { ok: boolean; skippedConflict: number; cursor?: string; storage?: StorageMode };
type Move = (path: string, input: { limit: number; cursor?: string }) => Promise<MigrationPage>;
const initialized = new WeakMap<object, Promise<StorageMode>>();
const settled = new WeakSet<object>();
export function initializeStorage(session: object, move: Move, retry = false): Promise<StorageMode> {
  if (retry && settled.has(session)) { initialized.delete(session); settled.delete(session); }
  const existing = initialized.get(session);
  if (existing) return existing;
  const work = migrate(move).then(mode => { settled.add(session); return mode; }).catch(error => { initialized.delete(session); settled.delete(session); throw error; });
  initialized.set(session, work);
  return work;
}
async function migrate(move: Move): Promise<StorageMode> {
  for (const path of ["/xrpc/link.latr.spaces.migratePublic", "/xrpc/link.latr.bookmarks.migrateLegacy"]) {
    let cursor: string | undefined;
    let conflicts = 0;
    const seen = new Set<string>();
    do {
      const page = await move(path, { limit: 25, ...(cursor ? { cursor } : {}) });
      if (page.ok !== true || !Number.isInteger(page.skippedConflict)) throw new Error("The server did not confirm storage migration. Update the gateway and retry.");
      if (page.storage === "public") return "public";
      conflicts += page.skippedConflict;
      cursor = page.cursor;
      if (cursor && seen.has(cursor)) throw new Error("Storage migration repeated a page. Retry initialization.");
      if (cursor) seen.add(cursor);
    } while (cursor);
    if (conflicts) throw new Error(`${conflicts} public records conflict with your personal space. Originals were retained. Resolve the conflicts and retry initialization.`);
  }
  return "space";
}
