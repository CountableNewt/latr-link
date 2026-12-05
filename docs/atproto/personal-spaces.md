# Personal spaces

L@tr stores personal data in `at:space/{did}/link.latr.personal/self`, using the account's own DID as both authority and author and `com.atproto.personalspace.policy` as its access policy.

The space contains:

- `community.lexicon.bookmarks.bookmark`: original community bookmark schema, including authored tags.
- `link.latr.bookmarks.metadata`: reading state and bookmark references, with unknown fields preserved.
- `link.latr.actor.preferences`, record key `self`: theme (`system`, `light`, `dark`), font (`sans`, `serif`, `mono`), and bold text.

A community collection does not need to share the space type's namespace. ATProto's [Spaces Data guide](https://atproto.com/guides/spaces-data) uses ordinary record Lexicons inside spaces, and its [private app tutorial](https://atproto.com/guides/private-app-tutorial) uses community calendar records. The canonical definitions live in the remote `latr-packages` dependency; do not duplicate schemas here.

## Authentication and rollout

Deploy the gateway and client changes together. Web, extension and native OAuth metadata request the same personal-space access, explicitly listing all three collections. Public permissions are limited to deleting verified migration sources. Existing sessions must sign out and sign in again. A spaces-capable PDS is required; unsupported hosts and denied grants produce errors instead of falling back to public writes.

Normal data operations use authenticated `com.atproto.space.listRecords`, `getRecord`, and `applyWrites`. Space creation is lazy, before the first write. List responses lack record URIs; the gateway reconstructs current `at:space/` URIs from the explicit space, author, collection and key. Personal-space access is access control, not end-to-end encryption.

## Move existing data

Use **Move public and legacy bookmarks** in Settings. Import is explicit so a device cannot silently restore a bookmark deleted in the space by reading an old public copy.

The mover pages public community bookmarks, copies their complete values and matching metadata, preserves record keys and unknown fields, and rewrites `bookmarkUri` to the new URI. It verifies the destination records before deleting originals. Public deletion uses the original record CIDs as conditional writes; changed sources remain public for review. Conflicting destination records are never overwritten. A retry reuses verified copies and continues safely. Legacy records use the same source-to-space boundary and preserve their existing conflict checks.

Deletion cannot retract records previously copied by relays, indexers, archives, or other clients. Conflicting and malformed records remain public and are reported. A completed request does not imply every record moved when its `skippedConflict` count is nonzero.

## Preferences and local state

Web and Apple clients load the remote account preferences and cache them locally for startup. Browser edits use an account-scoped retry outbox and cannot overwrite remote preferences after a failed read. Existing unscoped browser settings can seed only one account; account changes discard late asynchronous results. Native preference writes validate the active account before transmission.

OAuth credentials, device environment selection, pending offline saves, and derived preview/query caches stay local or in their existing service caches. Explicit public feedback remains on its community board.

## Concurrency limitation

The current spaces write Lexicons do not expose `swapRecord`. Bookmark and metadata writes are atomic within a space, but read-modify-write edits cannot promise the cross-client compare-and-swap guarantee available in the public repository API. Unknown fields are retained from the fetched record. Concurrent edits on different clients may still overwrite one another; migration refuses existing destination values that differ rather than updating them.

## Verification

Run `bash scripts/ci.sh` for Go race tests/vet/build, migration rehearsals, generated contracts and JS checks. Native core tests use `swift test --package-path apps/apple --disable-sandbox`. Chrome validation of local demo Settings covers rendering and appearance controls only; it bypasses OAuth and PDS requests. Live spaces acceptance requires a fresh OAuth grant on a compatible PDS and is separate from fixture tests.
