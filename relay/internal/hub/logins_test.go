package hub_test

import (
	"bytes"
	"context"
	"fmt"
	"log/slog"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/testagent"
)

const pretendPassword = "pretend-Passw0rd-9481"

func signIns(at time.Time) *agentproto.Logins {
	return &agentproto.Logins{At: at, Logins: []agentproto.Login{{Title: "Example", Site: "example.com", User: "sam", Password: pretendPassword}}}
}

// machine adds a machine to an account.
func (e *env) machine(user store.User, kind string, features ...string) *testagent.Agent {
	e.t.Helper()
	a := testagent.New(e.url, "")
	d, err := e.store.CreateDevice(context.Background(), store.NewDevice{UserID: user.ID, Name: "Other", Kind: kind, PublicKey: a.PublicKeyDER(), TakesLogins: kind == store.KindLinux && len(features) > 0}, time.Now())
	require.NoError(e.t, err)
	a.DeviceID, a.Kind, a.Features = d.ID, kind, features
	return a
}

func dialAgent(t *testing.T, a *testagent.Agent) *testagent.Conn {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	c, err := a.Dial(ctx)
	require.NoError(t, err)
	t.Cleanup(func() { _ = c.Close() })
	return c
}

func got[T any](t *testing.T, ch <-chan T, what string) T {
	t.Helper()
	select {
	case v := <-ch:
		return v
	case <-time.After(3 * time.Second):
		t.Fatalf("no %s", what)
		panic("unreachable")
	}
}

func nothing[T any](t *testing.T, ch <-chan T, what string) {
	t.Helper()
	select {
	case <-ch:
		t.Fatalf("unexpected %s", what)
	case <-time.After(300 * time.Millisecond):
	}
}

// The Mac is asked whichever of the two connects first, and what it sends reaches the container.
// Validates: FR-1720, FR-1721
func TestAContainerGetsTheMacsSignIns(t *testing.T) {
	for _, macFirst := range []bool{true, false} {
		e := setup(t, nil)
		e.agent.Features = []string{agentproto.FeatureLogins}
		box := e.machine(e.user, store.KindLinux, agentproto.FeatureLogins)
		var mac, container *testagent.Conn
		if macFirst {
			mac = e.dial()
			nothing(t, mac.Wanted, "question to a Mac with no container")
			container = dialAgent(t, box)
		} else {
			container = dialAgent(t, box)
			mac = e.dial()
		}
		got(t, mac.Wanted, "logins_wanted")
		at := time.Date(2026, 12, 25, 10, 0, 0, 0, time.UTC)
		require.NoError(t, mac.Send(context.Background(), signIns(at)))
		list := got(t, container.Logins, "list")
		assert.True(t, at.Equal(list.At))
		require.Len(t, list.Logins, 1)
		assert.Equal(t, pretendPassword, list.Logins[0].Password)
		// The owner removed them: an empty list goes too.
		require.NoError(t, mac.Send(context.Background(), &agentproto.Logins{At: at.Add(time.Minute), Logins: []agentproto.Login{}}))
		assert.Empty(t, got(t, container.Logins, "empty list").Logins)
	}
}

// Only a browser container of the same account gets them.
// Validates: FR-1722
func TestSignInsReachNoOtherMachine(t *testing.T) {
	e := setup(t, nil)
	e.agent.Features = []string{agentproto.FeatureLogins}
	stranger, err := e.store.CreateUser(context.Background(), "stranger@example.com", time.Now())
	require.NoError(t, err)
	container := dialAgent(t, e.machine(e.user, store.KindLinux, agentproto.FeatureLogins))
	server := dialAgent(t, e.machine(e.user, store.KindLinux))
	// A server that was not paired as a browser says it takes sign-ins: someone got into it.
	liar := e.machine(e.user, store.KindLinux)
	liar.Features = []string{agentproto.FeatureLogins}
	lying := dialAgent(t, liar)
	otherMac := dialAgent(t, e.machine(e.user, store.KindMac, agentproto.FeatureLogins))
	theirs := dialAgent(t, e.machine(stranger, store.KindLinux, agentproto.FeatureLogins))
	mac := e.dial()
	require.NoError(t, mac.Send(context.Background(), signIns(time.Now())))
	got(t, container.Logins, "list")
	for _, c := range []*testagent.Conn{server, lying, otherMac, theirs} {
		nothing(t, c.Logins, "list")
	}
}

