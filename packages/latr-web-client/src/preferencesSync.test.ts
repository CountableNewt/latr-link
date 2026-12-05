import { expect, test } from "bun:test";
import { LOCAL_PREFERENCES, PreferencesSync } from "./preferencesSync";
function storage() { const values = new Map<string, string>(); return { getItem: (k: string) => values.get(k) ?? null, setItem: (k: string, v: string) => { values.set(k, v); } }; }
test("remote preferences win over local startup defaults and refresh across devices", async () => {
  let theme = "dark";
  const sync = new PreferencesSync("did:plc:a", storage(), { load: async () => ({ theme, font: "mono", boldText: true }), save: async () => { throw Error("unexpected save"); } }, () => {});
  await sync.refresh();
  expect(sync.value).toEqual({ theme: "dark", font: "mono", boldText: true });
  theme = "light";
  await sync.refresh();
  expect(sync.value.theme).toBe("light");
});
test("failed reads never overwrite remote preferences and queued edits survive retry", async () => {
  let offline = true;
  const saved: unknown[] = [];
  const sync = new PreferencesSync("did:plc:a", storage(), { load: async () => { if (offline) throw Error("offline"); return { theme: "dark", font: "mono" }; }, save: async p => { saved.push(p); return p; } }, () => {});
  sync.update({ boldText: true });
  await sync.refresh();
  expect(sync.status).toBe("error");
  expect(saved).toEqual([]);
  offline = false;
  await sync.refresh();
  expect(saved).toEqual([{ boldText: true }]);
  expect(sync.value).toEqual({ theme: "dark", font: "mono", boldText: true });
});
test("unscoped legacy preferences are imported for only one account", async () => {
  const cache = storage();
  const legacy = { theme: "dark", font: "serif", boldText: true } as const;
  const transport = { load: async () => null, save: async (p: unknown) => p };
  const a = new PreferencesSync("did:plc:a", cache, transport, () => {}, legacy);
  await a.refresh();
  const b = new PreferencesSync("did:plc:b", cache, transport, () => {}, legacy);
  await b.refresh();
  expect(a.value.theme).toBe("dark");
  expect(b.value.theme).toBe("system");
});
test("disposed account cannot publish a late response into the next account", async () => {
  let complete!: (value: unknown) => void;
  let notifications = 0;
  const sync = new PreferencesSync("did:plc:a", storage(), { load: () => new Promise(r => { complete = r; }), save: async p => p }, () => { notifications++; });
  const running = sync.refresh();
  sync.dispose();
  complete({ theme: "dark" });
  await running;
  expect(notifications).toBe(0);
});


test("unsupported PDS keeps preferences local and never publishes configuration", async () => {
  const cache = storage();
  let loads = 0;
  let saves = 0;
  const legacy = { theme: "dark", font: "serif", boldText: false } as const;
  const sync = new PreferencesSync("did:plc:old", cache, {
    load: async () => { loads++; return LOCAL_PREFERENCES; },
    save: async patch => { saves++; return patch; },
  }, () => {}, legacy);
  await sync.refresh();
  sync.update({ font: "mono", boldText: true });
  await sync.refresh();
  expect(sync.status).toBe("local");
  expect(sync.value).toEqual({ theme: "dark", font: "mono", boldText: true });
  expect(loads).toBe(1);
  expect(saves).toBe(0);
  expect(JSON.parse(cache.getItem("latr.preferences.v1.did:plc:old")!).value).toEqual(sync.value);
});

test("edits arriving during a save remain queued and cached until acknowledged", async () => {
  const cache = storage();
  const patches: unknown[] = [];
  let release!: (value: unknown) => void;
  let started!: () => void;
  const saving = new Promise<void>(resolve => { started = resolve; });
  const sync = new PreferencesSync("did:plc:a", cache, {
    load: async () => ({ theme: "dark", font: "sans", boldText: false }),
    save: async patch => {
      patches.push(patch);
      if (patches.length === 1) { started(); return new Promise(resolve => { release = resolve; }); }
      return patch;
    },
  }, () => {});
  await sync.refresh();
  sync.update({ theme: "light" });
  await saving;
  sync.update({ font: "mono" });
  expect(JSON.parse(cache.getItem("latr.preferences.v1.did:plc:a")!).pending).toEqual({ theme: "light", font: "mono" });
  release({ theme: "light" });
  await sync.refresh();
  expect(patches).toEqual([{ theme: "light" }, { font: "mono" }]);
  expect(sync.value).toEqual({ theme: "light", font: "mono", boldText: false });
  expect(sync.status).toBe("saved");
  expect(JSON.parse(cache.getItem("latr.preferences.v1.did:plc:a")!).pending).toEqual({});
});
