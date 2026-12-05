import { describe, expect, test } from "bun:test";
import { initializeStorage } from "./storageInitialization";

const PUBLIC = "/xrpc/link.latr.spaces.migratePublic";
const LEGACY = "/xrpc/link.latr.bookmarks.migrateLegacy";

describe("mandatory account storage initialization", () => {
  test("finishes every public and legacy page before allowing normal requests", async () => {
    const calls: { path: string; input: { limit: number; cursor?: string } }[] = [];
    const result = await initializeStorage({}, async (path, input) => {
      calls.push({ path, input });
      return { ok: true, skippedConflict: 0, ...(input.cursor ? {} : { cursor: "next" }) };
    });
    expect(result).toBe("space");
    expect(calls).toEqual([
      { path: PUBLIC, input: { limit: 25 } },
      { path: PUBLIC, input: { limit: 25, cursor: "next" } },
      { path: LEGACY, input: { limit: 25 } },
      { path: LEGACY, input: { limit: 25, cursor: "next" } },
    ]);
  });

  test("coalesces concurrent requests for one OAuth session", async () => {
    const session = {};
    let calls = 0;
    let release!: () => void;
    const pending = new Promise<void>(resolve => { release = resolve; });
    const move = async () => { calls++; await pending; return { ok: true, skippedConflict: 0 }; };
    const first = initializeStorage(session, move);
    const second = initializeStorage(session, move);
    expect(first).toBe(second);
    expect(calls).toBe(1);
    release();
    await Promise.all([first, second]);
    expect(calls).toBe(2);
    await initializeStorage(session, move);
    expect(calls).toBe(2);
  });

  test("conflicts block requests and can be retried after resolution", async () => {
    const session = {};
    const calls: string[] = [];
    await expect(initializeStorage(session, async path => {
      calls.push(path); return { ok: true, skippedConflict: 1 };
    })).rejects.toThrow("conflict");
    expect(calls).toEqual([PUBLIC]);
    expect(await initializeStorage(session, async path => {
      calls.push(path); return { ok: true, skippedConflict: 0 };
    })).toBe("space");
    expect(calls).toEqual([PUBLIC, PUBLIC, LEGACY]);
  });

  test("explicit unsupported storage mode keeps public data and skips legacy migration", async () => {
    const calls: string[] = [];
    expect(await initializeStorage({}, async path => {
      calls.push(path); return { ok: true, skippedConflict: 0, storage: "public" };
    })).toBe("public");
    expect(calls).toEqual([PUBLIC]);
  });

  for (const failure of [new TypeError("Failed to fetch"), Object.assign(new Error("Unauthorized"), { status: 401 })]) {
    test(`${failure.message} propagates without selecting public storage`, async () => {
      const session = {};
      let calls = 0;
      await expect(initializeStorage(session, async () => { calls++; throw failure; })).rejects.toBe(failure);
      expect(calls).toBe(1);
      expect(await initializeStorage(session, async () => ({ ok: true, skippedConflict: 0 }))).toBe("space");
    });
  }

  test("rejects repeated cursors instead of looping or marking initialization complete", async () => {
    let calls = 0;
    await expect(initializeStorage({}, async () => {
      calls++; return { ok: true, skippedConflict: 0, cursor: "repeat" };
    })).rejects.toThrow("repeated a page");
    expect(calls).toBe(2);
  });

  test("rejects unconfirmed gateway migration responses", async () => {
    await expect(initializeStorage({}, async () => ({ ok: false, skippedConflict: 0 }))).rejects.toThrow("did not confirm");
  });
});

test("explicit retry upgrades a settled public fallback to spaces", async () => {
  const session = {};
  const paths: string[] = [];
  expect(await initializeStorage(session, async path => {
    paths.push(path);
    return { ok: true, skippedConflict: 0, storage: "public" };
  })).toBe("public");
  expect(await initializeStorage(session, async () => { throw new Error("settled storage should stay cached"); })).toBe("public");
  expect(await initializeStorage(session, async path => {
    paths.push(path);
    return { ok: true, skippedConflict: 0, storage: "space" };
  }, true)).toBe("space");
  expect(paths).toEqual([PUBLIC, PUBLIC, LEGACY]);
});
