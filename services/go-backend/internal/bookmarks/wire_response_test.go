package bookmarks

import (
	"bytes"
	"context"
	"encoding/base64"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"testing"

	"github.com/CountableNewt/latr-link/services/go-backend/internal/auth"
	"github.com/CountableNewt/latr-link/services/go-backend/internal/httpx"
)

func wireResponseLibrary(t *testing.T, method, body string) *Library {
	t.Helper()
	claims := base64.RawURLEncoding.EncodeToString([]byte(`{"htu":"https://pds.example/xrpc/` + method + `","htm":"GET"}`))
	a := auth.Context{DID: "did:plc:wire", PDSEndpoint: "https://pds.example", SignatureVerified: true, UpstreamProofs: auth.NewProofPool("header." + claims + ".signature")}
	client := &http.Client{Transport: transport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Path != "/xrpc/"+method || r.Method != http.MethodGet {
			t.Fatalf("unexpected wire request: %s %s", r.Method, r.URL)
		}
		if r.Header.Get("DPoP") == "" {
			t.Fatal("private space read omitted authentication")
		}
		return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
	})}
	return New(a, client)
}

func TestSpaceWireResponseIdentityDiagnostics(t *testing.T) {
	const privateValue = "wire-private-value-must-not-be-logged"
	var logs bytes.Buffer
	previous := slog.Default()
	slog.SetDefault(slog.New(slog.NewJSONHandler(&logs, nil)))
	t.Cleanup(func() { slog.SetDefault(previous) })
	for _, tc := range []struct{ name, method, body, detail string }{
		{"get missing URI", "com.atproto.space.getRecord", `{"cid":"bafy-wire","value":{"theme":"dark","private":"` + privateValue + `"}}`, "requested record address"},
		{"get wrong URI", "com.atproto.space.getRecord", `{"uri":"at://did:plc:wire/link.latr.actor.preferences/self","cid":"bafy-wire","value":{"theme":"dark","private":"` + privateValue + `"}}`, "requested record address"},
		{"list missing collection", "com.atproto.space.listRecords", `{"records":[{"rkey":"one","cid":"bafy-wire","value":{"private":"` + privateValue + `"}}]}`, "collection or missing record key"},
		{"list missing record key", "com.atproto.space.listRecords", `{"records":[{"collection":"link.latr.bookmarks.metadata","cid":"bafy-wire","value":{"private":"` + privateValue + `"}}]}`, "collection or missing record key"},
		{"list wrong collection", "com.atproto.space.listRecords", `{"records":[{"collection":"app.bsky.feed.post","rkey":"one","cid":"bafy-wire","value":{"private":"` + privateValue + `"}}]}`, "collection or missing record key"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			l := wireResponseLibrary(t, tc.method, tc.body)
			var err error
			if tc.method == "com.atproto.space.getRecord" {
				_, err = l.record(context.Background(), PreferencesCollection, "self")
			} else {
				_, err = l.list(context.Background(), MetadataCollection, 25, "")
			}
			var failure *httpx.Error
			if !errors.As(err, &failure) || failure.Status != http.StatusBadGateway || failure.Code != "invalid_stored_record" || !strings.Contains(failure.Message, tc.detail) {
				t.Fatalf("unexpected identity error: %#v", err)
			}
			if strings.Contains(failure.Message, privateValue) {
				t.Fatal("diagnostic response exposed record contents")
			}
		})
	}
	if strings.Contains(logs.String(), privateValue) {
		t.Fatal("identity log exposed record contents")
	}
}

func TestSpaceWireResponseAcceptsExplicitRecordIdentity(t *testing.T) {
	l := wireResponseLibrary(t, "com.atproto.space.getRecord", `{"uri":"at:space/did:plc:wire/link.latr.personal/self/did:plc:wire/link.latr.actor.preferences/self","cid":"bafy-wire","value":{"$type":"link.latr.actor.preferences","theme":"dark"}}`)
	record, err := l.record(context.Background(), PreferencesCollection, "self")
	if err != nil || record == nil || record.CID != "bafy-wire" || record.Value["theme"] != "dark" {
		t.Fatalf("valid literal wire record rejected: %#v %v", record, err)
	}
}
