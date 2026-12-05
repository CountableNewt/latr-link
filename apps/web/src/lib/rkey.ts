import {
  AtUri,
  isValidDid,
  isValidNsid,
  isValidRecordKey,
} from "@atproto/syntax";

export function rkeyFromAtUri(uri: string): string {
  // AtUri handles public at:// records, but does not understand Spaces URIs.
  if (uri.startsWith("at:space/")) {
    const parts = uri.split("/");
    if (parts.length !== 7 || !isValidDid(parts[1]) ||
      !isValidNsid(parts[2]) || !isValidRecordKey(parts[3]) ||
      !isValidDid(parts[4]) || !isValidNsid(parts[5]) ||
      !isValidRecordKey(parts[6])) return "";
    return parts[6];
  }
  try {
    const at = new AtUri(uri);
    return at.rkey ?? "";
  } catch {
    return "";
  }
}
