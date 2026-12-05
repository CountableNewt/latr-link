# Personal spaces

Spaces are the required storage model on capable hosts. L@tr stores personal data in `at:space/{did}/link.latr.personal/self`, using the account's own DID as both authority and author and `com.atproto.personalspace.policy` as its access policy.

The space contains:

- `community.lexicon.bookmarks.bookmark`: original community bookmark schema, including authored tags.
- `link.latr.bookmarks.metadata`: reading state and bookmark references, with unknown fields preserved.
- `link.latr.actor.preferences`, record key `self`: theme (`system`, `light`, `dark`), font (`sans`, `serif`, `mono`), and bold text.

A community collection does not need to share the space type's namespace. ATProto's [Spaces Data guide](https://atproto.com/guides/spaces-data) uses ordinary record Lexicons inside spaces, and its [private app tutorial](https://atproto.com/guides/private-app-tutorial) uses community calendar records. The canonical definitions live in the remote `latr-packages` dependency; do not duplicate schemas here.

## Authentication and rollout

Deploy the gateway and client changes together. Web, extension and native OAuth metadata request the same personal-space access, explicitly listing all three collections. The declared metadata also includes the existing public bookmark permissions for hosts without spaces. Before authorization, clients probe the verified PDS; an explicit unsupported-method response removes space scopes from the request so older OAuth servers can sign in. Existing sessions on spaces-capable hosts must sign out and sign in again. Authentication failures, timeouts, generic missing resources, and denied grants never select public storage.

Normal data operations use authenticated `com.atproto.space.listRecords`, `getRecord`, and `applyWrites`. Space creation is lazy, before the first write. List responses lack record URIs; the gateway reconstructs current `at:space/` URIs from the explicit space, author, collection and key. Personal-space access is access control, not end-to-end encryption.

## Automatic setup and migration

Before library access or saving, clients initialize account storage automatically. On a spaces-capable host they move all public and legacy bookmarks, with pagination, before continuing. Concurrent requests share initialization; failed or conflicting migrations block access and retry instead of displaying an empty successful library. Settings exposes **Retry storage setup**, not an opt-in storage choice.

Only an explicit unsupported spaces API response selects the existing public bookmark and metadata path. Such hosts keep configuration preferences locally, as before; the app does not publish preferences as a side effect of fallback. Capability is checked again in a new runtime so a PDS upgrade can enable migration. Space writes are never redirected to public storage after a partial space operation or an authorization failure.

The mover pages public community bookmarks, copies their complete values and matching metadata, preserves record keys and unknown fields, and rewrites `bookmarkUri` to the new URI. A second bounded phase moves orphan metadata whose public bookmark is explicitly absent, so completion does not leave those records public. Migration cursors are opaque and versioned across both phases. It verifies the destination records before deleting originals. Historical schema-invalid records are copied unchanged with schema validation disabled only for source-preservation writes; their missing fields are never invented. Normal edits retain validation, and unreadable bookmark records stay preserved in the space without being rendered. Public deletion uses a repository commit captured before reading source records and a top-level `swapCommit` batch guard; concurrent public edits leave sources in place for review. Conflicting destination records are never overwritten. A retry reuses verified copies and continues safely. Legacy records use the same source-to-space boundary and preserve their existing conflict checks.

Deletion cannot retract records previously copied by relays, indexers, archives, or other clients. Conflicting and malformed records remain public and are reported. A completed page does not imply every record moved when its `skippedConflict` count is nonzero; application initialization treats those counts as blockers.

## Preferences and local state

Web and Apple clients load the remote account preferences and cache them locally for startup. Browser edits use an account-scoped retry outbox and cannot overwrite remote preferences after a failed read. Existing unscoped browser settings can seed only one account; account changes discard late asynchronous results. Native preference writes validate the active account before transmission.

OAuth credentials, device environment selection, pending offline saves, and derived preview/query caches stay local or in their existing service caches. Explicit public feedback remains on its community board.

## Concurrency limitation

The current spaces write Lexicons expose neither per-record `swapRecord` nor repository-level `swapCommit`. Public batch writes support a top-level `swapCommit`, not per-write `swapRecord`. Bookmark and metadata writes are atomic within a space, but read-modify-write edits cannot promise the cross-client compare-and-swap guarantee available in the public repository API. Unknown fields are retained from the fetched record. Concurrent edits on different clients may still overwrite one another; migration refuses existing destination values that differ rather than updating them.

## Verification

Run `bash scripts/ci.sh` for Go race tests/vet/build, migration rehearsals, generated contracts and JS checks. Native core tests use `swift test --package-path apps/apple --disable-sandbox`. Chrome validation of local demo Settings covers rendering and appearance controls only; it bypasses OAuth and PDS requests. Live spaces acceptance requires a fresh OAuth grant on a compatible PDS and is separate from fixture tests.
