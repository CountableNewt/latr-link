package bookmarks

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"github.com/CountableNewt/latr-link/services/go-backend/internal/httpx"
	"github.com/CountableNewt/latr-link/services/go-backend/internal/pds"
	"net/url"
	"strconv"
	"strings"
)

const SpaceType = "link.latr.personal"
const PreferencesCollection = "link.latr.actor.preferences"

func (l *Library) space() string { return "at:space/" + l.repo + "/" + SpaceType + "/self" }
func (l *Library) uri(col, k string) string {
	if l.publicMode {
		return "at://" + l.repo + "/" + col + "/" + k
	}
	return l.space() + "/" + l.repo + "/" + col + "/" + k
}
func (l *Library) ensureSpace(ctx context.Context) error {
	if l.spaceReady {
		return nil
	}
	e := l.client.Call(ctx, "com.atproto.space.createSpace", "POST", nil, map[string]any{"spaceType": SpaceType, "skey": "self", "policy": map[string]any{"$type": "com.atproto.personalspace.policy"}}, nil, true)
	if e != nil && !errors.Is(e, pds.ErrSpaceAlreadyExists) {
		return e
	}
	l.spaceReady = true
	return nil
}
func (l *Library) publicList(ctx context.Context, col string, limit int, cursor string) (page, error) {
	if e := l.capturePublicCommit(ctx); e != nil {
		return page{}, e
	}
	q := url.Values{"repo": {l.repo}, "collection": {col}, "limit": {strconv.Itoa(limit)}}
	if cursor != "" {
		q.Set("cursor", cursor)
	}
	var p page
	e := l.client.Call(ctx, "com.atproto.repo.listRecords", "GET", q, nil, &p, !l.client.Auth.SignatureVerified)
	return p, e
}
func (l *Library) publicAll(ctx context.Context, col string) ([]Record, error) {
	var records []Record
	cursor := ""
	seen := map[string]bool{}
	for {
		p, e := l.publicList(ctx, col, 100, cursor)
		if e != nil {
			return nil, e
		}
		records = append(records, p.Records...)
		if p.Cursor == "" {
			return records, nil
		}
		if seen[p.Cursor] {
			return nil, invalid("invalid_repository_cursor")
		}
		seen[p.Cursor] = true
		cursor = p.Cursor
	}
}

