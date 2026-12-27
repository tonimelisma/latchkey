package main

import (
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"path/filepath"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

// The server only dials out to the relay and never accepts a connection (Constitution I): no
// code of the Linux program opens a listening socket or serves anything.
// Validates: FR-1023
func TestTheProgramNeverListens(t *testing.T) {
	listeners := map[string]bool{
		"net.Listen": true, "net.ListenTCP": true, "net.ListenUDP": true, "net.ListenUnix": true,
		"net.ListenUnixgram": true, "net.ListenPacket": true, "net.ListenIP": true, "net.ListenMulticastUDP": true,
		"net.ListenConfig": true, "http.ListenAndServe": true, "http.ListenAndServeTLS": true,
		"http.Serve": true, "http.ServeTLS": true, "http.Server": true,
	}
	root := filepath.Join("..", "..")
	var found []string
	checked := 0
	err := filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() || !strings.HasSuffix(path, ".go") || strings.HasSuffix(path, "_test.go") {
			return nil
		}
		f, err := parser.ParseFile(token.NewFileSet(), path, nil, 0)
		if err != nil {
			return err
		}
		checked++
		ast.Inspect(f, func(n ast.Node) bool {
			if sel, ok := n.(*ast.SelectorExpr); ok {
				if pkg, ok := sel.X.(*ast.Ident); ok && listeners[pkg.Name+"."+sel.Sel.Name] {
					found = append(found, path+": "+pkg.Name+"."+sel.Sel.Name)
				}
			}
			return true
		})
		return nil
	})
	require.NoError(t, err)
	assert.Greater(t, checked, 10, "the program's own files were read")
	assert.Empty(t, found, "the Linux program must never accept connections")
}
