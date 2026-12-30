package mcpserver

import (
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// now is 5:02 PM in Los Angeles on 2026-10-19.
var now = time.Date(2026, 10, 20, 0, 2, 0, 0, time.UTC)

func lastState(percent int, power string) *agentproto.State {
	return &agentproto.State{
		BatteryPercent: percent, PowerSource: power, ThermalState: "nominal",
		TimeZone: ptr("America/Los_Angeles"), KeepAwake: agentproto.KeepAwakeOn,
	}
}

func mac(name string) store.Device {
	return store.Device{ID: "dev_" + name, Name: name, Kind: store.KindMac}
}

func linux(name string) store.Device {
	return store.Device{ID: "dev_" + name, Name: name, Kind: store.KindLinux}
}

// Validates: FR-010, FR-065a, FR-1008
func TestOfflineText(t *testing.T) {
	threeHoursAgo := now.Add(-3 * time.Hour)
	m := mac("Sam's MacBook Pro")
	tests := []struct {
		name string
		m    machine
		want string
	}{
		{
			"paired, never connected",
			machine{Device: m},
			"Sam's MacBook Pro is offline. It hasn't connected to Latchkey yet.",
		},
		{
			"low battery",
			machine{Device: m, LastSeen: threeHoursAgo, OfflineReason: agentproto.ReasonLowBattery, State: lastState(14, "battery")},
			"Sam's MacBook Pro is offline. It went to sleep for low battery at 14%, at 2:02 PM (3 hours ago).",
		},
		{
			"too hot",
			machine{Device: m, LastSeen: threeHoursAgo, OfflineReason: agentproto.ReasonTooHot, State: lastState(60, "ac")},
			"Sam's MacBook Pro is offline. It went to sleep because it was too hot, at 2:02 PM (3 hours ago).",
		},
		{
			"system sleep",
			machine{Device: m, LastSeen: threeHoursAgo, OfflineReason: agentproto.ReasonSystemSleep, State: lastState(60, "ac")},
			"Sam's MacBook Pro is offline. It went to sleep at 2:02 PM (3 hours ago).",
		},
		{
			"shutdown",
			machine{Device: m, LastSeen: threeHoursAgo, OfflineReason: agentproto.ReasonSystemShutdown, State: lastState(60, "ac")},
			"Sam's MacBook Pro is offline. It shut down at 2:02 PM (3 hours ago).",
		},
		{
			"app quit",
			machine{Device: m, LastSeen: threeHoursAgo, OfflineReason: agentproto.ReasonUserQuit, State: lastState(60, "ac")},
			"Sam's MacBook Pro is offline. The Latchkey app was quit at 2:02 PM (3 hours ago).",
		},
		{
			"reason unknown, battery",
			machine{Device: m, LastSeen: threeHoursAgo, State: lastState(62, "battery")},
			"Sam's MacBook Pro is offline. It was last seen at 2:02 PM (3 hours ago) with 62% battery, on battery power. It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds.",
		},
		{
			"reason unknown, plugged in",
			machine{Device: m, LastSeen: threeHoursAgo, State: lastState(100, "ac")},
			"Sam's MacBook Pro is offline. It was last seen at 2:02 PM (3 hours ago) with 100% battery, plugged in. It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds.",
		},
		{
			"reason unknown, power unknown",
			machine{Device: m, LastSeen: threeHoursAgo, State: lastState(50, "unknown")},
			"Sam's MacBook Pro is offline. It was last seen at 2:02 PM (3 hours ago) with 50% battery. It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds.",
		},
		{
			// FR-065a (regression): a Mac without a battery was "100% battery".
			"reason unknown, no battery",
			machine{Device: m, LastSeen: threeHoursAgo, State: withoutBattery(lastState(100, "ac"))},
			"Sam's MacBook Pro is offline. It was last seen at 2:02 PM (3 hours ago). It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds.",
		},
		{
			"unrecognized reason",
			machine{Device: m, LastSeen: threeHoursAgo, OfflineReason: "future_reason", State: lastState(62, "ups")},
			"Sam's MacBook Pro is offline. It was last seen at 2:02 PM (3 hours ago) with 62% battery, on UPS power. It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds.",
		},
		{
			// A problem report (2026-12-02): "last seen just now" read as a Mac that was off, so
			// Claude stopped and told the owner so, while the Mac was reconnecting by itself.
			"connection dropped just now",
			machine{Device: m, LastSeen: now.Add(-5 * time.Second), State: lastState(80, "ac")},
			"Sam's MacBook Pro is offline. It was last seen at 5:01 PM (just now) with 80% battery, plugged in. It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds.",
		},
		{
			"no state",
			machine{Device: m, LastSeen: threeHoursAgo},
			"Sam's MacBook Pro is offline. It was last seen at 9:02 PM UTC on Oct 19 (3 hours ago). It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds.",
		},
		{
			"Linux server shut down",
			machine{Device: linux("homeserver"), LastSeen: threeHoursAgo, OfflineReason: agentproto.ReasonSystemShutdown, State: &agentproto.State{TimeZone: ptr("America/Los_Angeles")}},
			"homeserver is offline. It shut down at 2:02 PM (3 hours ago).",
		},
		{
			"Linux service stopped",
			machine{Device: linux("homeserver"), LastSeen: threeHoursAgo, OfflineReason: agentproto.ReasonUserQuit},
			"homeserver is offline. Latchkey was stopped on it at 9:02 PM UTC on Oct 19 (3 hours ago).",
		},
		{
			"restarted for an update and not back",
			machine{Device: linux("homeserver"), LastSeen: threeHoursAgo, OfflineReason: agentproto.ReasonUpdating},
			"homeserver is offline. Latchkey restarted on it for an update at 9:02 PM UTC on Oct 19 (3 hours ago) and isn't back yet. It reconnects by itself.",
		},
		{
			"Linux server gone silent: no battery talk",
			machine{Device: linux("homeserver"), LastSeen: threeHoursAgo, State: lastState(0, "unknown")},
			"homeserver is offline. It was last seen at 2:02 PM (3 hours ago). It didn't give a reason (shutting down or Latchkey being stopped). While it's on and has a network, it reconnects by itself, trying at least every 45 seconds.",
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			assert.Equal(t, tt.want, offlineText(tt.m, now))
		})
	}
	assert.Equal(t, "No machine is connected to this account yet. Open the Latchkey app on your Mac and click Connect, or install Latchkey on a Linux server.", neverPairedText)
}

