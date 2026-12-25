package browser

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"time"

	"github.com/chromedp/cdproto/network"
	"github.com/chromedp/cdproto/storage"
	"github.com/chromedp/chromedp"

	"github.com/tonimelisma/latchkey/linux/internal/config"
)

// Chromium writes the cookies that have an end date to its profile, and forgets the others (a
// site's session cookies) when it stops. Many sites keep a sign-in in just those, so Latchkey
// keeps them beside the profile and gives them back at the next start.

func (b *Browser) sessionsFile() string {
	return filepath.Join(b.opts.Profile, "latchkey-sessions.json")
}

// keepSessions writes the session cookies when they changed.
func (b *Browser) keepSessions(root context.Context) {
	ctx, cancel := context.WithTimeout(root, 3*time.Second)
	defer cancel()
	res, err := chromedp.CallBrowser(ctx, storage.GetCookies, storage.GetCookiesParams{})
	if err != nil {
		b.opts.Logger.Warn("session cookies not read", "err", err)
		return
	}
	keep := []*network.CookieParam{}
	for _, c := range res.Cookies {
		if !c.Session || c.PartitionKeyOpaque {
			continue
		}
		keep = append(keep, &network.CookieParam{
			Name: c.Name, Value: c.Value, Domain: c.Domain, Path: c.Path, Secure: c.Secure, HTTPOnly: c.HTTPOnly,
			SameSite: c.SameSite, Priority: c.Priority, SourceScheme: c.SourceScheme, SourcePort: c.SourcePort, PartitionKey: c.PartitionKey,
		})
	}
	data, err := json.Marshal(keep)
	if err != nil {
		b.opts.Logger.Warn("session cookies not kept", "err", err)
		return
	}
	b.mu.Lock()
	defer b.mu.Unlock()
	if bytes.Equal(data, b.saved) {
		return
	}
	if err := config.WriteAtomic(b.sessionsFile(), data, 0o600); err != nil {
		b.opts.Logger.Warn("session cookies not kept", "err", err)
		return
	}
	b.saved = data
}

func (b *Browser) restoreSessions(root context.Context) {
	data, err := os.ReadFile(b.sessionsFile())
	if errors.Is(err, os.ErrNotExist) {
		return
	}
	var cookies []*network.CookieParam
	if err == nil {
		err = json.Unmarshal(data, &cookies)
	}
	if err == nil && len(cookies) > 0 {
		ctx, cancel := context.WithTimeout(root, 5*time.Second)
		defer cancel()
		_, err = chromedp.CallBrowser(ctx, storage.SetCookies, storage.SetCookiesParams{Cookies: cookies})
	}
	if err != nil {
		b.opts.Logger.Warn("session cookies not restored", "err", err)
		return
	}
	b.opts.Logger.Info("session cookies restored", "count", len(cookies))
}
