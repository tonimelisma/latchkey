// Package pdfpage draws one page of a PDF as a picture, for a PDF without text such as a scan
// (FR-1040b, ADR 0264). PDFium does it, compiled to WebAssembly: the PDF, which may come from
// anyone, is parsed where it reaches no file and no network. Each page is drawn by a short-lived
// process of its own, so the hundreds of megabytes it takes go back to the server, and running out
// of memory ends that process and not the service.
package pdfpage

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"image/jpeg"
	"io"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"time"

	"github.com/klippa-app/go-pdfium/requests"
	"github.com/klippa-app/go-pdfium/webassembly"
	"github.com/tetratelabs/wazero"
	"github.com/tetratelabs/wazero/api"
	"github.com/tetratelabs/wazero/experimental"
)

const (
	// Command is the program's own subcommand that draws a page; nobody types it.
	Command = "pdf-page"
	// side is the drawn page's long side in pixels, the most Claude sees.
	side = 1568
	// maxPDF is the largest PDF read into memory.
	maxPDF = 100 << 20
	// maxPicture bounds what is taken from the process.
	maxPicture = 16 << 20
)

// Page is a drawn page.
type Page struct {
	JPEG  []byte
	Pages int // how many pages the PDF has
}

// ErrNoPage: the PDF has fewer pages; Page.Pages says how many.
var ErrNoPage = errors.New("no such page")

// Draw draws the page (from 0) in a process of its own, ended when ctx is over. cache is where the
// compiled PDFium is kept: compiling it takes about 2 seconds, once.
func Draw(ctx context.Context, cache, path string, page int) (Page, error) {
	self, err := os.Executable()
	if err != nil {
		return Page{}, err
	}
	cmd := exec.CommandContext(ctx, self, Command, cache, path, strconv.Itoa(page)) //nolint:gosec // Latchkey's own program; the path is one argument, never a command line
	cmd.WaitDelay = time.Second
	var out, why bytes.Buffer
	cmd.Stdout, cmd.Stderr = &capped{&out, maxPicture}, &capped{&why, 4096}
	if err := cmd.Run(); err != nil {
		if ctx.Err() != nil {
			return Page{}, errors.New("drawing its page took too long")
		}
		if said := strings.TrimSpace(why.String()); said != "" {
			return Page{}, errors.New(said)
		}
		return Page{}, fmt.Errorf("drawing its page stopped (%w)", err)
	}
	r := bufio.NewReader(&out)
	line, err := r.ReadString('\n')
	if err != nil {
		return Page{}, errors.New("drawing its page gave nothing")
	}
	pages, err := strconv.Atoi(strings.TrimSpace(line))
	if err != nil {
		return Page{}, errors.New("drawing its page gave nothing usable")
	}
	picture, err := io.ReadAll(r)
	if err != nil {
		return Page{}, err
	}
	if len(picture) == 0 {
		return Page{Pages: pages}, ErrNoPage
	}
	return Page{JPEG: picture, Pages: pages}, nil
}

// capped refuses more than n bytes.
type capped struct {
	b *bytes.Buffer
	n int
}

func (c *capped) Write(p []byte) (int, error) {
	if c.b.Len()+len(p) > c.n {
		return 0, errors.New("too much output")
	}
	return c.b.Write(p)
}

// Main is the drawing process: cache, path and page in, "<pages>\n" and the JPEG out.
func Main(args []string) int {
	if len(args) != 3 {
		fmt.Fprintln(os.Stderr, "say the cache folder, the file and the page")
		return 2
	}
	page, err := strconv.Atoi(args[2])
	if err == nil {
		err = draw(args[0], args[1], page, os.Stdout)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

func draw(cache, path string, index int, out io.Writer) error {
	info, err := os.Stat(path)
	if err != nil {
		return err
	}
	if info.Size() > maxPDF {
		return errors.New("the PDF is larger than 100 MB")
	}
	data, err := os.ReadFile(path) //nolint:gosec // the file Files was asked to read (FR-1040)
	if err != nil {
		return err
	}
	ctx := context.Background()
	config := wazero.NewRuntimeConfig().WithCoreFeatures(api.CoreFeaturesV2 | experimental.CoreFeaturesExceptionHandling)
	if kept, err := wazero.NewCompilationCacheWithDir(cache); err == nil { // without it each page takes 2 s more
		defer func() { _ = kept.Close(ctx) }()
		config = config.WithCompilationCache(kept)
	}
	pool, err := webassembly.Init(webassembly.Config{MaxIdle: 1, MaxTotal: 1, RuntimeConfig: config, FSConfig: wazero.NewFSConfig()})
	if err != nil {
		return fmt.Errorf("the PDF reader didn't start: %w", err)
	}
	defer func() { _ = pool.Close() }()
	pdfium, err := pool.GetInstance(10 * time.Second)
	if err != nil {
		return fmt.Errorf("the PDF reader didn't start: %w", err)
	}
	defer func() { _ = pdfium.Close() }()
	doc, err := pdfium.OpenDocument(&requests.OpenDocument{File: &data})
	if err != nil {
		return err
	}
	count, err := pdfium.FPDF_GetPageCount(&requests.FPDF_GetPageCount{Document: doc.Document})
	if err != nil {
		return err
	}
	if _, err := fmt.Fprintln(out, count.PageCount); err != nil {
		return err
	}
	if index < 0 || index >= count.PageCount {
		return nil
	}
	drawn, err := pdfium.RenderPageInPixels(&requests.RenderPageInPixels{
		Page:  requests.Page{ByIndex: &requests.PageByIndex{Document: doc.Document, Index: index}},
		Width: side, Height: side, // the page keeps its shape inside them
	})
	if err != nil {
		return err
	}
	return jpeg.Encode(out, drawn.Result.RenderedImage, &jpeg.Options{Quality: 80})
}
