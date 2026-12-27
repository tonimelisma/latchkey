package main

import (
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// Spec 016 FR-1603: one end-to-end harness. Only the relay itself (cmd/relay) and the private
// relay every check starts (internal/e2erelay) open the relay's database or build its server;
// no other program under cmd/, this one included, starts a private relay of its own.
// Validates: FR-1603
func TestOnlyE2erelayStartsAPrivateRelay(t *testing.T) {
	const (
		serverPkg = "github.com/tonimelisma/latchkey/relay/internal/server"
		storePkg  = "github.com/tonimelisma/latchkey/relay/internal/store"
	)
	starts := map[string]map[string]bool{serverPkg: {"New": true}, storePkg: {"Open": true, "OpenWithKeyFile": true}}
	checked := 0
	err := filepath.WalkDir("..", func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() && filepath.Clean(path) == filepath.Join("..", "relay") {
			return filepath.SkipDir // the relay itself
		}
		if d.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
			return nil
		}
		f, err := parser.ParseFile(token.NewFileSet(), path, nil, parser.SkipObjectResolution)
		if err != nil {
			return err
		}
		checked++
		names := map[string]string{} // the file's name for each package -> its path
		for _, imp := range f.Imports {
			p, _ := strconv.Unquote(imp.Path.Value)
			if starts[p] == nil {
				continue
			}
			name := filepath.Base(p)
			if imp.Name != nil {
				name = imp.Name.Name
			}
			names[name] = p
		}
		ast.Inspect(f, func(n ast.Node) bool {
			sel, ok := n.(*ast.SelectorExpr)
			if !ok {
				return true
			}
			if id, ok := sel.X.(*ast.Ident); ok && starts[names[id.Name]][sel.Sel.Name] {
				t.Errorf("%s calls %s.%s: start the private relay with internal/e2erelay", path, id.Name, sel.Sel.Name)
			}
			return true
		})
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if checked < 10 {
		t.Fatalf("only %d files checked", checked)
	}
}
