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
	if e != nil || out["copied"] != 1 {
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
	if len(f.publicSwaps) != 1 || f.publicSwaps[0] != "commit-0" {
		t.Fatal("source snapshot not guarded", f.publicSwaps)
	}
	for _, w := range f.retirements[0] {
		if w["swapRecord"] != nil {
			t.Fatal("unsupported per-write CAS field")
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

func TestUnsupportedPDSUsesExistingPublicBookmarks(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com", "future": true}))
	m := publicRecord(rec(MetadataCollection, "one", metadata(b.URI, "https://example.com", "unread")))
	f := fixture(b, m)
	f.unsupported = true
	l := f.library()
	out, e := l.List(context.Background(), 25, "", "")
	if e != nil || len(out["bookmarks"].([]map[string]any)) != 1 {
		t.Fatalf("fallback list %#v %v", out, e)
	}
	if _, e = l.SetTags(context.Background(), b.URI, []string{"fallback"}); e != nil {
		t.Fatal(e)
	}
	if f.records[b.URI].Value["future"] != true || len(arr(f.records[b.URI].Value, "tags")) != 1 || len(f.writes) != 0 {
		t.Fatal("public update corrupted source")
	}
	if str(f.retirements[0][0], "$type") != "com.atproto.repo.applyWrites#update" || str(f.retirements[0][0], "swapRecord") != "" || f.publicSwaps[0] == "" {
		t.Fatal("public update lost commit guard")
	}
	v, e := l.Save(context.Background(), "https://new.example", nil)
	if e != nil || !strings.HasPrefix(v["uri"].(string), "at://") {
		t.Fatalf("fallback save %#v %v", v, e)
	}
}
func TestUnsupportedPDSDoesNotPublishPreferences(t *testing.T) {
	f := fixture()
	f.unsupported = true
	l := f.library()
	if _, e := l.SetPreferences(context.Background(), map[string]any{"theme": "dark"}); !spacesUnsupported(e) {
		t.Fatal(e)
	}
	if len(f.retirements) != 0 || len(f.writes) != 0 || len(f.records) != 0 {
		t.Fatal("preferences published to public repo")
	}
}
func TestUnsupportedPDSDoesNotMigrateOrDeleteSources(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com"}))
	f := fixture(b)
	f.unsupported = true
	out, e := f.library().CopyPublic(context.Background(), 25, "")
	if e != nil || out["storage"] != "public" || out["retired"] != 0 || len(f.records) != 1 || len(f.retirements) != 0 {
		t.Fatalf("unsupported migration %#v %v", out, e)
	}
}
func TestDeniedSpacesNeverFallsBackToPublic(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com"}))
	f := fixture(b)
	f.denied = true
	l := f.library()
	if _, e := l.List(context.Background(), 25, "", ""); e == nil {
		t.Fatal("denial hidden")
	}
	if l.publicMode || len(f.retirements) != 0 || len(f.writes) != 0 {
		t.Fatal("denial triggered fallback")
	}
	if _, e := l.CopyPublic(context.Background(), 25, ""); e == nil {
		t.Fatal("migration denial hidden")
	}
}

func TestGenericPublic404CannotDiscardMetadataDuringMove(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com"}))
	m := publicRecord(rec(MetadataCollection, "one", metadata(b.URI, "https://example.com", "archived")))
	m.Value["note"] = "preserve me"
	f := fixture(b, m)
	f.publicReadFailure = true
	if _, e := f.library().CopyPublic(context.Background(), 25, ""); e == nil {
		t.Fatal("generic404 treated as absent metadata")
	}
	if len(f.retirements) != 0 || len(f.writes) != 0 || len(f.records) != 2 {
		t.Fatal("source changed after ambiguous404")
	}
}

func TestMigrationAdvancesOnlyOwnCommitWithoutRefreshingSourceSnapshot(t *testing.T) {
	a := publicRecord(rec(Collection, "a", map[string]any{"subject": "https://a.example"}))
	b := publicRecord(rec(Collection, "b", map[string]any{"subject": "https://b.example"}))
	f := fixture(a, b)
	out, e := f.library().CopyPublic(context.Background(), 25, "")
	if e != nil || out["retired"] != 2 {
		t.Fatalf("move %#v %v", out, e)
	}
	if f.commitReads != 1 || len(f.publicSwaps) != 2 || f.publicSwaps[0] != "commit-0" || f.publicSwaps[1] != "commit-1" {
		t.Fatal("migration refreshed stale snapshot or failed to advance its own commits", f.commitReads, f.publicSwaps)
	}
}
func TestPublicFallbackConcurrentMutationRejectsStaleUpdate(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com", "tags": []string{"original"}}))
	f := fixture(b)
	f.unsupported = true
	f.sourceConflict = true
	if _, e := f.library().SetTags(context.Background(), b.URI, []string{"new"}); !migrationConflict(e) {
		t.Fatal("concurrent public mutation was overwritten", e)
	}
	if arr(f.records[b.URI].Value, "tags")[0] != "original" || f.commitReads != 1 {
		t.Fatal("stale snapshot refreshed or original overwritten")
	}
}

func TestOrphanMetadataMovesCompleteUnknownValueBeforeDeleting(t *testing.T) {
	source := publicRecord(rec(MetadataCollection, "orphan", metadata("at://did:plc:test/"+Collection+"/orphan", "https://example.com", "archived")))
	source.Value["future"] = map[string]any{"nested": "preserved"}
	source.Value["note"] = "keep this"
	f := fixture(source)
	l := f.library()
	first, e := l.CopyPublic(context.Background(), 25, "")
	if e != nil || first["cursor"] != "v1:m:" {
		t.Fatalf("missing metadata phase %#v %v", first, e)
	}
	out, e := l.CopyPublic(context.Background(), 25, first["cursor"].(string))
	if e != nil || out["retired"] != 1 || out["copied"] != 1 || out["cursor"] != nil {
		t.Fatalf("orphan move %#v %v", out, e)
	}
	target := f.records[l.uri(MetadataCollection, "orphan")]
	if target.Value["future"] == nil || target.Value["note"] != "keep this" || target.Value["bookmarkUri"] != l.uri(Collection, "orphan") || f.records[source.URI].URI != "" {
		t.Fatal("orphan data lost", target)
	}
}
func TestMetadataPhaseNeverSeparatesConflictingPublicPair(t *testing.T) {
	b := publicRecord(rec(Collection, "one", map[string]any{"subject": "https://example.com"}))
	m := publicRecord(rec(MetadataCollection, "one", metadata(b.URI, "https://example.com", "archived")))
	f := fixture(b, m)
	out, e := f.library().CopyPublic(context.Background(), 25, "v1:m:")
	if e != nil || out["skippedConflict"] != 1 || out["retired"] != 0 || len(f.records) != 2 || len(f.writes) != 0 || len(f.retirements) != 0 {
		t.Fatalf("split pair %#v %v", out, e)
	}
}
func TestMigrationCursorPagesBothCollectionsWithoutFalseCompletion(t *testing.T) {
	b1 := publicRecord(rec(Collection, "a", map[string]any{"subject": "https://a.example"}))
	b2 := publicRecord(rec(Collection, "b", map[string]any{"subject": "https://b.example"}))
	m1 := publicRecord(rec(MetadataCollection, "x", metadata("at://did:plc:test/"+Collection+"/x", "https://x.example", "unread")))
	m2 := publicRecord(rec(MetadataCollection, "y", metadata("at://did:plc:test/"+Collection+"/y", "https://y.example", "archived")))
	f := fixture(b1, b2, m1, m2)
	cursor := ""
	retired := 0
	phases := []string{}
	for i := 0; i < 5; i++ {
		out, e := f.library().CopyPublic(context.Background(), 1, cursor)
		if e != nil {
			t.Fatal(e)
		}
		retired += out["retired"].(int)
		next, _ := out["cursor"].(string)
		if next == "" {
			if i != 3 {
				t.Fatal("unexpected completion", i, out)
			}
			break
		}
		phase, _, e := migrationCursor(next)
		if e != nil {
			t.Fatal(e)
		}
		phases = append(phases, phase)
		cursor = next
	}
	if retired != 4 || len(phases) != 3 || phases[0] != "bookmarks" || phases[1] != "metadata" || phases[2] != "metadata" {
		t.Fatal("incomplete bounded phases", retired, phases)
	}
	for uri := range f.records {
		if strings.HasPrefix(uri, "at://") {
			t.Fatal("left public personal data", uri)
		}
	}
}
func TestOrphanDestinationConflictRetainsPublicMetadata(t *testing.T) {
	source := publicRecord(rec(MetadataCollection, "orphan", metadata("at://did:plc:test/"+Collection+"/orphan", "https://example.com", "archived")))
	dest := rec(MetadataCollection, "orphan", metadata("at:space/did:plc:test/link.latr.personal/self/did:plc:test/"+Collection+"/orphan", "https://example.com", "unread"))
	f := fixture(source, dest)
	out, e := f.library().CopyPublic(context.Background(), 25, "v1:m:")
	if e != nil || out["skippedConflict"] != 1 || len(f.retirements) != 0 || len(f.records) != 2 {
		t.Fatalf("orphan conflict %#v %v", out, e)
	}
}
