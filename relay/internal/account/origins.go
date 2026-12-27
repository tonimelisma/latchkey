package account

import (
	"context"
	"fmt"
	"net/http"
	"slices"
	"strings"

	"github.com/tonimelisma/latchkey/relay/internal/events"
	"github.com/tonimelisma/latchkey/relay/internal/origins"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

type serviceView struct {
	ID, Name, Source string
	Picked           bool
}

type originsView struct {
	Limited  bool
	Services []serviceView
	Custom   string
	Unread   bool // the stored setting can't be read: every AI service is refused until it is saved again
}

func (s *Service) originsView(ctx context.Context, userID string) originsView {
	stored, err := s.cfg.Store.AllowedOrigins(ctx, userID)
	var rule origins.Rule
	if err == nil {
		rule, err = origins.Parse(stored)
	}
	v := originsView{Limited: rule.Limited || err != nil, Custom: rule.CustomText(), Unread: err != nil}
	for _, x := range origins.Services() {
		v.Services = append(v.Services, serviceView{ID: x.ID, Name: x.Name, Source: x.Source, Picked: slices.Contains(rule.Services, x.ID)})
	}
	return v
}

// setOrigins saves who can connect (FR-185a).
func (s *Service) setOrigins(w http.ResponseWriter, r *http.Request) {
	sess, ok := s.postedUser(w, r)
	if !ok {
		return
	}
	var rule origins.Rule
	switch r.PostFormValue("who") {
	case "any":
	case "only":
		var err error
		if rule, err = origins.New(r.PostForm["service"], r.PostFormValue("custom")); err != nil {
			s.errorPage(w, http.StatusBadRequest, "Nothing was changed", "Go back and "+problem(err)+".")
			return
		}
	default:
		s.errorPage(w, http.StatusBadRequest, "Nothing was changed", "Go back and choose who can connect.")
		return
	}
	if err := s.cfg.Store.SetAllowedOrigins(r.Context(), sess.UserID, rule.String()); err != nil {
		s.errorPage(w, http.StatusInternalServerError, "Something went wrong", "Try again.")
		return
	}
	s.cfg.Events.Record(r.Context(), store.Event{Kind: events.OriginsChanged, UserID: sess.UserID, Detail: originsDetail(rule)})
	if s.cfg.OriginsChanged != nil {
		s.cfg.OriginsChanged(sess.UserID)
	}
	http.Redirect(w, r, "/account?done=origins", http.StatusSeeOther)
}

// problem fits origins.New's errors after "Go back and".
func problem(err error) string {
	if m := err.Error(); strings.HasPrefix(m, "“") {
		return "correct the addresses: " + m
	}
	return err.Error()
}

// originsDetail names no address: the event record holds none (FR-631).
func originsDetail(r origins.Rule) string {
	if !r.Limited {
		return "any AI service"
	}
	var parts []string
	for _, x := range origins.Services() {
		if slices.Contains(r.Services, x.ID) {
			parts = append(parts, x.Name)
		}
	}
	if n := len(r.Custom); n == 1 {
		parts = append(parts, "1 address of your own")
	} else if n > 1 {
		parts = append(parts, fmt.Sprintf("%d addresses of your own", n))
	}
	return "only " + strings.Join(parts, ", ")
}