// A Mac of a stranger's account isn't asked, and an older app never hears of any of it.
// Validates: FR-1722
func TestOnlyTheAccountsOwnMacIsAsked(t *testing.T) {
	e := setup(t, nil)
	stranger, err := e.store.CreateUser(context.Background(), "stranger@example.com", time.Now())
	require.NoError(t, err)
	theirs := dialAgent(t, e.machine(stranger, store.KindMac, agentproto.FeatureLogins))
	old := e.dial() // announces nothing
	dialAgent(t, e.machine(e.user, store.KindLinux, agentproto.FeatureLogins))
	nothing(t, theirs.Wanted, "question")
	nothing(t, old.Wanted, "question")
}

// Validates: FR-1722
func TestSignInsFromAnythingButSuchAMacAreRefused(t *testing.T) {
	e := setup(t, nil)
	for name, a := range map[string]*testagent.Agent{
		"a container":               e.machine(e.user, store.KindLinux, agentproto.FeatureLogins),
		"a Mac without the feature": e.machine(e.user, store.KindMac),
	} {
		c := dialAgent(t, a)
		require.NoError(t, c.Send(context.Background(), signIns(time.Now())))
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		code, _ := c.Wait(ctx)
		cancel()
		assert.Equal(t, agentproto.CloseProtocolViolation, code, name)
	}
}

// Validates: FR-1723
func TestTheRelayKeepsNoSignIn(t *testing.T) {
	log := &syncBuffer{}
	e := setup(t, func(c *hub.Config) {
		c.Logger = slog.New(slog.NewTextHandler(log, &slog.HandlerOptions{Level: slog.LevelDebug}))
	})
	e.agent.Features = []string{agentproto.FeatureLogins}
	container := dialAgent(t, e.machine(e.user, store.KindLinux, agentproto.FeatureLogins))
	mac := e.dial()
	require.NoError(t, mac.Send(context.Background(), signIns(time.Now())))
	got(t, container.Logins, "list")
	require.Eventually(t, func() bool { return bytes.Contains([]byte(log.String()), []byte("count=1")) }, 3*time.Second, 10*time.Millisecond)
	assert.NotContains(t, log.String(), pretendPassword)
	for _, file := range []string{e.dbPath, e.dbPath + "-wal"} {
		data, err := os.ReadFile(file) //nolint:gosec // the test's own database
		if os.IsNotExist(err) {
			continue
		}
		require.NoError(t, err)
		assert.NotContains(t, string(data), pretendPassword)
	}
}

// An export and a removal right after each other arrive in that order.
// Validates: FR-1721
func TestListsDontOvertakeEachOther(t *testing.T) {
	e := setup(t, nil)
	e.agent.Features = []string{agentproto.FeatureLogins}
	container := dialAgent(t, e.machine(e.user, store.KindLinux, agentproto.FeatureLogins))
	mac := e.dial()
	at := time.Now()
	long := signIns(at)
	for range 500 {
		long.Logins = append(long.Logins, long.Logins[0])
	}
	for range 10 {
		require.NoError(t, mac.Send(context.Background(), long))
		require.NoError(t, mac.Send(context.Background(), &agentproto.Logins{At: at, Logins: []agentproto.Login{}}))
		// The long one may be left out: the empty one took its place.
		if len(got(t, container.Logins, "list").Logins) > 0 {
			assert.Empty(t, got(t, container.Logins, "empty list").Logins)
		}
	}
}

// A list that grows past the protocol's limit when written anew leaves the container connected.
// Validates: FR-1722
func TestATooLongListIsNotSent(t *testing.T) {
	e := setup(t, nil)
	e.agent.Features = []string{agentproto.FeatureLogins}
	container := dialAgent(t, e.machine(e.user, store.KindLinux, agentproto.FeatureLogins))
	mac := e.dial()
	password := strings.Repeat("<", agentproto.MaxFrameBytes/2)
	raw := fmt.Sprintf(`{"type":"logins","at":"2026-12-25T10:00:00Z","logins":[{"title":"","site":"example.com","user":"","password":%q}]}`, password)
	require.NoError(t, mac.SendRaw(context.Background(), websocket.MessageText, []byte(raw)))
	nothing(t, container.Logins, "list")
	require.NoError(t, mac.Send(context.Background(), signIns(time.Now())))
	assert.Len(t, got(t, container.Logins, "list").Logins, 1)
}
