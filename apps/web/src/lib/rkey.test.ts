import { describe, expect, test } from "bun:test";
import { rkeyFromAtUri } from "./rkey";

const space = "at:space/did:plc:viewer/link.latr.personal/self/did:plc:viewer/community.lexicon.bookmarks.bookmark/item1";

describe("record keys", () => {
  test("extracts a migrated bookmark key from its Spaces URI", () => {
    expect(rkeyFromAtUri(space)).toBe("item1");
  });

  test("preserves public record keys used by feedback and demo rows", () => {
    expect(rkeyFromAtUri("at://did:plc:viewer/community.lexicon.bookmarks.bookmark/item1")).toBe("item1");
    expect(rkeyFromAtUri("at://viewer.example/app.bsky.feed.post/post1")).toBe("post1");
  });

  test("returns no key for malformed or incomplete identities without crashing rendering", () => {
    for (const uri of ["", "not a URI", space + "/extra", space.replace("/self/", "//"),
      space.replace("did:plc:viewer", "invalid"), space.replace("/item1", "/.."),
      space.replace("community.lexicon.bookmarks.bookmark", "invalid"), "at:space/did:plc:viewer/link.latr.personal/self"]) {
      expect(rkeyFromAtUri(uri)).toBe("");
    }
  });
});
