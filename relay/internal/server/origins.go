package server

import (
	"context"
	"log/slog"
	"net/http"

	"github.com/modelcontextprotocol/go-sdk/auth"

	"github.com/tonimelisma/latchkey/relay/internal/events"
	"github.com/tonimelisma/latchkey/relay/internal/limit"
	"github.com/tonimelisma/latchkey/relay/internal/origins"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// originGate refuses /mcp requests from addresses the account's Owner doesn't allow (FR-185b).
type originGate struct {
	store *store.Store
	list  *origins.List
	rec   *events.Recorder
	log   *slog.Logger
}

// protect checks each request after its token, which says whose account it is for. A setting that
// can't be read refuses: the Owner may have limited it.
func (g *originGate) protect(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		info := auth.TokenInfoFromContext(r.Context())
		if info == nil {
			next.ServeHTTP(w, r)
			return
		}
		stored, err := g.store.AllowedOrigins(r.Context(), info.UserID)
		var rule origins.Rule
		if err == nil {
			rule, err = origins.Parse(stored)
		}
		if err != nil {
			g.log.Error("read who may connect", "user", info.UserID, "err", err)
			http.Error(w, "The relay couldn't check who may connect. Try again.", http.StatusInternalServerError)
			return
		}
		if !g.list.Allows(rule, limit.Address(r.Context())) {
			events.Note(r.Context(), "address not allowed by the account's owner")
			g.rec.Count(r.Context(), store.Event{Kind: events.OriginRefused, UserID: info.UserID, Detail: "its address isn't one you allow"})
			http.Error(w, "The account's owner limited which AI services may connect, and this address isn't one of them. They can change that on their Latchkey account page, under Who can connect.", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// refresh fetches the lists that some account uses (FR-185c).
func (g *originGate) refresh(ctx context.Context) error {
	stored, err := g.store.EveryAllowedOrigins(ctx)
	if err != nil {
		return err
	}
	rules := make([]origins.Rule, 0, len(stored))
	for _, s := range stored {
		if r, err := origins.Parse(s); err == nil {
			rules = append(rules, r)
		}
	}
	return g.list.Refresh(ctx, rules)
}