// CopyPublic moves records into the space, then deletes only verified public originals.
// A repository commit snapshot guards deletion against concurrent public changes.
func (l *Library) CopyPublic(ctx context.Context, limit int, cursor string) (map[string]any, error) {
	// Negotiate support before reading or deleting public records.
	_, probeError := l.record(ctx, PreferencesCollection, "self")
	if spacesUnsupported(probeError) || l.publicMode {
		return map[string]any{"ok": true, "scanned": 0, "copied": 0, "reused": 0, "retired": 0, "skippedConflict": 0, "storage": "public"}, nil
	}
	if probeError != nil {
		return nil, probeError
	}
	phase, repoCursor, e := migrationCursor(cursor)
	if e != nil {
		return nil, e
	}
	if phase == "metadata" {
		return l.copyOrphanMetadata(ctx, bound(limit, 25), repoCursor)
	}
	p, e := l.publicList(ctx, Collection, bound(limit, 25), repoCursor)
	if e != nil {
		return nil, e
	}
	out := map[string]any{"ok": true, "scanned": len(p.Records), "copied": 0, "reused": 0, "skippedConflict": 0, "retired": 0, "storage": "space"}
	for _, b := range p.Records {
		if !l.ownedPublicRecord(b, Collection) || str(b.Value, "$type") != Collection {
			out["skippedConflict"] = out["skippedConflict"].(int) + 1
			continue
		}
		k := key(b.URI)
		existing, e := l.rawRecord(ctx, Collection, k)
		if e != nil {
			return nil, e
		}
		if existing != nil && !recordsEqual(existing.Value, b.Value) {
			out["skippedConflict"] = out["skippedConflict"].(int) + 1
			continue
		}
		source, e := l.publicRawRecord(ctx, MetadataCollection, k)
		if e != nil {
			return nil, e
		}
		var value map[string]any
		if source != nil {
			if str(source.Value, "$type") != MetadataCollection || !matches(*source, b) {
				out["skippedConflict"] = out["skippedConflict"].(int) + 1
				continue
			}
			value = clone(source.Value)
			value["bookmarkUri"] = l.uri(Collection, k)
		} else if validBookmark(b) {
			value = metadata(l.uri(Collection, k), str(b.Value, "subject"), "unread")
		}
		var current *Record
		if value != nil {
			current, e = l.rawRecord(ctx, MetadataCollection, k)
			if e != nil {
				return nil, e
			}
			if current != nil && !recordsEqual(current.Value, value) {
				out["skippedConflict"] = out["skippedConflict"].(int) + 1
				continue
			}
		}
		writes := []map[string]any{}
		if existing == nil {
			writes = append(writes, write(Collection, k, clone(b.Value), nil))
		}
		if value != nil && current == nil {
			writes = append(writes, write(MetadataCollection, k, value, nil))
		}
		if e = l.applyMigration(ctx, writes); e != nil {
			if migrationConflict(e) {
				out["skippedConflict"] = out["skippedConflict"].(int) + 1
				continue
			}
			return nil, e
		}
		copied, e := l.rawRecord(ctx, Collection, k)
		if e != nil {
			return nil, e
		}
		verified := copied != nil && recordsEqual(copied.Value, b.Value)
		if value != nil {
			copiedMetadata, e := l.rawRecord(ctx, MetadataCollection, k)
			if e != nil {
				return nil, e
			}
			verified = verified && copiedMetadata != nil && recordsEqual(copiedMetadata.Value, value)
		}
		if !verified {
			out["skippedConflict"] = out["skippedConflict"].(int) + 1
			continue
		}
		sources := []Record{b}
		if source != nil {
			sources = append(sources, *source)
		}
		if e = l.retirePublic(ctx, sources); e != nil {
			if migrationConflict(e) {
				out["skippedConflict"] = out["skippedConflict"].(int) + 1
				continue
			}
			return nil, e
		}
		out["retired"] = out["retired"].(int) + len(sources)
		field := "copied"
		if existing != nil {
			field = "reused"
		}
		out[field] = out[field].(int) + 1
	}
	if p.Cursor != "" {
		out["cursor"] = encodeMigrationCursor("bookmarks", p.Cursor)
	} else {
		out["cursor"] = encodeMigrationCursor("metadata", "")
	}
	return out, nil
}
func (l *Library) GetPreferences(ctx context.Context) (map[string]any, error) {
	if l.publicMode {
		return nil, unsupportedSpaces()
	}
	r, e := l.record(ctx, PreferencesCollection, "self")
	if e != nil {
		return nil, e
	}
	if r == nil {
		return map[string]any{"preferences": nil}, nil
	}
	return map[string]any{"preferences": clone(r.Value)}, nil
}
func (l *Library) SetPreferences(ctx context.Context, p map[string]any) (map[string]any, error) {
	if l.publicMode {
		return nil, unsupportedSpaces()
	}
	for k, v := range p {
		switch k {
		case "theme":
			if v != "system" && v != "light" && v != "dark" {
				return nil, invalid("invalid_theme")
			}
		case "font":
			if v != "sans" && v != "serif" && v != "mono" {
				return nil, invalid("invalid_font")
			}
		case "boldText":
			if _, ok := v.(bool); !ok {
				return nil, invalid("invalid_bold_text")
			}
		default:
			return nil, invalid("invalid_preference")
		}
	}
	r, e := l.record(ctx, PreferencesCollection, "self")
	if e != nil {
		return nil, e
	}
	next := map[string]any{"$type": PreferencesCollection, "theme": "system", "font": "sans", "boldText": false}
	if r != nil {
		next = clone(r.Value)
	}
	for k, v := range p {
		next[k] = v
	}
	if e = l.apply(ctx, []map[string]any{write(PreferencesCollection, "self", next, r)}); e != nil {
		return nil, e
	}
	return map[string]any{"preferences": next}, nil
}

// recordsEqual compares protocol JSON values regardless of local slice representations.
func recordsEqual(a, b map[string]any) bool {
	x, e := json.Marshal(a)
	if e != nil {
		return false
	}
	y, e := json.Marshal(b)
	return e == nil && string(x) == string(y)
}
func migrationConflict(e error) bool {
	var failure *httpx.Error
	return errors.Is(e, pds.ErrConflict) || (errors.As(e, &failure) && failure.Status == 409)
}
func (l *Library) retirePublic(ctx context.Context, records []Record) error {
	writes := make([]map[string]any, 0, len(records))
	for _, r := range records {
		if r.CID == "" || key(r.URI) == "" || r.URI != "at://"+l.repo+"/"+collection(r)+"/"+key(r.URI) {
			return invalid("invalid_source_record")
		}
		writes = append(writes, map[string]any{"$type": "com.atproto.repo.applyWrites#delete", "collection": collection(r), "rkey": key(r.URI)})
	}
	return l.applyPublicSnapshot(ctx, writes)
}

