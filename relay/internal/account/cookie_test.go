package account

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// On https the session cookie is a __Host- cookie: Secure, path /, no Domain, so only the
// relay's own host name can set or read it, even under a shared parent name such as sslip.io.
// Plain http (a relay on localhost) can't hold a __Host- cookie and uses the plain name.
//
// Validates: FR-912
func TestTheSessionCookieIsHostOnlyOnHTTPS(t *testing.T) {
	for _, tc := range []struct {
		public, name string
		secure       bool
	}{
		{"https://192-0-2-10.sslip.io", "__Host-latchkey_session", true},
		{"http://localhost:8080", "latchkey_session", false},
	} {
		t.Run(tc.public, func(t *testing.T) {
			ctx := context.Background()
			st, err := store.Open(ctx, filepath.Join(t.TempDir(), "relay.db"))
			require.NoError(t, err)
			t.Cleanup(func() { _ = st.Close() })
			public, err := url.Parse(tc.public)
			require.NoError(t, err)
			svc, err := New(ctx, Config{PublicURL: public, Store: st, SetupCode: "K7PQ-M2XD-9RTA"})
			require.NoError(t, err)
			u, err := st.CreateUser(ctx, "owner@example.com", time.Now())
			require.NoError(t, err)

			for _, set := range []func(http.ResponseWriter, *http.Request) error{
				func(w http.ResponseWriter, r *http.Request) error { return svc.startSession(w, r, u.ID) },
				func(w http.ResponseWriter, _ *http.Request) error { svc.clearSession(w); return nil },
			} {
				w := httptest.NewRecorder()
				r := httptest.NewRequestWithContext(ctx, http.MethodPost, tc.public+"/passkey/login/finish", nil)
				require.NoError(t, set(w, r))
				cookies := w.Result().Cookies()
				require.Len(t, cookies, 1)
				c := cookies[0]
				assert.Equal(t, tc.name, c.Name)
				assert.Equal(t, tc.secure, c.Secure)
				assert.Equal(t, "/", c.Path, "a __Host- cookie's path is /")
				assert.Empty(t, c.Domain, "a __Host- cookie names no domain")
				assert.True(t, c.HttpOnly)
			}
		})
	}
}
