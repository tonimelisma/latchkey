package mcpserver

import (
	"fmt"
	"math"
	"strconv"
	"strings"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/store"
)

// appendStatusLine adds the state line as the result's last block (FR-065), starting on its own
// line (FR-200): Claude's apps join a result's text blocks with nothing between them, so a
// result not ending in a line break ran straight into it ("live checkMac: online", live check
// 2026-10-25). The line break goes in the added block; the machine's own blocks are never changed.
func appendStatusLine(res *mcp.CallToolResult, line string) {
	if needsLineBreak(res.Content) {
		line = "\n" + line
	}
	res.Content = append(res.Content, &mcp.TextContent{Text: line})
}

// needsLineBreak reports whether text added after these blocks would not start on its own line:
// the last block that shows something is not text, or is text not ending in a line break.
// Empty text blocks show nothing and are skipped; after nothing at all no break is needed.
func needsLineBreak(content []mcp.Content) bool {
	for i := len(content) - 1; i >= 0; i-- {
		text, ok := content[i].(*mcp.TextContent)
		if !ok {
			return true
		}
		if text.Text != "" {
			return !strings.HasSuffix(text.Text, "\n")
		}
	}
	return false
}

// Texts for calls that cannot complete (contracts/mcp-surface.md). Claude relays them to the user.
const (
	neverPairedText = "No machine is connected to this account yet. Open the Latchkey app on your Mac and click Connect, or install Latchkey on a Linux server."
)

func revokedText(name string) string {
	return name + " was disconnected from this account while the request was running."
}

func disconnectedText(name string) string {
	return name + " lost its connection while the request was running."
}

func unreadableText(name string) string {
	return name + " sent a result the relay couldn't read."
}

func timeoutText(name string, d time.Duration) string {
	s := strconv.FormatFloat(d.Seconds(), 'f', -1, 64)
	unit := "seconds"
	if d == time.Second {
		unit = "second"
	}
	return fmt.Sprintf("%s didn't answer within %s %s. It may be busy or losing its connection.", name, s, unit)
}

// kindWord is how a machine's kind reads in a sentence.
func kindWord(kind string) string {
	if kind == store.KindLinux {
		return "Linux"
	}
	return "Mac"
}

// offlineText explains why a machine can't run a tool right now (FR-010, spec 010 FR-1008).
func offlineText(m machine, now time.Time) string {
	head := m.Device.Name + " is offline."
	if m.LastSeen.IsZero() {
		return head + " It hasn't connected to Latchkey yet."
	}
	var tz *string
	if m.State != nil {
		tz = m.State.TimeZone
	}
	at := when(m.LastSeen, tz, now)
	if m.OfflineReason == agentproto.ReasonUpdating {
		return fmt.Sprintf("%s Latchkey restarted on it for an update %s and isn't back yet. It reconnects by itself.", head, at)
	}
	if m.Device.Kind == store.KindLinux {
		switch m.OfflineReason {
		case agentproto.ReasonSystemShutdown:
			return fmt.Sprintf("%s It shut down %s.", head, at)
		case agentproto.ReasonUserQuit:
			return fmt.Sprintf("%s Latchkey was stopped on it %s.", head, at)
		}
		return fmt.Sprintf("%s It was last seen %s.%s", head, at, noReasonLinux)
	}
	switch {
	case m.OfflineReason == agentproto.ReasonLowBattery && m.State != nil:
		return fmt.Sprintf("%s It went to sleep for low battery at %d%%, %s.", head, m.State.BatteryPercent, at)
	case m.OfflineReason == agentproto.ReasonTooHot:
		return fmt.Sprintf("%s It went to sleep because it was too hot, %s.", head, at)
	case m.OfflineReason == agentproto.ReasonSystemSleep:
		return fmt.Sprintf("%s It went to sleep %s.", head, at)
	case m.OfflineReason == agentproto.ReasonSystemShutdown:
		return fmt.Sprintf("%s It shut down %s.", head, at)
	case m.OfflineReason == agentproto.ReasonUserQuit:
		return fmt.Sprintf("%s The Latchkey app was quit %s.", head, at)
	}
	if m.State == nil || noBattery(m.State) { // FR-065a: no made-up percent
		return fmt.Sprintf("%s It was last seen %s.%s", head, at, noReasonMac)
	}
	text := fmt.Sprintf("%s It was last seen %s with %d%% battery", head, at, m.State.BatteryPercent)
	if p := powerPhrase(m.State); p != "" {
		text += ", " + p
	}
	return text + "." + noReasonMac
}

