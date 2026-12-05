package bookmarks

import (
	"context"
	"testing"
)

func malformedPublicPair() (Record, Record) {
	b := Record{URI: "at://did:plc:test/community.lexicon.bookmarks.bookmark/broken", CID: "cid-broken", Value: map[string]any{"$type": Collection, "future": map[string]any{"preserve": true}}}
	m := Record{URI: "at://did:plc:test/link.latr.bookmarks.metadata/broken", CID: "cid-meta", Value: map[string]any{"$type": MetadataCollection, "bookmarkUri": b.URI, "subject": "", "state": "archived", "note": "retain historical state"}}
	return b, m
}

func TestMigrationPreservesMalformedPairWithoutRepairingFields(t *testing.T) {
	b, m := malformedPublicPair()
	f := fixture(b, m)
	l := f.library()
	result, err := l.CopyPublic(context.Background(), 25, "")
	if err != nil || result["copied"] != 1 || result["retired"] != 2 {
		t.Fatalf("copy failed: %#v %v", result, err)
	}
	copied := f.records[l.uri(Collection, "broken")]
	if !recordsEqual(copied.Value, b.Value) {
		t.Fatal("malformed bookmark contents changed")
	}
	if _, exists := copied.Value["subject"]; exists {
		t.Fatal("invented missing subject")
	}
	if _, exists := copied.Value["createdAt"]; exists {
		t.Fatal("invented missing createdAt")
	}
	copiedMetadata := f.records[l.uri(MetadataCollection, "broken")]
	expected := clone(m.Value)
	expected["bookmarkUri"] = l.uri(Collection, "broken")
	if !recordsEqual(copiedMetadata.Value, expected) {
		t.Fatal("metadata contents lost")
	}
	if len(f.validationFlags) != 1 || f.validationFlags[0] == nil || *f.validationFlags[0] {
		t.Fatal("verbatim migration did not disable schema validation explicitly")
	}
	if _, exists := f.records[b.URI]; exists {
		t.Fatal("verified public bookmark retained")
	}
	if _, exists := f.records[m.URI]; exists {
		t.Fatal("verified public metadata retained")
	}
	if _, err := l.record(context.Background(), Collection, "broken"); err == nil {
		t.Fatal("normal record read accepted malformed bookmark")
	}
}

func TestMigrationDoesNotInventMetadataForMalformedBookmark(t *testing.T) {
	b, _ := malformedPublicPair()
	f := fixture(b)
	l := f.library()
	result, err := l.CopyPublic(context.Background(), 25, "")
	if err != nil || result["copied"] != 1 {
		t.Fatalf("%#v %v", result, err)
	}
	if _, exists := f.records[l.uri(MetadataCollection, "broken")]; exists {
		t.Fatal("invented metadata for malformed bookmark")
	}
}

func TestMigrationReusesExistingMalformedPrivateCopies(t *testing.T) {
	b, m := malformedPublicPair()
	f := fixture(b, m)
	l := f.library()
	privateB := b
	privateB.URI = l.uri(Collection, "broken")
	privateB.Value = clone(b.Value)
	privateM := m
	privateM.URI = l.uri(MetadataCollection, "broken")
	privateM.Value = clone(m.Value)
	privateM.Value["bookmarkUri"] = privateB.URI
	f.records[privateB.URI] = privateB
	f.records[privateM.URI] = privateM
	result, err := l.CopyPublic(context.Background(), 25, "")
	if err != nil || result["reused"] != 1 || result["retired"] != 2 || len(f.writes) != 0 {
		t.Fatalf("retry failed: %#v %v", result, err)
	}
}

func TestNormalLibraryFiltersMalformedRecordsAndKeepsWriteValidation(t *testing.T) {
	b, _ := malformedPublicPair()
	b.URI = "at:space/did:plc:test/link.latr.personal/self/did:plc:test/community.lexicon.bookmarks.bookmark/broken"
	good := rec(Collection, "good", map[string]any{"subject": "https://example.com"})
	f := fixture(b, good)
	l := f.library()
	result, err := l.List(context.Background(), 25, "", "")
	if err != nil {
		t.Fatal(err)
	}
	rows := result["bookmarks"].([]map[string]any)
	if len(rows) != 1 || rows[0]["uri"] != good.URI {
		t.Fatal("normal library rendered malformed bookmark", result)
	}
	if _, err = l.SetTags(context.Background(), good.URI, []string{"normal"}); err != nil {
		t.Fatal(err)
	}
	if len(f.validationFlags) != 1 || f.validationFlags[0] != nil {
		t.Fatal("normal edit disabled schema validation")
	}
}

func TestMigrationPreservesSourcesWithMissingOrUnownedIdentity(t *testing.T) {
	for _, name := range []string{"missing CID", "wrong owner"} {
		t.Run(name, func(t *testing.T) {
			b, _ := malformedPublicPair()
			if name == "missing CID" {
				b.CID = ""
			} else {
				b.URI = "at://did:plc:other/community.lexicon.bookmarks.bookmark/broken"
			}
			f := fixture(b)
			result, err := f.library().CopyPublic(context.Background(), 25, "")
			if err != nil || result["skippedConflict"] != 1 || len(f.writes) != 0 || len(f.retirements) != 0 {
				t.Fatalf("unsafe identity accepted: %#v %v", result, err)
			}
			if _, exists := f.records[b.URI]; !exists {
				t.Fatal("source removed")
			}
		})
	}
}

func TestOrphanPhaseRetainsMetadataForExistingMalformedBookmark(t *testing.T) {
	b, m := malformedPublicPair()
	f := fixture(b, m)
	l := f.library()
	result, err := l.CopyPublic(context.Background(), 25, encodeMigrationCursor("metadata", ""))
	if err != nil || result["skippedConflict"] != 1 || result["retired"] != 0 || len(f.retirements) != 0 {
		t.Fatalf("malformed existing bookmark aborted orphan phase: %#v %v", result, err)
	}
	if _, exists := f.records[m.URI]; !exists {
		t.Fatal("metadata for present bookmark removed")
	}
}

func TestMalformedMigrationNeverOverwritesDifferentPrivateContents(t *testing.T) {
	b, m := malformedPublicPair()
	f := fixture(b, m)
	l := f.library()
	private := b
	private.URI = l.uri(Collection, "broken")
	private.Value = clone(b.Value)
	private.Value["future"] = "newer private edit"
	f.records[private.URI] = private
	result, err := l.CopyPublic(context.Background(), 25, "")
	if err != nil || result["skippedConflict"] != 1 || len(f.writes) != 0 || len(f.retirements) != 0 {
		t.Fatalf("conflict not preserved: %#v %v", result, err)
	}
	if f.records[private.URI].Value["future"] != "newer private edit" {
		t.Fatal("private record overwritten")
	}
	if _, exists := f.records[b.URI]; !exists {
		t.Fatal("public source removed on conflict")
	}
}