// Validates: FR-037
func TestWhen(t *testing.T) {
	la := ptr("America/Los_Angeles")
	tests := []struct {
		name string
		at   time.Time
		tz   *string
		want string
	}{
		{"just now", now.Add(-20 * time.Second), la, "at 5:01 PM (just now)"},
		{"one minute", now.Add(-time.Minute), la, "at 5:01 PM (1 minute ago)"},
		{"minutes", now.Add(-42 * time.Minute), la, "at 4:20 PM (42 minutes ago)"},
		{"one hour", now.Add(-time.Hour), la, "at 4:02 PM (1 hour ago)"},
		{"yesterday", now.Add(-20 * time.Hour), la, "at 9:02 PM on Oct 18 (20 hours ago)"},
		{"days", now.Add(-50 * time.Hour), la, "at 3:02 PM on Oct 17 (2 days ago)"},
		{"one day", now.Add(-25 * time.Hour), la, "at 4:02 PM on Oct 18 (1 day ago)"},
		{"last year", time.Date(2025, 12, 31, 20, 0, 0, 0, time.UTC), la, "at 12:00 PM on Dec 31, 2025 (292 days ago)"},
		{"no time zone", now.Add(-3 * time.Hour), nil, "at 9:02 PM UTC on Oct 19 (3 hours ago)"},
		{"bad time zone", now.Add(-3 * time.Hour), ptr("Mars/Olympus"), "at 9:02 PM UTC on Oct 19 (3 hours ago)"},
		{"clock skew", now.Add(time.Minute), la, "at 5:03 PM (just now)"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			assert.Equal(t, tt.want, when(tt.at, tt.tz, now))
		})
	}
}

func TestCallFailureTexts(t *testing.T) {
	assert.Equal(t, "homeserver didn't answer within 5 seconds. It may be busy or losing its connection.", timeoutText("homeserver", 5*time.Second))
	assert.Equal(t, "Old Mac didn't answer within 1 second. It may be busy or losing its connection.", timeoutText("Old Mac", time.Second))
	assert.Equal(t, "Old Mac didn't answer within 1.5 seconds. It may be busy or losing its connection.", timeoutText("Old Mac", 1500*time.Millisecond))
	assert.Equal(t, "Old Mac was disconnected from this account while the request was running.", revokedText("Old Mac"))
	assert.Equal(t, "Old Mac lost its connection while the request was running.", disconnectedText("Old Mac"))
	assert.Equal(t, "Old Mac sent a result the relay couldn't read.", unreadableText("Old Mac"))
}

