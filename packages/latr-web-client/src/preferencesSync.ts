/** Account-scoped preference cache and outbox. Tokens and device settings never enter it. */
export type Preferences = { theme: "system" | "light" | "dark"; font: "sans" | "serif" | "mono"; boldText: boolean };
export const LOCAL_PREFERENCES = Symbol("local preferences on unsupported PDS");
export const defaultPreferences: Preferences = { theme: "system", font: "sans", boldText: false };
export function preferenceFields(value: unknown): Partial<Preferences> {
  if (!value || typeof value !== "object") return {};
  const v = value as Record<string, unknown>;
  return {
    ...(v.theme === "system" || v.theme === "light" || v.theme === "dark" ? { theme: v.theme } : {}),
    ...(v.font === "sans" || v.font === "serif" || v.font === "mono" ? { font: v.font } : {}),
    ...(typeof v.boldText === "boolean" ? { boldText: v.boldText } : {}),
  };
}
type Storage = Pick<globalThis.Storage, "getItem" | "setItem">;
type Transport = { load(): Promise<unknown>; save(patch: Partial<Preferences>): Promise<unknown> };
export class PreferencesSync {
  value: Preferences = { ...defaultPreferences };
  status: "local" | "loading" | "saved" | "pending" | "error" = "loading";
  private pending: Partial<Preferences> = {};
  private ready = false;
  private localOnly = false;
  private inFlight: Partial<Preferences> = {};
  private active = true;
  private running?: Promise<void>;
  private key: string;
  constructor(did: string, private storage: Storage | undefined, private transport: Transport, private changed: () => void, legacy?: Preferences) {
    this.key = `latr.preferences.v1.${did}`;
    try {
      const cached = JSON.parse(storage?.getItem(this.key) ?? "null");
      const ownerKey = "latr.preferences.legacy-owner.v1";
      const owner = storage?.getItem(ownerKey);
      const initial = !cached && legacy && (!owner || owner === did) ? legacy : defaultPreferences;
      if (!owner && legacy) storage?.setItem(ownerKey, did);
      this.value = { ...initial, ...preferenceFields(cached?.value) };
      this.pending = preferenceFields(cached?.pending);
    } catch { /* Corrupt or inaccessible cache: load from protocol. */ }
  }
  private publish() {
    if (!this.active) return;
    try { this.storage?.setItem(this.key, JSON.stringify({ value: this.value, pending: { ...this.inFlight, ...this.pending } })); } catch { /* Memory outbox still works. */ }
    this.changed();
  }
  update(patch: Partial<Preferences>) {
    if (!this.active) return;
    this.pending = { ...this.pending, ...preferenceFields(patch) };
    this.value = { ...this.value, ...this.pending };
    this.status = this.localOnly ? "local" : "pending";
    this.publish();
    void this.refresh();
  }
  refresh(): Promise<void> {
    if (!this.active) return Promise.resolve();
    if (this.localOnly) return Promise.resolve();
    if (this.running) return this.running;
    this.ready = false;
    this.running = this.run().finally(() => { this.running = undefined; });
    return this.running;
  }
  private async run() {
    try {
      if (!this.ready) {
        const remote = await this.transport.load();
        if (!this.active) return;
        if (remote === LOCAL_PREFERENCES) {
          this.localOnly = true;
          this.status = "local";
          this.pending = {};
          this.publish();
          return;
        }
        if (remote == null) this.pending = { ...this.value, ...this.pending };
        this.value = { ...defaultPreferences, ...preferenceFields(remote), ...this.pending };
        this.ready = true;
        this.publish();
      }
      while (this.active && Object.keys(this.pending).length) {
        const patch = this.pending;
        this.inFlight = patch;
        this.pending = {};
        try {
          const remote = await this.transport.save(patch);
          if (!this.active) return;
          this.inFlight = {};
          this.value = { ...this.value, ...preferenceFields(remote), ...this.pending };
        } catch (error) {
          this.inFlight = {};
          this.pending = { ...patch, ...this.pending };
          throw error;
        }
      }
      this.status = "saved";
    } catch {
      this.status = "error";
    }
    this.publish();
  }
  dispose() { this.active = false; }
}
