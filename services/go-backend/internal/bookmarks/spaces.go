package bookmarks

import (
	"context"
	"encoding/json"
	"errors"
	"github.com/CountableNewt/latr-link/services/go-backend/internal/httpx"
	"github.com/CountableNewt/latr-link/services/go-backend/internal/pds"
	"net/url"
	"strconv"
)

const SpaceType = "link.latr.personal"
const PreferencesCollection = "link.latr.actor.preferences"

func (l *Library) space() string            { return "at:space/" + l.repo + "/" + SpaceType + "/self" }
func (l *Library) uri(col, k string) string { return l.space() + "/" + l.repo + "/" + col + "/" + k }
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
// Original CIDs guard the atomic public deletion against concurrent source changes.
func (l *Library) CopyPublic(ctx context.Context, limit int, cursor string) (map[string]any, error) {
	p, e := l.publicList(ctx, Collection, bound(limit, 25), cursor)
	if e != nil {
		return nil, e
	}
	out := map[string]any{"ok": true, "scanned": len(p.Records), "created": 0, "reused": 0, "skippedConflict": 0, "retired": 0}
	for _, b := range p.Records {
		if !validBookmark(b) {
			out["skippedConflict"] = out["skippedConflict"].(int) + 1
			continue
		}
		k := key(b.URI)
		existing, e := l.record(ctx, Collection, k)
		if e != nil {
			return nil, e
		}
		if existing != nil && !recordsEqual(existing.Value, b.Value) {
			out["skippedConflict"] = out["skippedConflict"].(int) + 1
			continue
		}
		var source Record
		e = l.client.Call(ctx, "com.atproto.repo.getRecord", "GET", url.Values{"repo": {l.repo}, "collection": {MetadataCollection}, "rkey": {k}}, nil, &source, !l.client.Auth.SignatureVerified)
		if e != nil && !errors.Is(e, pds.ErrNotFound) {
			return nil, e
		}
		value := metadata(l.uri(Collection, k), str(b.Value, "subject"), "unread")
		if e == nil {
			if !matches(source, b) {
				out["skippedConflict"] = out["skippedConflict"].(int) + 1
				continue
			}
			value = clone(source.Value)
			value["bookmarkUri"] = l.uri(Collection, k)
		}
		current, e := l.record(ctx, MetadataCollection, k)
		if e != nil {
			return nil, e
		}
		if current != nil && !recordsEqual(current.Value, value) {
			out["skippedConflict"] = out["skippedConflict"].(int) + 1
			continue
		}
		writes := []map[string]any{}
		if existing == nil {
			writes = append(writes, write(Collection, k, clone(b.Value), nil))
		}
		if current == nil {
			writes = append(writes, write(MetadataCollection, k, value, nil))
		}
		if e = l.apply(ctx, writes); e != nil {
			var conflict *httpx.Error
			if errors.As(e, &conflict) && conflict.Status == 409 {
				out["skippedConflict"] = out["skippedConflict"].(int) + 1
				continue
			}
			return nil, e
		}
		copied, e := l.record(ctx, Collection, k)
		if e != nil {
			return nil, e
		}
		copiedMetadata, e := l.record(ctx, MetadataCollection, k)
		if e != nil {
			return nil, e
		}
		if copied == nil || copiedMetadata == nil || !recordsEqual(copied.Value, b.Value) || !recordsEqual(copiedMetadata.Value, value) {
			out["skippedConflict"] = out["skippedConflict"].(int) + 1
			continue
		}
		sources := []Record{b}
		if source.URI != "" {
			sources = append(sources, source)
		}
		if e = l.retirePublic(ctx, sources); e != nil {
			if migrationConflict(e) {
				out["skippedConflict"] = out["skippedConflict"].(int) + 1
				continue
			}
			return nil, e
		}
		out["retired"] = out["retired"].(int) + len(sources)
		field := "created"
		if existing != nil {
			field = "reused"
		}
		out[field] = out[field].(int) + 1
	}
	if p.Cursor != "" {
		out["cursor"] = p.Cursor
	}
	return out, nil
}
func (l *Library) GetPreferences(ctx context.Context) (map[string]any, error) {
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
		writes = append(writes, map[string]any{"$type": "com.atproto.repo.applyWrites#delete", "collection": collection(r), "rkey": key(r.URI), "swapRecord": r.CID})
	}
	return l.client.Call(ctx, "com.atproto.repo.applyWrites", "POST", nil, map[string]any{"repo": l.repo, "writes": writes}, nil, true)
}