// A machine whose connection ended without a goodbye gave no reason, and Claude hears that it
// comes back by itself, with how often it tries: "last seen just now" alone read as a machine that
// was off, and Claude gave up while the Mac was reconnecting (problem report, 2026-12-02). The
// intervals are the apps' own: each waits at most 10 s between attempts (FR-004a), and an attempt
// that gets no answer ends after 10 s on a Mac (RelayConnection.handshake) and after at most 35 s
// on Linux (agent.session).
const (
	noReasonMac   = " It didn't give a reason (going to sleep, shutting down or quitting Latchkey). While it's on and has a network, it reconnects by itself, trying at least every 20 seconds."
	noReasonLinux = " It didn't give a reason (shutting down or Latchkey being stopped). While it's on and has a network, it reconnects by itself, trying at least every 45 seconds."
)

// noBattery is true when the Mac said it has no battery (FR-065a).
func noBattery(s *agentproto.State) bool { return s.HasBattery != nil && !*s.HasBattery }

func powerPhrase(s *agentproto.State) string {
	switch {
	case s.Charging:
		return "charging"
	case s.PowerSource == agentproto.PowerBattery:
		return "on battery power"
	case s.PowerSource == agentproto.PowerAC:
		return "plugged in"
	case s.PowerSource == agentproto.PowerUPS:
		return "on UPS power"
	}
	return ""
}

// statusLine is the answering machine's state, appended to every machine tool result so Claude
// knows its condition as a byproduct of real work (spec 001 FR-065, spec 010 FR-1009).
func statusLine(name, kind string, s *agentproto.State) string {
	head := fmt.Sprintf("%s (%s): online", name, kindWord(kind))
	if s == nil {
		return head
	}
	if kind == store.KindLinux {
		if s.UptimeS != nil {
			head += " · up " + uptime(time.Duration(*s.UptimeS)*time.Second)
		}
		return head + healthPhrase(s.Health)
	}
	var line string
	if noBattery(s) { // FR-065a: a desktop or a virtual Mac, never a made-up 100%
		line = head + " · no battery"
	} else {
		line = fmt.Sprintf("%s · %d%% battery", head, s.BatteryPercent)
		if p := powerPhrase(s); p != "" {
			line += ", " + p
		}
	}
	line += " · " + keepAwakePhrase(s.KeepAwake)
	if s.ScreenLocked != nil { // FR-671
		if *s.ScreenLocked {
			line += " · locked"
		} else {
			line += " · unlocked"
		}
	}
	// FR-673: with the lid closed the owner's Safari may not answer (2026-11-29), so Claude hears it.
	if s.LidClosed != nil && *s.LidClosed {
		line += " · lid closed"
	}
	if s.PowerSource == agentproto.PowerBattery && !s.Charging && s.BatteryPercent <= lowBatteryWarning {
		line += " · battery low: the Mac goes to sleep at 15%"
	}
	if s.ThermalState == "serious" || s.ThermalState == "critical" {
		line += " · the Mac is too hot and may go to sleep"
	}
	return line + healthPhrase(s.Health)
}

// healthPhrase is a machine's room and load (FR-065b): numbers only, the AI judges them.
func healthPhrase(h *agentproto.Health) string {
	if h == nil {
		return ""
	}
	var disks []string
	for _, d := range h.Disks {
		if d.TotalBytes <= 0 {
			continue
		}
		room := fmt.Sprintf("%s free of %s", amount(d.FreeBytes, 1000), amount(d.TotalBytes, 1000))
		if len(h.Disks) > 1 {
			room = d.Path + " " + room
		}
		disks = append(disks, room)
	}
	out := ""
	if len(disks) > 0 {
		out += " · disk " + strings.Join(disks, ", ")
	}
	if h.MemoryTotalBytes > 0 {
		out += fmt.Sprintf(" · memory %s free of %s", amount(h.MemoryFreeBytes, 1024), amount(h.MemoryTotalBytes, 1024))
	}
	if h.Load != nil && h.CPUs > 0 {
		out += fmt.Sprintf(" · load %.1f on %s", *h.Load, plural(h.CPUs, "CPU"))
	}
	return out
}

