package files

import (
	"errors"
	"fmt"
	"io/fs"
	"path/filepath"
	"strings"
	"unicode"
)

// Attachable gives the file that a page may be given, by the rules files_read has: the browser is
// no way around them. The path is the file's own, with no link in it left to change.
func (f *Files) Attachable(path string) (string, error) {
	if strings.TrimSpace(path) == "" {
		return "", errors.New("give the file's path")
	}
	file, _, no := f.openWhole(f.resolve(path))
	if no != nil {
		return "", errors.New(strings.TrimSuffix(no.Content[0]["text"].(string), "."))
	}
	_ = file.Close()
	return realPath(f.resolve(path)), nil
}

// SaveNew moves a whole file into folder under name, or under the next free one ("name 2.pdf"):
// never over another.
func SaveNew(from, folder, name string) (string, error) {
	name = safeName(name)
	ext := filepath.Ext(name)
	base := strings.TrimSuffix(name, ext)
	for n := 1; n < 1_000; n++ {
		to := filepath.Join(folder, name)
		if n > 1 {
			to = filepath.Join(folder, fmt.Sprintf("%s %d%s", base, n, ext))
		}
		err := place(from, to, 0o666&^umask, false)
		if errors.Is(err, fs.ErrExist) {
			continue
		}
		return to, err
	}
	return "", fmt.Errorf("%s has too many files called %s", folder, name)
}

// safeName makes a website's name for a file one that stays in its folder, isn't hidden, and leaves
// room for a number within the 255 bytes a name may have.
func safeName(name string) string {
	name = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) || r == '/' || r == '\\' || r == ':' || r == unicode.ReplacementChar {
			return '-'
		}
		return r
	}, strings.ToValidUTF8(name, "-"))
	name = strings.TrimLeft(strings.TrimSpace(name), ".")
	ext := filepath.Ext(name)
	if len(ext) > 20 {
		ext = ""
	}
	base := []rune(strings.TrimSuffix(name, ext))
	for len(string(base))+len(ext) > 240 {
		base = base[:len(base)-1]
	}
	if len(base) == 0 {
		return "download" + ext
	}
	return string(base) + ext
}
