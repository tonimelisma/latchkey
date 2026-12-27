// Package origins says which addresses may use an account's machines through /mcp (FR-185b): any, or
// only those of the AI services its Owner picked and the addresses they typed.
package origins

import (
	"context"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"time"
)

const (
	// MaxCustom is the most addresses and ranges of their own an Owner can list.
	MaxCustom = 100
	// refreshAfter is how old a service's fetched list may get before it is fetched again.
	refreshAfter = 12 * time.Hour
	maxList      = 1 << 20
	// widest is the largest network accepted from a fetched list, so a broken list can't admit
	// everyone. The widest one OpenAI published on 2026-12-26 is a /16.
	widest4, widest6 = 12, 28
)

// Service is an AI service whose company publishes the addresses its connectors call from.
type Service struct {
	ID, Name string
	// Source is the company's page or file that lists them.
	Source string
	fixed  []netip.Prefix
	fetch  bool // Source is a file to fetch; fixed is the copy built in
}

//go:embed openai.json
var openAI []byte

var services = []Service{
	{
		ID: "anthropic", Name: "Anthropic", Source: "https://platform.claude.com/docs/en/api/ip-addresses",
		fixed: []netip.Prefix{netip.MustParsePrefix("160.79.104.0/21"), netip.MustParsePrefix("153.61.208.0/20")},
	},
	{ID: "openai", Name: "OpenAI", Source: "https://openai.com/chatgpt-connectors.json", fetch: true, fixed: mustParse(openAI)},
}

// Services are the templates an Owner can pick from.
func Services() []Service { return slices.Clone(services) }

// Rule is one account's setting. The zero value allows any address.
type Rule struct {
	Limited  bool
	Services []string // IDs, in Services' order
	Custom   []netip.Prefix
}

// New makes a limiting rule from what the Owner picked and typed: addresses and ranges apart by
// commas, spaces or lines.
func New(ids []string, typed string) (Rule, error) {
	r := Rule{Limited: true}
	for _, s := range services {
		if slices.Contains(ids, s.ID) {
			r.Services = append(r.Services, s.ID)
		}
	}
	for _, f := range strings.FieldsFunc(typed, func(c rune) bool { return c == ',' || c == ' ' || c == '\n' || c == '\r' || c == '\t' }) {
		p, err := parse(f)
		if err != nil {
			return Rule{}, err
		}
		if !slices.Contains(r.Custom, p) {
			r.Custom = append(r.Custom, p)
		}
	}
	switch {
	case len(r.Custom) > MaxCustom:
		return Rule{}, fmt.Errorf("list at most %d addresses and ranges", MaxCustom)
	case len(r.Services) == 0 && len(r.Custom) == 0:
		return Rule{}, errors.New("choose a service or type an address, or choose any AI service")
	}
	return r, nil
}

func parse(s string) (netip.Prefix, error) {
	if a, err := netip.ParseAddr(s); err == nil && a.Zone() == "" {
		a = a.Unmap()
		return netip.PrefixFrom(a, a.BitLen()), nil
	}
	p, err := netip.ParsePrefix(s)
	if err != nil || p.Addr().Is4In6() {
		return netip.Prefix{}, fmt.Errorf("“%.60s” isn't an IP address or range. Write them like 203.0.113.7 or 203.0.113.0/24", s)
	}
	return p.Masked(), nil
}

// CustomText is the Owner's own addresses, one a line, as the form shows them.
func (r Rule) CustomText() string {
	lines := make([]string, len(r.Custom))
	for i, p := range r.Custom {
		if lines[i] = p.String(); p.IsSingleIP() {
			lines[i] = p.Addr().String()
		}
	}
	return strings.Join(lines, "\n")
}

// String is the rule as the database keeps it: "" for any, or the picked services and addresses.
func (r Rule) String() string {
	if !r.Limited {
		return ""
	}
	return strings.Join(append(slices.Clone(r.Services), strings.Fields(r.CustomText())...), ",")
}

