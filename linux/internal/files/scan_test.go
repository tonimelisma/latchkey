//go:build !race

package files_test

import (
	"bytes"
	"context"
	"encoding/base64"
	"image"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/linux/internal/config"
	"github.com/tonimelisma/latchkey/linux/internal/tools"
)

// Not under the race detector, where compiling PDFium takes half a minute of a processor instead of 2
// seconds and the tests beside it run out of their time limits: `make test` runs it by itself.

// Validates: FR-1040b
func TestAScannedPDFIsShownAsAPicture(t *testing.T) {
	e := setup(t, config.FilesRead)
	e.write("scan.pdf", string(scannedPDF(3)))
	r := e.byName["files_read"].Run(context.Background(), tools.Args{"path": "scan.pdf"})
	require.False(t, r.IsError, "%v", r.Content[0]["text"])
	require.Len(t, r.Content, 2)
	assert.Contains(t, r.Content[0]["text"], "page 1 of 3")
	assert.Contains(t, r.Content[0]["text"], "offset 1")
	data, err := base64.StdEncoding.DecodeString(r.Content[1]["data"].(string))
	require.NoError(t, err)
	img, _, err := image.Decode(bytes.NewReader(data))
	require.NoError(t, err)
	b := img.Bounds()
	assert.LessOrEqual(t, max(b.Dx(), b.Dy()), 1568)
	assert.Greater(t, b.Dy(), b.Dx(), "the page keeps its shape")
	dark, _, _, _ := img.At(b.Dx()/2, b.Dy()/2).RGBA()
	light, _, _, _ := img.At(b.Dx()/20, b.Dy()/20).RGBA()
	assert.Less(t, dark, uint32(0x4000), "the drawn square")
	assert.Greater(t, light, uint32(0xC000), "the paper")

	text, isErr := e.call("files_read", tools.Args{"path": "scan.pdf", "offset": 2})
	require.False(t, isErr, text)
	assert.Contains(t, text, "page 3 of 3")
	assert.NotContains(t, text, "offset")
	text, isErr = e.call("files_read", tools.Args{"path": "scan.pdf", "offset": 3})
	assert.True(t, isErr)
	assert.Contains(t, text, "has 3 pages")

	e.write("broken.pdf", "%PDF-1.4\nnothing more")
	text, isErr = e.call("files_read", tools.Args{"path": "broken.pdf"})
	assert.True(t, isErr)
	assert.Contains(t, text, "can't be read")
}