func unsupportedSpaces() error {
	return httpx.NewError(501, "spaces_unsupported", "Your PDS does not support ATProto spaces")
}
func spacesUnsupported(e error) bool {
	var failure *httpx.Error
	return errors.As(e, &failure) && failure.Code == "spaces_unsupported"
}
func (l *Library) publicRecord(ctx context.Context, col, k string) (*Record, error) {
	r, e := l.publicRawRecord(ctx, col, k)
	if e == nil && r != nil && col == Collection && !validBookmark(*r) {
		return nil, invalid("invalid_stored_record")
	}
	return r, e
}
func (l *Library) publicRawRecord(ctx context.Context, col, k string) (*Record, error) {
	if col == PreferencesCollection {
		return nil, unsupportedSpaces()
	}
	if e := l.capturePublicCommit(ctx); e != nil {
		return nil, e
	}
	var r Record
	e := l.client.Call(ctx, "com.atproto.repo.getRecord", "GET", url.Values{"repo": {l.repo}, "collection": {col}, "rkey": {k}}, nil, &r, !l.client.Auth.SignatureVerified)
	if errors.Is(e, pds.ErrNotFound) {
		return nil, nil
	}
	if e != nil {
		return nil, e
	}
	if r.URI != "at://"+l.repo+"/"+col+"/"+k || r.CID == "" || r.Value == nil {
		return nil, invalid("invalid_stored_record")
	}
	return &r, nil
}
func spaceWrites(writes []map[string]any) []map[string]any {
	out := make([]map[string]any, 0, len(writes))
	for _, w := range writes {
		copy := clone(w)
		delete(copy, "swapRecord")
		out = append(out, copy)
	}
	return out
}
func (l *Library) publicApply(ctx context.Context, writes []map[string]any) error {
	out := make([]map[string]any, 0, len(writes))
	for _, w := range writes {
		if str(w, "collection") == PreferencesCollection {
			return unsupportedSpaces()
		}
		copy := clone(w)
		copy["$type"] = strings.Replace(str(w, "$type"), "com.atproto.space.applyWrites#", "com.atproto.repo.applyWrites#", 1)
		out = append(out, copy)
	}
	e := l.applyPublicSnapshot(ctx, out)
	if errors.Is(e, pds.ErrConflict) {
		return httpx.NewError(409, "conflict", "Records changed; retry the operation")
	}
	return e
}

func (l *Library) publicLibraryList(ctx context.Context, col string, limit int, cursor string) (page, error) {
	p, e := l.publicList(ctx, col, limit, cursor)
	if e == nil && col == Collection {
		valid := []Record{}
		for _, r := range p.Records {
			if validBookmark(r) {
				valid = append(valid, r)
			}
		}
		p.Records = valid
	}
	return p, e
}

// Capture the public revision before the first source read. Never refresh it while
// retaining source snapshots: any intervening public mutation must fail deletion.
func (l *Library) capturePublicCommit(ctx context.Context) error {
	if l.publicCommit != "" {
		return nil
	}
	var out struct{ CID string }
	if e := l.client.Call(ctx, "com.atproto.sync.getLatestCommit", "GET", url.Values{"did": {l.repo}}, nil, &out, false); e != nil {
		return e
	}
	if out.CID == "" {
		return httpx.NewError(502, "missing_public_commit", "PDS did not return a public repository revision")
	}
	l.publicCommit = out.CID
	return nil
}
func (l *Library) applyPublicSnapshot(ctx context.Context, writes []map[string]any) error {
	if l.publicCommit == "" {
		return httpx.NewError(502, "missing_public_commit", "Public repository revision was not captured before reading")
	}
	var result struct{ Commit struct{ CID string } }
	e := l.client.Call(ctx, "com.atproto.repo.applyWrites", "POST", nil, map[string]any{"repo": l.repo, "writes": spaceWrites(writes), "swapCommit": l.publicCommit}, &result, true)
	if e != nil {
		return e
	}
	if result.Commit.CID == "" {
		return httpx.NewError(502, "missing_public_commit", "PDS did not return the new repository revision; retry initialization")
	}
	l.publicCommit = result.Commit.CID
	return nil
}