// Validates: FR-065a, FR-671
func TestStatusLine(t *testing.T) {
	const n = "Sam's MacBook Pro"
	s := lastState(64, "battery")
	assert.Equal(t, n+" (Mac): online · 64% battery, on battery power · keep-awake on", statusLine(n, store.KindMac, s))

	s = lastState(82, "ac")
	s.Charging = true
	assert.Equal(t, n+" (Mac): online · 82% battery, charging · keep-awake on", statusLine(n, store.KindMac, s))

	s = lastState(22, "battery")
	assert.Equal(t, n+" (Mac): online · 22% battery, on battery power · keep-awake on · battery low: the Mac goes to sleep at 15%", statusLine(n, store.KindMac, s))

	s = lastState(70, "ac")
	s.ThermalState = "serious"
	s.KeepAwake = agentproto.KeepAwakeOffTooHot
	assert.Equal(t, n+" (Mac): online · 70% battery, plugged in · keep-awake off (too hot) · the Mac is too hot and may go to sleep", statusLine(n, store.KindMac, s))

	s = lastState(90, "ac")
	s.KeepAwake = agentproto.KeepAwakeOffHelperUnusable
	assert.Equal(t, n+" (Mac): online · 90% battery, plugged in · keep-awake off (not approved in System Settings)", statusLine(n, store.KindMac, s))

	assert.Equal(t, n+" (Mac): online", statusLine(n, store.KindMac, nil))
	// FR-065a: a Mac without a battery (a desktop or a virtual Mac) says so, never a made-up 100%.
	s = withoutBattery(&agentproto.State{BatteryPercent: 100, PowerSource: "ac", KeepAwake: "on"})
	assert.Equal(t, n+" (Mac): online · no battery · keep-awake on", statusLine(n, store.KindMac, s))

	// FR-671: locked or unlocked, when the Mac says which.
	s = lastState(64, "battery")
	locked := true
	s.ScreenLocked = &locked
	assert.Equal(t, n+" (Mac): online · 64% battery, on battery power · keep-awake on · locked", statusLine(n, store.KindMac, s))
	locked = false
	assert.Equal(t, n+" (Mac): online · 64% battery, on battery power · keep-awake on · unlocked", statusLine(n, store.KindMac, s))

	// FR-673: a closed lid, said when the Mac says so; an open lid or a Mac without one says nothing.
	closed := true
	s.LidClosed = &closed
	assert.Equal(t, n+" (Mac): online · 64% battery, on battery power · keep-awake on · unlocked · lid closed", statusLine(n, store.KindMac, s))
	closed = false
	assert.Equal(t, n+" (Mac): online · 64% battery, on battery power · keep-awake on · unlocked", statusLine(n, store.KindMac, s))
	s.LidClosed = nil

	// A Linux server: its uptime, never battery or keep-awake (spec 010).
	up := int64(12*24*3600 + 3600)
	assert.Equal(t, "homeserver (Linux): online · up 12 days", statusLine("homeserver", store.KindLinux, &agentproto.State{UptimeS: &up}))
	up = 5 * 3600
	assert.Equal(t, "homeserver (Linux): online · up 5 hours", statusLine("homeserver", store.KindLinux, &agentproto.State{UptimeS: &up}))
	up = 20 * 60
	assert.Equal(t, "homeserver (Linux): online · up 20 minutes", statusLine("homeserver", store.KindLinux, &agentproto.State{UptimeS: &up}))
	assert.Equal(t, "homeserver (Linux): online", statusLine("homeserver", store.KindLinux, &agentproto.State{}))
}

// Validates: FR-065b
func TestHealthInTheStateLine(t *testing.T) {
	load := 0.42
	h := &agentproto.Health{
		Disks:           []agentproto.Disk{{Path: "/", FreeBytes: 12_300_000_000, TotalBytes: 100_000_000_000}},
		MemoryFreeBytes: 1_288_490_189, MemoryTotalBytes: 8 << 30, Load: &load, CPUs: 4,
	}
	up := int64(5 * 3600)
	want := " · disk 12 GB free of 100 GB · memory 1.2 GB free of 8 GB · load 0.4 on 4 CPUs"
	assert.Equal(t, "homeserver (Linux): online · up 5 hours"+want, statusLine("homeserver", store.KindLinux, &agentproto.State{UptimeS: &up, Health: h}))
	s := lastState(64, "battery")
	s.Health = h
	assert.Equal(t, "Air (Mac): online · 64% battery, on battery power · keep-awake on"+want, statusLine("Air", store.KindMac, s))

	// Several file systems are named; a full one shows as it is.
	h = &agentproto.Health{Disks: []agentproto.Disk{
		{Path: "/", FreeBytes: 40_000_000, TotalBytes: 20_000_000_000}, {Path: "/var", FreeBytes: 0, TotalBytes: 2_000_000_000_000},
	}}
	assert.Equal(t, " · disk / 40 MB free of 20 GB, /var 0 MB free of 2 TB", healthPhrase(h))
	assert.Empty(t, healthPhrase(&agentproto.Health{}), "what isn't known isn't said")
	assert.Equal(t, "1 GB", amount(999_900_000, 1000))
}

