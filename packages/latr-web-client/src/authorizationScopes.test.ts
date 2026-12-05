import { expect, test } from "bun:test";
import type { BrowserOAuthClient } from "@atproto/oauth-client-browser";
import { authorizationScopes } from "./authorizationScopes";

const SCOPES = "atproto space:link.latr.personal?manage=create repo:community.lexicon.bookmarks.bookmark?action=create&action=update&action=delete include:app.userinput.authFull blob:*/*";
function client(resolved: string[]) {
  return { oauthResolver: { resolveFromIdentity: async (identity: string) => {
    resolved.push(identity);
    return { pds: new URL("https://verified-pds.example/") };
  } } } as unknown as BrowserOAuthClient;
}

for (const [status, error, unsupported] of [
  [200, "", false], [401, "AuthRequired", false], [403, "Forbidden", false],
  [404, "XRPCNotSupported", true], [400, "UnknownMethod", true],
  [404, "NotFound", false], [503, "Unavailable", false],
] as const) {
  test(`authorization scopes select public compatibility only for explicit unsupported PDS (${status} ${error})`, async () => {
    const original = globalThis.fetch;
    const resolved: string[] = [];
    const urls: string[] = [];
    globalThis.fetch = (async (url: RequestInfo | URL) => {
      urls.push(String(url));
      return new Response(JSON.stringify({ error }), { status });
    }) as unknown as typeof fetch;
    try {
      const result = await authorizationScopes(client(resolved), "alice.example", SCOPES);
      expect(resolved).toEqual(["alice.example"]);
      expect(urls).toEqual(["https://verified-pds.example/xrpc/com.atproto.space.listSpaces"]);
      expect(result).toBe(unsupported ? SCOPES.split(" ").filter(scope => !scope.startsWith("space:")).join(" ") : SCOPES);
      expect(result).toContain("include:app.userinput.authFull blob:*/*");
    } finally { globalThis.fetch = original; }
  });
}

test("connectivity uncertainty retains Spaces permissions", async () => {
  const original = globalThis.fetch;
  globalThis.fetch = (async () => { throw new TypeError("offline"); }) as unknown as typeof fetch;
  try { expect(await authorizationScopes(client([]), "alice.example", SCOPES)).toBe(SCOPES); }
  finally { globalThis.fetch = original; }
});

test("identity verification failures stop authorization before any capability probe", async () => {
  const original = globalThis.fetch;
  let probed = false;
  globalThis.fetch = (async () => { probed = true; throw Error("unexpected"); }) as unknown as typeof fetch;
  const invalid = { oauthResolver: { resolveFromIdentity: async () => { throw Error("identity verification failed"); } } } as unknown as BrowserOAuthClient;
  try {
    await expect(authorizationScopes(invalid, "alice.example", SCOPES)).rejects.toThrow("identity verification failed");
    expect(probed).toBe(false);
  } finally { globalThis.fetch = original; }
});
