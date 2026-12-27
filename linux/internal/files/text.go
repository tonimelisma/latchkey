package files

import (
	"bytes"
	"errors"
	"io"
	"strconv"
	"strings"
	"unicode/utf16"

	"golang.org/x/net/html"
	"golang.org/x/net/html/charset"
)

// isRTF: the file starts as every RTF file does.
func isRTF(head []byte) bool { return bytes.HasPrefix(head, []byte(`{\rtf`)) }

// htmlText is what a page says, as the Mac's reader gives it: a line for each block, a tab between a
// table's cells, no scripts, styles or comments. Nothing the page names is loaded.
func htmlText(data []byte) (string, error) {
	r, err := charset.NewReader(bytes.NewReader(data), "text/html")
	if err != nil {
		return "", err
	}
	z := html.NewTokenizer(io.LimitReader(r, maxTextFile))
	z.SetMaxBuf(maxTextFile)
	var b strings.Builder
	fresh := true // at the start of a line
	space, pre := false, 0
	skip := ""
	line := func() {
		if !fresh {
			b.WriteByte('\n')
		}
		fresh, space = true, false
	}
	for {
		switch kind := z.Next(); kind {
		case html.ErrorToken:
			if errors.Is(z.Err(), io.EOF) {
				return tidy(b.String()), nil
			}
			return "", z.Err()
		case html.TextToken:
			if skip != "" {
				continue
			}
			for _, c := range string(z.Text()) {
				if pre > 0 {
					b.WriteRune(c)
					fresh = c == '\n'
					continue
				}
				if c == ' ' || c == '\n' || c == '\t' || c == '\r' || c == '\f' || c == '\u00a0' {
					space = !fresh
					continue
				}
				if space {
					b.WriteByte(' ')
				}
				b.WriteRune(c)
				fresh, space = false, false
			}
		case html.StartTagToken, html.EndTagToken, html.SelfClosingTagToken:
			raw, _ := z.TagName()
			name := string(raw)
			if skip != "" {
				if kind == html.EndTagToken && name == skip {
					skip = ""
				}
				continue
			}
			switch name {
			case "script", "style", "template", "noscript":
				if kind != html.EndTagToken { // "<script/>" starts one too, as in a browser
					skip = name
				}
			case "td", "th":
				if kind == html.EndTagToken {
					b.WriteByte('\t')
					space = false
				}
			case "br":
				b.WriteByte('\n')
				fresh, space = true, false
			case "pre":
				line()
				if kind == html.StartTagToken {
					pre++
				} else {
					pre = max(0, pre-1)
				}
			case "address", "article", "aside", "blockquote", "body", "dd", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer",
				"form", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr", "li", "main", "nav", "ol", "option", "p", "section", "table",
				"title", "tr", "ul":
				line()
			}
		}
	}
}

// tidy ends each line at its last word and leaves at most one empty line in a row.
func tidy(s string) string {
	var out []string
	for l := range strings.Lines(s) {
		l = strings.TrimRight(l, " \t\r\n")
		if l == "" && (len(out) == 0 || out[len(out)-1] == "") {
			continue
		}
		out = append(out, l)
	}
	return strings.TrimRight(strings.Join(out, "\n"), "\n")
}

// rtfHidden are the parts of an RTF file that aren't its text.
var rtfHidden = map[string]bool{
	"fonttbl": true, "colortbl": true, "stylesheet": true, "info": true, "pict": true, "object": true, "listtable": true,
	"listoverridetable": true, "rsidtbl": true, "themedata": true, "colorschememapping": true, "datastore": true, "latentstyles": true,
	"xmlnstbl": true, "fldinst": true, "filetbl": true, "revtbl": true, "generator": true,
}

var rtfWords = map[string]string{
	"par": "\n", "line": "\n", "sect": "\n", "page": "\n", "row": "\n", "tab": "\t", "cell": "\t", "emdash": "—", "endash": "–",
	"bullet": "•", "lquote": "‘", "rquote": "’", "ldblquote": "“", "rdblquote": "”", "emspace": " ", "enspace": " ",
}

// rtfText is the text of an RTF file. Whatever is wrong in the file, it gives what it could read.
func rtfText(data []byte) string {
	type group struct {
		hidden bool
		after  int // characters that stand for a \u in older readers, to pass over
	}
	now := group{after: 1}
	var stack []group
	deeper := 0
	var b strings.Builder
	var coded []byte   // characters in the file's code page
	var units []uint16 // \u characters, which may come in pairs
	pass, page := 0, "windows-1252"
	flush := func() {
		if len(coded) > 0 {
			s := string(coded)
			if e, _ := charset.Lookup(page); e != nil {
				if t, err := e.NewDecoder().String(s); err == nil {
					s = t
				}
			}
			b.WriteString(s)
			coded = nil
		}
		if len(units) > 0 {
			b.WriteString(string(utf16.Decode(units)))
			units = nil
		}
	}
	char := func(c byte) {
		if pass > 0 {
			pass--
			return
		}
		if now.hidden {
			return
		}
		if len(units) > 0 {
			flush()
		}
		coded = append(coded, c)
	}
	for i := 0; i < len(data); i++ {
		switch c := data[i]; c {
		case '{':
			if len(stack) == maxDepth { // counted, not kept
				deeper++
				break
			}
			stack = append(stack, now)
			pass = 0
		case '}':
			if deeper > 0 {
				deeper--
			} else if len(stack) > 0 {
				now, stack = stack[len(stack)-1], stack[:len(stack)-1]
			}
			pass = 0
		case '\r', '\n', 0:
		case '\\':
			i++
			if i >= len(data) {
				break
			}
			c = data[i]
			if c < 'a' || c > 'z' {
				switch c {
				case '\'':
					if i+2 < len(data) {
						if n, err := strconv.ParseUint(string(data[i+1:i+3]), 16, 8); err == nil {
							char(byte(n))
						}
						i += 2
					}
				case '*':
					now.hidden = true
				case '~':
					char(' ')
				case '\\', '{', '}':
					char(c)
				case '\r', '\n':
					if !now.hidden {
						flush()
						b.WriteByte('\n')
					}
				}
				continue
			}
			from := i
			for i < len(data) && data[i] >= 'a' && data[i] <= 'z' || i < len(data) && data[i] >= 'A' && data[i] <= 'Z' {
				i++
			}
			word, digits := string(data[from:i]), i
			if i < len(data) && data[i] == '-' {
				i++
			}
			for i < len(data) && data[i] >= '0' && data[i] <= '9' {
				i++
			}
			n, _ := strconv.Atoi(string(data[digits:i]))
			if i >= len(data) || data[i] != ' ' { // a space ends the word and is part of it
				i--
			}
			switch {
			case word == "bin": // so many bytes of anything
				i += min(max(0, n), len(data)-i)
			case word == "uc":
				now.after = max(0, n)
			case word == "ansicpg":
				page = "windows-" + strconv.Itoa(n)
			case rtfHidden[word]:
				now.hidden = true
			case now.hidden:
			case word == "u":
				if len(coded) > 0 {
					flush()
				}
				units = append(units, uint16(n)) //nolint:gosec // RTF writes the upper half as negative numbers
				pass = now.after
			case rtfWords[word] != "":
				flush()
				b.WriteString(rtfWords[word])
			}
		default:
			char(c)
		}
	}
	flush()
	return tidy(b.String())
}
