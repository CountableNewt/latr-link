import type { BrowserOAuthClient } from "@atproto/oauth-client-browser";
import { probePdsSpacesSupport } from "latr-packages/gateway-client";

/** Probe the verified PDS before PAR so older OAuth servers never receive an unsupported space scope. */
export async function authorizationScopes(client: BrowserOAuthClient, identity: string, scopes: string): Promise<string> {
  const { pds } = await client.oauthResolver.resolveFromIdentity(identity);
  const support = await probePdsSpacesSupport(pds.href);
  return support === "unsupported" ? scopes.split(" ").filter(scope => !scope.startsWith("space:")).join(" ") : scopes;
}
