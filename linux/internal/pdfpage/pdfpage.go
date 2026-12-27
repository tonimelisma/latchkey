// Package pdfpage reads PDFs, which may come from anyone, in short-lived processes of their own: a
// malformed one that crashes the reader, never ends or takes all memory ends that process, at the
// latest at the call's deadline, and not the service. Text gives a PDF's text. Draw gives one page
// as a picture, for a PDF without text such as a scan (FR-1040b, ADR 0264), with PDFium compiled to
// WebAssembly, where the PDF reaches no file and no network.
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
	"github.com/ledongthuc/pdf"
	"github.com/tetratelabs/wazero"
	"github.com/tetratelabs/wazero/api"
	"github.com/tetratelabs/wazero/experimental"
)

const (
	// pageCommand and textCommand are the program's own subcommands; nobody types them.
	pageCommand = "pdf-page"
	textCommand = "pdf-text"
	// maxText is the most text taken from a PDF.
	maxText = 64 << 20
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
	out, err := run(ctx, maxPicture, pageCommand, cache, path, strconv.Itoa(page))
	if err != nil {
		return Page{}, err
	}
	r := bufio.NewReader(out)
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

// Text gives a PDF's text, read in a process of its own that is ended when ctx is over; "" for a PDF
// without any, such as a scan.
func Text(ctx context.Context, path string) (string, error) {
	out, err := run(ctx, maxText, textCommand, path)
	if err != nil {
		return "", err
	}
	return out.String(), nil
}

func run(ctx context.Context, most int, args ...string) (*bytes.Buffer, error) {
	self, err := os.Executable()
	if err != nil {
		return nil, err
	}
	cmd := exec.CommandContext(ctx, self, args...) //nolint:gosec // Latchkey's own program; the path is one argument, never a command line
	cmd.WaitDelay = time.Second
	var out, why bytes.Buffer
	cmd.Stdout, cmd.Stderr = &capped{&out, most}, &capped{&why, 4096}
	if err := cmd.Run(); err != nil {
		if ctx.Err() != nil {
			return nil, errors.New("reading the PDF took too long")
		}
		// A program Go ends itself writes pages of stacks: the first line says why.
		if said, _, _ := strings.Cut(strings.TrimSpace(why.String()), "\n"); said != "" {
			return nil, errors.New(said)
		}
		return nil, fmt.Errorf("reading the PDF stopped (%w)", err)
	}
	return &out, nil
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

// Mine reports whether the program was started as one of these processes; args is os.Args.
func Mine(args []string) bool {
	return len(args) == 5 && args[1] == pageCommand || len(args) == 3 && args[1] == textCommand
}

// Main is the process: a PDF's text, or "<pages>\n" and the page's JPEG, to standard output.
func Main(args []string) int {
	// When the server runs out of memory, the kernel ends this process first (Linux).
	_ = os.WriteFile("/proc/self/oom_score_adj", []byte("1000"), 0o600)
	var err error
	if args[1] == textCommand {
		var said string
		if said, err = text(args[2]); err == nil {
			_, err = io.WriteString(os.Stdout, said)
		}
	} else {
		var page int
		if page, err = strconv.Atoi(args[4]); err == nil {
			err = draw(args[2], args[3], page, os.Stdout)
		}
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	return 0
}

// text reads the pages' text, up to maxText. The parser panics on some malformed files; that becomes
// an error (security review, 2026-10-31).
func text(path string) (said string, err error) {
	defer func() {
		if p := recover(); p != nil {
			said, err = "", fmt.Errorf("the PDF is malformed (%v)", p)
		}
	}()
	file, r, err := pdf.Open(path)
	if err != nil {
		return "", err
	}
	defer func() { _ = file.Close() }()
	var b strings.Builder
	fonts := map[string]*pdf.Font{}
	for i := 1; i <= r.NumPage() && b.Len() < maxText; i++ {
		p := r.Page(i)
		if p.V.IsNull() {
			continue
		}
		for _, name := range p.Fonts() {
			if _, known := fonts[name]; !known {
				f := p.Font(name)
				fonts[name] = &f
			}
		}
		plain, err := p.GetPlainText(fonts)
		if err != nil {
			return "", err
		}
		b.WriteString(plain[:min(len(plain), maxText-b.Len())])
	}
	return strings.TrimSpace(b.String()), nil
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
