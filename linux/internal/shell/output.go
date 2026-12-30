package shell

import (
	"fmt"
	"regexp"
	"strings"
	"sync"
	"unicode/utf8"
)

// maxKept is how much of a job's output is kept in memory, keptStart of it from the output's start and the rest
// from its end; maxShown how many characters of it an answer shows, half from each end (FR-305).
const (
	maxKept   = 512 << 10
	keptStart = 128 << 10
	maxShown  = 20_000
)

// sudoPrompt is what sudo writes when it waits for a password at the terminal (a sudo the wrapper
// didn't catch, such as /usr/bin/sudo by its full path).
var sudoPrompt = regexp.MustCompile(`\[sudo\] password for [^:\n]*:`)

// sudoRefused is what sudo -n writes when a password would be needed.
const sudoRefused = "sudo: a password is required"

// SudoHint is told to Claude whenever sudo would need a password (FR-1031).
const SudoHint = "sudo needs a password on this server, and Latchkey never types one. The server's owner can allow passwordless sudo " +
	"(NOPASSWD in /etc/sudoers.d) for the commands you should run."

// buffer is a job's output: what the terminal printed, its first keptStart bytes and the newest after them.
type buffer struct {
	mu      sync.Mutex
	data    []byte
	dropped int // bytes dropped after the first keptStart
	checked int // absolute offset Claude has seen up to
	prompt  bool
	refused bool
	notify  func() // called when sudo's prompt appears
}

func (b *buffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	b.data = append(b.data, p...)
	if over := len(b.data) - maxKept; over > 0 {
		b.data = append(b.data[:keptStart], b.data[keptStart+over:]...)
		b.dropped += over
	}
	tail := string(b.data[max(0, len(b.data)-len(p)-64):])
	newPrompt := !b.prompt && sudoPrompt.MatchString(tail)
	b.prompt = b.prompt || newPrompt
	b.refused = b.refused || strings.Contains(tail, sudoRefused)
	notify := b.notify
	b.mu.Unlock()
	if newPrompt && notify != nil {
		notify()
	}
	return len(p), nil
}

// since returns the output after the absolute offset from, cleaned for reading, with a note where some of it isn't kept.
// b.mu is held.
func (b *buffer) since(from int) string {
	switch {
	case b.dropped == 0:
		return clean(string(b.data[from:]))
	case from >= keptStart+b.dropped:
		return clean(string(b.data[from-b.dropped:]))
	}
	gap := fmt.Sprintf("\n(%d KB of the output that came here isn't kept.)\n", (b.dropped+1023)>>10)
	return clean(string(b.data[min(from, keptStart):keptStart])) + gap + clean(string(b.data[keptStart:]))
}

// all is everything that is kept; reading it marks nothing seen.
func (b *buffer) all() string {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.since(0)
}

// unseen returns what Claude hasn't seen yet and marks it seen, and how many characters of all() came before it.
func (b *buffer) unseen() (text string, before int) {
	b.mu.Lock()
	defer b.mu.Unlock()
	text = b.since(b.checked)
	if b.checked > 0 {
		before = max(0, utf8.RuneCountInString(b.since(0))-utf8.RuneCountInString(text))
	}
	b.checked = b.dropped + len(b.data)
	return text, before
}

// tellAgain has the next answer show all that is kept.
func (b *buffer) tellAgain() {
	b.mu.Lock()
	b.checked = 0
	b.mu.Unlock()
}

func (b *buffer) sudo() (prompt, refused bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.prompt, b.refused
}

var (
	// Terminal control sequences: CSI (colours, cursor), OSC (titles, ended by BEL or ST), and
	// two-byte escapes.
	escapes = regexp.MustCompile(`\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[@-Z\\-_]`)
	// Other control characters except tab and line breaks.
	controls = regexp.MustCompile(`[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]`)
)

// clean removes terminal control codes (FR-304) and keeps, of a line rewritten with carriage
// returns (a progress bar), what it ended as.
func clean(s string) string {
	s = escapes.ReplaceAllString(s, "")
	s = strings.ReplaceAll(s, "\r\n", "\n")
	lines := strings.Split(s, "\n")
	for i, line := range lines {
		if j := strings.LastIndex(strings.TrimRight(line, "\r"), "\r"); j >= 0 {
			line = line[j+1:]
		}
		lines[i] = strings.TrimRight(line, "\r")
	}
	return controls.ReplaceAllString(strings.Join(lines, "\n"), "")
}

// ends keeps the start and the end of a text longer than maxShown characters, and says how many are left out between them
// and how to read them (FR-305, FR-305a). before is how many characters of the job's output came before the text.
func ends(text, job string, before int) string {
	r := []rune(text)
	cut := len(r) - maxShown
	if cut <= 0 {
		return text
	}
	return fmt.Sprintf("%s\n\n(%d characters are left out here. To read them: shell_check with job %s and offset %d.)\n\n%s",
		string(r[:maxShown/2]), cut, job, before+maxShown/2, string(r[maxShown/2+cut:]))
}