// amount writes bytes as "3.4 GB" or "120 GB": unit is 1000 for a disk and 1024 for memory, as
// computers are sold.
func amount(bytes int64, unit float64) string {
	v := max(0, float64(bytes)) / (unit * unit)
	name := "MB"
	for _, next := range []string{"GB", "TB"} {
		if v < unit*0.9995 {
			break
		}
		v, name = v/unit, next
	}
	if v < 9.95 && name != "MB" {
		return strings.TrimSuffix(fmt.Sprintf("%.1f", v), ".0") + " " + name
	}
	return fmt.Sprintf("%.0f %s", v, name)
}

// othersLine names the account's other machines, so any answer tells Claude what else it can
// reach (decided 2026-10-31); "" when there are none.
func othersLine(ms []machine, except string, now time.Time) string {
	var parts []string
	for _, m := range ms {
		if m.Device.ID != except {
			parts = append(parts, fmt.Sprintf("%s (%s, %s)", m.Device.Name, kindWord(m.Device.Kind), onlineWord(m, now)))
		}
	}
	if len(parts) == 0 {
		return ""
	}
	return "Other machines: " + strings.Join(parts, ", ")
}

// onlineWord is "online", or how long ago an offline machine was last seen.
func onlineWord(m machine, now time.Time) string {
	switch {
	case m.Online:
		return "online"
	case m.LastSeen.IsZero():
		return "offline, never connected"
	}
	return "offline, last seen " + ago(now.Sub(m.LastSeen))
}

// uptime reads "12 days", "5 hours", or "20 minutes".
func uptime(d time.Duration) string {
	switch {
	case d >= 48*time.Hour:
		return plural(int(d/(24*time.Hour)), "day")
	case d >= 2*time.Hour:
		return plural(int(d/time.Hour), "hour")
	}
	return plural(int(d/time.Minute), "minute")
}

// lowBatteryWarning is 10 points above the Mac's 15% sleep threshold (spec 001 FR-032).
const lowBatteryWarning = 25

func keepAwakePhrase(k string) string {
	switch k {
	case agentproto.KeepAwakeOn:
		return "keep-awake on"
	case agentproto.KeepAwakeOffLowBattery:
		return "keep-awake off (battery low)"
	case agentproto.KeepAwakeOffTooHot:
		return "keep-awake off (too hot)"
	case agentproto.KeepAwakeOffHelperUnusable:
		return "keep-awake off (not approved in System Settings)"
	}
	return "keep-awake off"
}

// when renders a past time in the machine's time zone, with a relative time: "at 2:02 PM (3
// hours ago)", "at 3:02 PM on Oct 17 (2 days ago)". Unknown time zones fall back to labeled UTC
// (FR-037).
func when(t time.Time, tz *string, now time.Time) string {
	loc, label := time.UTC, " UTC"
	if tz != nil && *tz != "" {
		if l, err := time.LoadLocation(*tz); err == nil {
			loc, label = l, ""
		}
	}
	local, localNow := t.In(loc), now.In(loc)
	out := "at " + local.Format("3:04 PM") + label
	switch {
	case local.Year() != localNow.Year():
		out += " on " + local.Format("Jan 2, 2006")
	case local.YearDay() != localNow.YearDay():
		out += " on " + local.Format("Jan 2")
	}
	return out + " (" + ago(now.Sub(t)) + ")"
}

func ago(d time.Duration) string {
	switch {
	case d < time.Minute:
		return "just now"
	case d < time.Hour:
		return plural(int(d/time.Minute), "minute") + " ago"
	case d < 24*time.Hour:
		return plural(int(d/time.Hour), "hour") + " ago"
	}
	return plural(int(math.Floor(d.Hours()/24)), "day") + " ago"
}

func plural(n int, unit string) string {
	if n == 1 {
		return "1 " + unit
	}
	return strconv.Itoa(n) + " " + unit + "s"
}
