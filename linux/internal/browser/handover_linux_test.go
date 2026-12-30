package browser

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/handover"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// The versions of an update, played by this test program: each replaces itself with the next.
const (
	playFolder = "LATCHKEY_TEST_PLAY"
	playSite   = "LATCHKEY_TEST_SITE"
	playStep   = "LATCHKEY_TEST_STEP"
	playPage   = "LATCHKEY_TEST_PAGE"
)

func TestMain(m *testing.M) {
	if folder := os.Getenv(playFolder); folder != "" {
		os.Exit(play(folder))
	}
	os.Exit(m.Run())
}

func play(folder string) int {
	say := func(name, text string) { _ = os.WriteFile(filepath.Join(folder, name), []byte(text), 0o600) }
	b := New(Options{
		Exec: os.Getenv("LATCHKEY_TEST_CHROME"), Profile: filepath.Join(folder, "profile"), Flags: software(),
		Logger: slog.New(slog.NewTextHandler(os.Stderr, nil)),
	})
	defer b.Close()
	do := func(name string, args tools.Args) string {
		for _, tool := range b.Tools() {
			if tool.Def.Name == name {
				var said strings.Builder
				for _, c := range tool.Run(context.Background(), args).Content {
					text, _ := c["text"].(string)
					said.WriteString(text)
				}
				return said.String()
			}
		}
		return "no such tool"
	}
	handed, err := handover.Taken()
	if err != nil {
		say("error", err.Error())
		return 1
	}
	step, page := os.Getenv(playStep), os.Getenv(playPage)
	if handed == nil {
		out := do("browser_look", tools.Args{"url": os.Getenv(playSite)})
		say("first", out)
		page = regexp.MustCompile(`\bp[a-z2-9]{3}\b`).FindString(out)
		say("window", do("browser_act", tools.Args{"action": "click", "page": page, "ref": regexp.MustCompile(`(e\d+)[^\n]*More`).FindStringSubmatch(out)[1]}))
		b.hidden.add("hunter2hunter2", 0)
		step = "1"
	} else {
		if err := b.Resume(handed.Browser); err != nil {
			say("error", err.Error())
			return 1
		}
		say("old ref"+step, do("browser_act", tools.Args{"action": "click", "page": page, "ref": "e1"}))
		say("script"+step, do("browser_act", tools.Args{"action": "script", "page": page, "code": "document.title = 'hunter2hunter2'; [ticks > 5, kept, navigator.webdriver].join()"}))
		say("look"+step, do("browser_look", tools.Args{"page": page}))
		b.mu.Lock()
		for name := range b.pages {
			if name != page {
				page = name
				break
			}
		}
		b.mu.Unlock()
		say("window"+step, do("browser_look", tools.Args{"page": page}))
		page = os.Getenv(playPage)
		if step == "2" {
			say("new"+step, do("browser_look", tools.Args{"url": os.Getenv(playSite) + "/other"}))
			b.Close()
			say("ended", fmt.Sprint(syscall.Kill(b.pid, 0)))
			return 0
		}
		step = "2"
	}
	if b.Unsettled() {
		say("error", "something goes on in the pages")
		return 1
	}
	state, keep, err := b.HandOver()
	if err != nil {
		say("error", err.Error())
		return 1
	}
	_, _ = os.Setenv(playStep, step), os.Setenv(playPage, page)
	say("error", handover.To(os.Args[0], handover.State{From: "0.1.0", Browser: state}, keep).Error())
	return 1
}

// An update closed every page, with what had been filled in and what the site knew only in the page.
//
// Validates: FR-1084
func TestAnUpdateLeavesPagesOpen(t *testing.T) {
	t.Parallel()
	folder := t.TempDir()
	s := site(t, map[string]string{
		"/":       `<title>Form</title><button onclick="kept += '!'">Press</button><a href="/window" target="_blank">More</a><script>var ticks = 0, kept = 'here' + Math.random(); setInterval(() => ticks++, 20)</script>`,
		"/window": `<title>The window</title>opened`,
		"/other":  `<title>Other</title>another`,
	})
	cmd := exec.CommandContext(t.Context(), os.Args[0])
	cmd.Env = append(os.Environ(), playFolder+"="+folder, playSite+"="+s.URL, "LATCHKEY_TEST_CHROME="+chrome(t))
	out, err := cmd.CombinedOutput()
	read := func(name string) string {
		data, _ := os.ReadFile(filepath.Join(folder, name))
		return string(data)
	}
	require.NoError(t, err, "%s\n%s", read("error"), out)
	kept := regexp.MustCompile(`true,(here[0-9.]+)(!*),false`)
	for _, step := range []string{"1", "2"} {
		require.Regexp(t, kept, read("script"+step), "the page wasn't loaded again")
		assert.Contains(t, read("look"+step), "Press")
		assert.NotContains(t, read("look"+step), "hunter2", "what was typed stays hidden")
		assert.Contains(t, read("window"+step), "The window")
	}
	first, second := kept.FindStringSubmatch(read("script1")), kept.FindStringSubmatch(read("script2"))
	assert.Equal(t, first[1], second[1])
	assert.Equal(t, "!", first[2], "a reference from before the update still names its element")
	assert.Equal(t, "!!", second[2])
	assert.Contains(t, read("new2"), "another")
	assert.Equal(t, "no such process", read("ended"))
	assert.NotContains(t, string(out), "level=WARN")
}
