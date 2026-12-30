package shell_test

import (
	"os"
	"regexp"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

var leftOut = regexp.MustCompile(`left out here.* job (j[a-z2-7]+) and offset (\d+)`)

// fixtures/issues/error-at-the-start-of-long-output: the first line is shown, and what is left out can be read.
// Validates: FR-1030, FR-305, FR-305a
func TestTheStartOfALongOutputIsShown(t *testing.T) {
	command, err := os.ReadFile("../../../fixtures/issues/error-at-the-start-of-long-output/command.sh")
	require.NoError(t, err)
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": string(command), "wait": 60})
	assert.Contains(t, out, "ERROR: the settings file has a mistake in line 3\n")
	assert.Contains(t, out, "6000 steps done, 1 error\n")
	assert.NotContains(t, out, "step 3000 of")
	assert.Less(t, len(out), 21_000)

	// Read on from where the start ended: every step is there once, in order.
	at := leftOut.FindStringSubmatch(out)
	require.Len(t, at, 3, out[:min(len(out), 300)])
	start, _, _ := strings.Cut(out, "\n\n(")
	all := start
	next := regexp.MustCompile(`\n\n\(Shortened to fit: read on with offset (\d+)\.\)`)
	unfollowed := regexp.MustCompile(`\n\(What commands leave running may not be stopped.*\)$`) // said where there are no control groups
	for offset := at[2]; offset != ""; {
		n, _ := strconv.Atoi(offset)
		part := e.do(e.check, tools.Args{"job": at[1], "offset": n})
		_, part, _ = strings.Cut(unfollowed.ReplaceAllString(part, ""), "\n\n")
		offset = ""
		if m := next.FindStringSubmatch(part); m != nil {
			offset = m[1]
			part = next.ReplaceAllString(part, "")
		}
		all += part
	}
	lines := strings.Split(strings.TrimSpace(all), "\n")
	require.Len(t, lines, 6002)
	assert.Equal(t, "step 3000 of 6000 went on without its settings", lines[3000])

	some := e.do(e.check, tools.Args{"job": at[1], "offset": 0, "length": 5})
	assert.Contains(t, some, "\n\nERROR\n\n(Shortened to fit: read on with offset 5.)")
	assert.Contains(t, e.do(e.check, tools.Args{"job": at[1], "offset": 900_000}), "past its end")
}

// Of an output too long to keep, the start and the end stay, and what is gone is said.
// Validates: FR-1030, FR-305, FR-305a
func TestAnOutputTooLongToKeepKeepsItsStart(t *testing.T) {
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": "echo FIRST; head -c 3000000 /dev/zero | tr '\\0' a; echo; echo LAST", "wait": 60})
	assert.Contains(t, out, "FIRST\n")
	assert.Contains(t, out, "LAST\n")
	at := leftOut.FindStringSubmatch(out)
	require.Len(t, at, 3)
	part := e.do(e.check, tools.Args{"job": at[1], "offset": 125_000})
	assert.Contains(t, part, "isn't kept")
	assert.Contains(t, part, "aaaa")
}

// Reading an output again leaves what is new for the next check.
// Validates: FR-303, FR-305a
func TestReadingAnOutputAgainLeavesWhatIsNew(t *testing.T) {
	e := setup(t)
	out := e.do(e.run, tools.Args{"command": "echo one; sleep 2; echo two; sleep 60", "wait": 1})
	job := jobRE.FindStringSubmatch(out)
	require.Len(t, job, 2)
	require.Eventually(t, func() bool {
		again := e.do(e.check, tools.Args{"job": job[1], "offset": 0})
		return strings.Contains(again, "one\n") && strings.Contains(again, "two\n")
	}, 10*time.Second, 50*time.Millisecond)
	out = e.do(e.check, tools.Args{"job": job[1], "wait": 1})
	assert.Contains(t, out, "two\n")
	assert.NotContains(t, out, "one\n", "told before")
}