func TestOthersLine(t *testing.T) {
	ms := []machine{
		{Device: mac("Sam's MacBook Pro"), Online: true},
		{Device: linux("homeserver"), LastSeen: now.Add(-3 * time.Hour)},
		{Device: mac("Old Mac")},
	}
	assert.Equal(t, "Other machines: homeserver (Linux, offline, last seen 3 hours ago), Old Mac (Mac, offline, never connected)",
		othersLine(ms, "dev_Sam's MacBook Pro", now))
	assert.Empty(t, othersLine(ms[:1], "dev_Sam's MacBook Pro", now), "one machine: no line")
}

// FR-200: whatever a result ends with, the state line starts on its own line, the result's own
// blocks are untouched, and no blank line is added where the text already ends with a line break.
//
// Validates: FR-200
func TestStatusLineStartsOnItsOwnLine(t *testing.T) {
	const line = "Mac: online"
	text := func(s string) mcp.Content { return &mcp.TextContent{Text: s} }
	image := &mcp.ImageContent{MIMEType: "image/png", Data: []byte{1}}
	for name, tc := range map[string]struct {
		content []mcp.Content
		isError bool
		want    string // everything Claude reads: the text blocks joined with nothing between them
	}{
		"text without a line break":       {content: []mcp.Content{text("live check")}, want: "live check\nMac: online"},
		"text ending with a line break":   {content: []mcp.Content{text("done\n")}, want: "done\nMac: online"},
		"text ending with a blank line":   {content: []mcp.Content{text("done\n\n")}, want: "done\n\nMac: online"},
		"text ending with CR LF":          {content: []mcp.Content{text("done\r\n")}, want: "done\r\nMac: online"},
		"empty text":                      {content: []mcp.Content{text("")}, want: "Mac: online"},
		"no blocks":                       {content: nil, want: "Mac: online"},
		"text then empty text":            {content: []mcp.Content{text("abc"), text("")}, want: "abc\nMac: online"},
		"line break then empty text":      {content: []mcp.Content{text("abc\n"), text("")}, want: "abc\nMac: online"},
		"several text blocks":             {content: []mcp.Content{text("a\n"), text("b")}, want: "a\nb\nMac: online"},
		"an image last":                   {content: []mcp.Content{text("shot\n"), image}, want: "shot\n\nMac: online"},
		"only an image":                   {content: []mcp.Content{image}, want: "\nMac: online"},
		"image then text":                 {content: []mcp.Content{image, text("caption")}, want: "caption\nMac: online"},
		"an error result":                 {content: []mcp.Content{text("It can be put back from there.")}, isError: true, want: "It can be put back from there.\nMac: online"},
		"an error ending with line break": {content: []mcp.Content{text("No such file.\n")}, isError: true, want: "No such file.\nMac: online"},
	} {
		t.Run(name, func(t *testing.T) {
			before := make([]string, len(tc.content))
			for i, c := range tc.content {
				if tx, ok := c.(*mcp.TextContent); ok {
					before[i] = tx.Text
				}
			}
			res := &mcp.CallToolResult{Content: tc.content, IsError: tc.isError}
			appendStatusLine(res, line)

			require.Len(t, res.Content, len(tc.content)+1, "one block added, none removed")
			joined := ""
			for i, c := range res.Content {
				tx, ok := c.(*mcp.TextContent)
				if !ok {
					assert.Same(t, tc.content[i], c, "other blocks are passed through")
					continue
				}
				if i < len(tc.content) {
					assert.Equal(t, before[i], tx.Text, "the result's own text is unchanged")
				}
				joined += tx.Text
			}
			assert.Equal(t, tc.want, joined)
			assert.Equal(t, tc.isError, res.IsError)
			last, ok := res.Content[len(res.Content)-1].(*mcp.TextContent)
			require.True(t, ok)
			assert.Equal(t, line, strings.TrimLeft(last.Text, "\n"), "the last block is the state line")
		})
	}
}

// withoutBattery marks a state as a Mac's that has no battery (FR-065a).
func withoutBattery(s *agentproto.State) *agentproto.State {
	no := false
	s.HasBattery = &no
	return s
}
