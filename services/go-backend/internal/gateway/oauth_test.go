package gateway

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
)

func TestOAuthMetadataHomepageMatchesClientIDOrigin(t *testing.T) {
	for _, tc := range []struct{ name, host, appOrigin string }{
		{"testing gateway", "api.testing.latr.link", "https://testing.latr.link"},
		{"production gateway", "api.latr.link", "https://latr.link"},
		{"same origin preview", "preview.example.com", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("LATR_GATEWAY_OAUTH_PUBLIC_ORIGIN", tc.appOrigin)
			for _, metadata := range []struct{ path, callback string }{
				{"/oauth/client-metadata.json", "/callback"},
				{"/oauth/extension-client-metadata.json", "/extension/callback"},
			} {
				r := httptest.NewRequest(http.MethodGet, "https://"+tc.host+metadata.path, nil)
				w := httptest.NewRecorder()
				(&Server{}).ServeHTTP(w, r)
				if w.Code != http.StatusOK {
					t.Fatalf("metadata status %d: %s", w.Code, w.Body.String())
				}
				var body struct {
					ClientID     string   `json:"client_id"`
					ClientURI    string   `json:"client_uri"`
					RedirectURIs []string `json:"redirect_uris"`
				}
				if err := json.Unmarshal(w.Body.Bytes(), &body); err != nil {
					t.Fatal(err)
				}
				id, err := url.Parse(body.ClientID)
				if err != nil {
					t.Fatal(err)
				}
				home, err := url.Parse(body.ClientURI)
				if err != nil {
					t.Fatal(err)
				}
				if id.Scheme != home.Scheme || id.Host != home.Host || body.ClientID != "https://"+tc.host+metadata.path {
					t.Fatalf("client origin mismatch: id=%s uri=%s", body.ClientID, body.ClientURI)
				}
				callbackOrigin := tc.appOrigin
				if callbackOrigin == "" {
					callbackOrigin = "https://" + tc.host
				}
				if len(body.RedirectURIs) != 1 || body.RedirectURIs[0] != callbackOrigin+metadata.callback {
					t.Fatalf("unexpected callback: %v", body.RedirectURIs)
				}
			}
		})
	}
}
