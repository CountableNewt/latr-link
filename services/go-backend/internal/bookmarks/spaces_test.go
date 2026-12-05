package bookmarks

import (
	"context"
	"github.com/CountableNewt/latr-link/services/go-backend/internal/auth"
	"strings"
	"testing"
)

func publicRecord(r Record) Record {
	r.URI = "at://did:plc:test/" + collection(r) + "/" + key(r.URI)
	return r
}
func TestCopyPublicMovesUnknownFieldsAndReferencesThenDeletesSources(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com", "future": "preserved"}))
	m := publicRecord(rec(MetadataCollection, "one", metadata(b.URI, "https://example.com", "archived")))
	m.Value["futureMetadata"] = true
	f := fixture(b, m)
	l := f.library()
	out, e := l.CopyPublic(context.Background(), 25, "")
	if e != nil || out["created"] != 1 {
		t.Fatalf("%#v %v", out, e)
	}
	target := f.records[l.uri(Collection, "one")]
	meta := f.records[l.uri(MetadataCollection, "one")]
	if target.Value["future"] != "preserved" || meta.Value["futureMetadata"] != true || meta.Value["bookmarkUri"] != target.URI {
		t.Fatal("copy lost fields", target, meta)
	}
	if len(f.records) != 2 || out["retired"] != 2 || f.records[b.URI].URI != "" || f.records[m.URI].URI != "" {
		t.Fatal("verified source originals not removed", out)
	}
	if len(f.retirements) != 1 || len(f.retirements[0]) != 2 {
		t.Fatal("source pair not deleted atomically")
	}
	for _, w := range f.retirements[0] {
		if w["swapRecord"] == nil {
			t.Fatal("source CID not guarded")
		}
	}
	out, e = l.CopyPublic(context.Background(), 25, "")
	if e != nil || out["scanned"] != 0 || len(f.writes) != 1 {
		t.Fatalf("retry %#v %v", out, e)
	}
}
func TestCopyPublicRetainsDifferentDestination(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://source.example"}))
	destination := rec(Collection, "one", map[string]any{"subject": "https://newer.example"})
	f := fixture(b, destination)
	out, e := f.library().CopyPublic(context.Background(), 25, "")
	if e != nil || out["skippedConflict"] != 1 || len(f.writes) != 0 {
		t.Fatalf("%#v %v", out, e)
	}
}
func TestPreferencesPartialUpdatePreservesFutureFields(t *testing.T) {
	r := rec(PreferencesCollection, "self", map[string]any{"$type": PreferencesCollection, "theme": "dark", "font": "mono", "boldText": false, "future": true})
	f := fixture(r)
	out, e := f.library().SetPreferences(context.Background(), map[string]any{"boldText": true})
	if e != nil {
		t.Fatal(e)
	}
	v := out["preferences"].(map[string]any)
	if v["theme"] != "dark" || v["future"] != true || v["boldText"] != true {
		t.Fatal(v)
	}
	if _, e = f.library().SetPreferences(context.Background(), map[string]any{"font": "bad"}); e == nil {
		t.Fatal("accepted invalid preference")
	}
}
func TestMissingPreferencesCanImportLocalChoice(t *testing.T) {
	f := fixture()
	out, e := f.library().GetPreferences(context.Background())
	if e != nil || out["preferences"] != nil {
		t.Fatalf("%#v %v", out, e)
	}
}
func TestVerifiedViewerStillNeedsSpaceReadProof(t *testing.T) {
	l := fixture().library()
	l.client.Auth.SignatureVerified = true
	l.client.Auth.UpstreamProofs = auth.NewProofPool("")
	_, e := l.List(context.Background(), 25, "", "")
	if e == nil || !strings.Contains(e.Error(), "upstream DPoP") {
		t.Fatal(e)
	}
}

func TestCopyPublicRetainsSourcesWhenDeletionConflicts(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com"}))
	f := fixture(b)
	f.sourceConflict = true
	out, e := f.library().CopyPublic(context.Background(), 25, "")
	if e != nil || out["skippedConflict"] != 1 || out["retired"] != 0 || f.records[b.URI].URI == "" {
		t.Fatalf("unsafe deletion %#v %v", out, e)
	}
}
func TestCopyPublicRetainsSourcesWhenDestinationVerificationFails(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com"}))
	f := fixture(b)
	f.corruptCopy = true
	out, e := f.library().CopyPublic(context.Background(), 25, "")
	if e != nil || out["skippedConflict"] != 1 || len(f.retirements) != 0 || f.records[b.URI].URI == "" {
		t.Fatalf("unverified deletion %#v %v", out, e)
	}
}
func TestLegacyRetainsSourcesWhenDestinationVerificationFails(t *testing.T) {
	b := rec("link.latr.saved.item", "old", map[string]any{"subjectUri": "https://example.com", "savedAt": "2026"})
	f := fixture(b)
	f.corruptCopy = true
	out, e := f.library().Migrate(context.Background(), 25, "")
	if e != nil || out["skippedConflict"] != 1 || len(f.retirements) != 0 || f.records[b.URI].URI == "" {
		t.Fatalf("unverified deletion %#v %v", out, e)
	}
}
func TestLegacyRetainsSourcesWhenPublicCASConflicts(t *testing.T) {
	b := rec("link.latr.saved.item", "old", map[string]any{"subjectUri": "https://example.com", "savedAt": "2026"})
	f := fixture(b)
	f.sourceConflict = true
	out, e := f.library().Migrate(context.Background(), 25, "")
	if e != nil || out["skippedConflict"] != 1 || out["retired"] != 0 || f.records[b.URI].URI == "" {
		t.Fatalf("unsafe deletion %#v %v", out, e)
	}
}
