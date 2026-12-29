package files

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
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
	return underNew(folder, name, func(to string) error { return place(from, to, 0o666&^umask, false) })
}

// OpenNew makes an empty file in folder, named as SaveNew names one, for what comes bit by bit.
func OpenNew(folder, name string) (file *os.File, path string, err error) {
	if err := os.MkdirAll(folder, 0o755); err != nil { //nolint:gosec // the Owner's own folder, made as mkdir makes it (the umask applies)
		return nil, "", err
	}
	path, err = underNew(folder, name, func(to string) (err error) {
		file, err = os.OpenFile(to, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o666) //nolint:gosec // as any new file of the Owner's (the umask applies)
		return err
	})
	return file, path, err
}

// underNew finds the first free name for which put finds nothing there.
func underNew(folder, name string, put func(to string) error) (string, error) {
	name = safeName(name)
	ext := filepath.Ext(name)
	base := strings.TrimSuffix(name, ext)
	for n := 1; n < 1_000; n++ {
		to := filepath.Join(folder, name)
		if n > 1 {
			to = filepath.Join(folder, fmt.Sprintf("%s %d%s", base, n, ext))
		}
		err := put(to)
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