func migrationCursor(cursor string) (phase, repoCursor string, e error) {
	if cursor == "" {
		return "bookmarks", "", nil
	}
	parts := strings.SplitN(cursor, ":", 3)
	if len(parts) != 3 || parts[0] != "v1" || (parts[1] != "b" && parts[1] != "m") {
		return "", "", invalid("invalid_space_migration_cursor")
	}
	decoded, e := base64.RawURLEncoding.DecodeString(parts[2])
	if e != nil {
		return "", "", invalid("invalid_space_migration_cursor")
	}
	phase = "bookmarks"
	if parts[1] == "m" {
		phase = "metadata"
	}
	return phase, string(decoded), nil
}
func encodeMigrationCursor(phase, cursor string) string {
	kind := "b"
	if phase == "metadata" {
		kind = "m"
	}
	return "v1:" + kind + ":" + base64.RawURLEncoding.EncodeToString([]byte(cursor))
}

// Metadata without a public bookmark still belongs to the account. Move it intact,
// rather than treating completion of the bookmark collection as completion of all data.
func (l *Library) copyOrphanMetadata(ctx context.Context, limit int, cursor string) (map[string]any, error) {
	p, e := l.publicList(ctx, MetadataCollection, limit, cursor)
	if e != nil {
		return nil, e
	}
	out := map[string]any{"ok": true, "scanned": len(p.Records), "copied": 0, "reused": 0, "skippedConflict": 0, "retired": 0, "storage": "space"}
	for _, source := range p.Records {
		conflict := func() { out["skippedConflict"] = out["skippedConflict"].(int) + 1 }
		k := key(source.URI)
		if !l.ownedPublicRecord(source, MetadataCollection) || str(source.Value, "$type") != MetadataCollection || str(source.Value, "bookmarkUri") != "at://"+l.repo+"/"+Collection+"/"+k {
			conflict()
			continue
		}
		bookmark, e := l.publicRawRecord(ctx, Collection, k)
		if e != nil {
			return nil, e
		}
		if bookmark != nil {
			conflict()
			continue
		}
		value := clone(source.Value)
		value["bookmarkUri"] = l.uri(Collection, k)
		existing, e := l.rawRecord(ctx, MetadataCollection, k)
		if e != nil {
			return nil, e
		}
		if existing != nil && !recordsEqual(existing.Value, value) {
			conflict()
			continue
		}
		if existing == nil {
			if e = l.applyMigration(ctx, []map[string]any{write(MetadataCollection, k, value, nil)}); e != nil {
				if migrationConflict(e) {
					conflict()
					continue
				}
				return nil, e
			}
		}
		copied, e := l.rawRecord(ctx, MetadataCollection, k)
		if e != nil {
			return nil, e
		}
		if copied == nil || !recordsEqual(copied.Value, value) {
			conflict()
			continue
		}
		if e = l.retirePublic(ctx, []Record{source}); e != nil {
			if migrationConflict(e) {
				conflict()
				continue
			}
			return nil, e
		}
		out["retired"] = out["retired"].(int) + 1
		field := "copied"
		if existing != nil {
			field = "reused"
		}
		out[field] = out[field].(int) + 1
	}
	if p.Cursor != "" {
		out["cursor"] = encodeMigrationCursor("metadata", p.Cursor)
	}
	return out, nil
}

// ownedPublicRecord checks transport identity without interpreting authored fields.
func (l *Library) ownedPublicRecord(r Record, col string) bool {
	k := key(r.URI)
	return k != "" && r.CID != "" && r.Value != nil && r.URI == "at://"+l.repo+"/"+col+"/"+k
}

// applyMigration preserves existing protocol records, including historical values
// that no longer satisfy their Lexicon. Normal edits continue to use apply().
func (l *Library) applyMigration(ctx context.Context, writes []map[string]any) error {
	if len(writes) == 0 {
		return nil
	}
	if l.publicMode {
		return unsupportedSpaces()
	}
	if e := l.ensureSpace(ctx); e != nil {
		return e
	}
	return l.client.Call(ctx, "com.atproto.space.applyWrites", "POST", nil, map[string]any{"space": l.space(), "repo": l.repo, "writes": spaceWrites(writes), "validate": false}, nil, true)
}