// Parse reads what String wrote. An error means the stored value can't be trusted: refuse.
func Parse(stored string) (Rule, error) {
	if stored == "" {
		return Rule{}, nil
	}
	var ids, typed []string
	for f := range strings.SplitSeq(stored, ",") {
		if slices.ContainsFunc(services, func(s Service) bool { return s.ID == f }) {
			ids = append(ids, f)
		} else {
			typed = append(typed, f)
		}
	}
	return New(ids, strings.Join(typed, ","))
}

// List holds the services' current addresses.
type List struct {
	client *http.Client
	now    func() time.Time

	mu      sync.Mutex
	fetched map[string][]netip.Prefix
	at      map[string]time.Time
}

// NewList starts from the addresses built in. client nil means one with a 10 s limit.
func NewList(client *http.Client, now func() time.Time) *List {
	if client == nil {
		client = &http.Client{Timeout: 10 * time.Second}
	}
	if now == nil {
		now = time.Now
	}
	return &List{client: client, now: now, fetched: map[string][]netip.Prefix{}, at: map[string]time.Time{}}
}

// Allows reports whether a request from the address passes the rule. An address that can't be read
// passes only a rule that allows any.
func (l *List) Allows(r Rule, address string) bool {
	if !r.Limited {
		return true
	}
	a, err := netip.ParseAddr(address)
	if err != nil {
		return false
	}
	a = a.Unmap().WithZone("")
	in := func(ps []netip.Prefix) bool {
		return slices.ContainsFunc(ps, func(p netip.Prefix) bool { return p.Contains(a) })
	}
	if in(r.Custom) {
		return true
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	for _, s := range services {
		if !slices.Contains(r.Services, s.ID) {
			continue
		}
		ps, ok := l.fetched[s.ID]
		if !ok {
			ps = s.fixed
		}
		if in(ps) {
			return true
		}
	}
	return false
}

// Refresh fetches the lists that the rules use and that are due. What can't be fetched or read keeps
// the addresses it had.
func (l *List) Refresh(ctx context.Context, rules []Rule) error {
	var errs []error
	for _, s := range services {
		used := slices.ContainsFunc(rules, func(r Rule) bool { return slices.Contains(r.Services, s.ID) })
		l.mu.Lock()
		due := l.at[s.ID].IsZero() || l.now().Sub(l.at[s.ID]) >= refreshAfter
		l.mu.Unlock()
		if !s.fetch || !used || !due {
			continue
		}
		ps, err := l.get(ctx, s.Source)
		if err != nil {
			errs = append(errs, fmt.Errorf("%s's addresses: %w", s.Name, err))
			continue
		}
		l.mu.Lock()
		l.fetched[s.ID], l.at[s.ID] = ps, l.now()
		l.mu.Unlock()
	}
	return errors.Join(errs...)
}

func (l *List) get(ctx context.Context, url string) ([]netip.Prefix, error) {
	ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	res, err := l.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer func() { _ = res.Body.Close() }()
	if res.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("answered %d", res.StatusCode)
	}
	b, err := io.ReadAll(io.LimitReader(res.Body, maxList))
	if err != nil {
		return nil, err
	}
	return read(b)
}

// read reads a list as OpenAI writes it: {"prefixes":[{"ipv4Prefix":"…"},{"ipv6Prefix":"…"}]}.
func read(b []byte) ([]netip.Prefix, error) {
	var file struct {
		Prefixes []struct {
			V4 string `json:"ipv4Prefix"`
			V6 string `json:"ipv6Prefix"`
		} `json:"prefixes"`
	}
	if err := json.Unmarshal(b, &file); err != nil {
		return nil, err
	}
	var out []netip.Prefix
	for _, f := range file.Prefixes {
		for _, s := range []string{f.V4, f.V6} {
			if s == "" {
				continue
			}
			p, err := parse(s)
			if err != nil {
				return nil, err
			}
			if (p.Addr().Is4() && p.Bits() < widest4) || (p.Addr().Is6() && p.Bits() < widest6) {
				return nil, fmt.Errorf("%s is too wide to be one company's", p)
			}
			out = append(out, p)
		}
	}
	if len(out) == 0 {
		return nil, errors.New("it lists no addresses")
	}
	return out, nil
}

func mustParse(b []byte) []netip.Prefix {
	ps, err := read(b)
	if err != nil {
		panic(err)
	}
	return ps
}
