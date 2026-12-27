package transfer

import (
	"context"
	"mime"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// ServeClient is an app's request at an address: GET or HEAD for a file it was offered, PUT for
// one it was asked for.
func (b *Broker) ServeClient(w http.ResponseWriter, r *http.Request) {
	k := keyOf(r.PathValue("token"))
	b.mu.Lock()
	d, u := b.downloads[k], b.uploads[k]
	b.mu.Unlock()
	now := b.now()
	switch {
	case d != nil && r.Method != http.MethodPut && now.Before(d.expires):
		b.serveDownload(w, r, d)
	case u != nil && r.Method == http.MethodPut && now.Before(u.addressEnds):
		b.serveUpload(w, r, u)
	default:
		http.Error(w, "This address doesn't work, or doesn't any more. Call the tool again for a new one.", http.StatusNotFound)
	}
}

// during is a context that ends with the request or with the access behind the address.
func (o *offer) during(r *http.Request) (context.Context, context.CancelFunc) {
	ctx, cancel := context.WithCancel(r.Context())
	stop := context.AfterFunc(o.ctx, cancel)
	return ctx, func() { stop(); cancel() }
}

func (b *Broker) serveDownload(w http.ResponseWriter, r *http.Request, d *download) {
	size := d.file.Size
	from, length, status := span(r, size, d.etag())
	h := w.Header()
	h.Set("Accept-Ranges", "bytes")
	if status == http.StatusRequestedRangeNotSatisfiable {
		h.Set("Content-Range", "bytes */"+strconv.FormatInt(size, 10))
		http.Error(w, "The file has no such bytes.", status)
		return
	}
	headers := func() {
		h.Set("ETag", d.etag())
		h.Set("Last-Modified", d.file.ModifiedAt.UTC().Format(http.TimeFormat))
		h.Set("Content-Length", strconv.FormatInt(length, 10))
		// Always a plain download, whatever its type: the account pages are on this origin, and a
		// page or script from a machine must never run there. no-transform keeps a proxy from
		// compressing it, which would change the sizes the app checks.
		h.Set("Content-Type", "application/octet-stream")
		disposition := mime.FormatMediaType("attachment", map[string]string{"filename": d.file.Name})
		if disposition == "" {
			disposition = "attachment"
		}
		h.Set("Content-Disposition", disposition)
		h.Set("Cache-Control", "no-store, no-transform")
		if status == http.StatusPartialContent {
			h.Set("Content-Range", "bytes "+strconv.FormatInt(from, 10)+"-"+strconv.FormatInt(from+length-1, 10)+"/"+strconv.FormatInt(size, 10))
		}
		w.WriteHeader(status)
	}
	if r.Method == http.MethodHead {
		headers()
		return
	}
	if !b.begin(&d.offer) {
		tooMany(w)
		return
	}
	defer b.finish(&d.offer)
	ctx, done := d.during(r)
	defer done()
	start := time.Now()
	c, f := b.ask(ctx, d.owner, agentproto.TransferArgs{
		Direction: agentproto.TransferSend, Path: d.file.Path, Version: d.file.Version, Offset: from, Length: length,
	})
	if f != nil {
		b.note(d.owner, agentproto.TransferSend, size, 0, start, f)
		http.Error(w, f.text, f.status)
		return
	}
	if c.peer == nil { // an empty file
		c.close(nil)
		headers()
		b.note(d.owner, agentproto.TransferSend, size, 0, start, nil)
		return
	}
	if c.peer.r.ContentLength != length {
		c.close(errShort)
		b.note(d.owner, agentproto.TransferSend, size, 0, start, errShort)
		http.Error(w, "The machine sent another number of bytes.", http.StatusBadGateway)
		return
	}
	headers()
	moved, err := b.move(ctx, w, c.peer.r.Body, c.peer.w, length)
	c.close(err)
	b.note(d.owner, agentproto.TransferSend, size, moved, start, err)
	if err != nil {
		panic(http.ErrAbortHandler) // the app must see a broken download, never a short file
	}
}

func (b *Broker) serveUpload(w http.ResponseWriter, r *http.Request, u *upload) {
	if r.ContentLength != u.size {
		http.Error(w, "Content-Length must be the file's size as declared in the call.", http.StatusBadRequest)
		return
	}
	if enc := r.Header.Get("Content-Encoding"); enc != "" && enc != "identity" {
		http.Error(w, "Send the file as it is, without Content-Encoding.", http.StatusUnsupportedMediaType)
		return
	}
	b.mu.Lock()
	free := u.state == waiting
	if free {
		u.state = receiving
	}
	b.mu.Unlock()
	if !free {
		http.Error(w, "The file is already here, or on its way.", http.StatusConflict)
		return
	}
	ended := waiting // a transfer that failed may be sent again
	defer func() {
		b.mu.Lock()
		u.state = ended
		b.mu.Unlock()
	}()
	if !b.begin(&u.offer) {
		tooMany(w)
		return
	}
	defer b.finish(&u.offer)
	ctx, done := u.during(r)
	defer done()
	start := time.Now()
	c, f := b.ask(ctx, u.owner, agentproto.TransferArgs{
		Direction: agentproto.TransferReceive, Upload: u.id, Size: u.size, SHA256: u.sha256,
	})
	if f != nil {
		b.note(u.owner, agentproto.TransferReceive, u.size, 0, start, f)
		http.Error(w, f.text, f.status)
		return
	}
	mh := c.peer.w.Header()
	mh.Set("Content-Type", "application/octet-stream")
	mh.Set("Content-Length", strconv.FormatInt(u.size, 10))
	mh.Set("Cache-Control", "no-store, no-transform")
	moved, err := b.move(ctx, c.peer.w, r.Body, w, u.size)
	c.close(err)
	if err != nil {
		b.note(u.owner, agentproto.TransferReceive, u.size, moved, start, err)
		http.Error(w, "The transfer broke off.", http.StatusBadGateway)
		return
	}
	// The machine has every byte; the file counts as arrived only once it has checked them.
	wait := time.NewTimer(b.answerWait)
	defer wait.Stop()
	f = &failure{http.StatusGatewayTimeout, "The machine didn't confirm the file in time."}
	select {
	case a := <-c.answer:
		f = refused(a)
	case <-wait.C:
	case <-ctx.Done():
		f = &failure{http.StatusServiceUnavailable, "The transfer was cancelled."}
	}
	if f != nil {
		b.note(u.owner, agentproto.TransferReceive, u.size, moved, start, f)
		http.Error(w, f.text, f.status)
		return
	}
	ended = arrived
	b.note(u.owner, agentproto.TransferReceive, u.size, moved, start, nil)
	w.WriteHeader(http.StatusNoContent)
}

// note logs a transfer: its size and how it went, never the file's name or the address.
func (b *Broker) note(o Owner, direction string, size, moved int64, start time.Time, err error) {
	attrs := []any{
		"user", o.User, "device", o.Device, "direction", direction, "size", size, "moved", moved,
		"ms", time.Since(start).Milliseconds(),
	}
	if err != nil {
		reason := "broke off"
		if f, ok := err.(*failure); ok { //nolint:errorlint // made here, never wrapped
			reason = strconv.Itoa(f.status) // the machine's words can name the file
		}
		attrs = append(attrs, "failed", reason)
	}
	b.log.Info("file transfer", attrs...)
}

func tooMany(w http.ResponseWriter) {
	w.Header().Set("Retry-After", "30")
	http.Error(w, "Too many file transfers at once. Try again when one has finished.", http.StatusTooManyRequests)
}

// span is the part of the file a request asks for: all of it (200), one range (206), or a range
// it doesn't have (416). Several ranges, a unit other than bytes, a range that can't be read, or
// one for another state of the file (If-Range) get all of it, as RFC 9110 allows.
func span(r *http.Request, size int64, etag string) (from, length int64, status int) {
	all := func() (int64, int64, int) { return 0, size, http.StatusOK }
	spec, ok := strings.CutPrefix(r.Header.Get("Range"), "bytes=")
	if !ok || r.Method != http.MethodGet || strings.Contains(spec, ",") {
		return all()
	}
	if cond := r.Header.Get("If-Range"); cond != "" && cond != etag {
		return all()
	}
	first, last, ok := strings.Cut(strings.TrimSpace(spec), "-")
	if !ok {
		return all()
	}
	number := func(s string) (int64, bool) {
		if s == "" || strings.Trim(s, "0123456789") != "" {
			return 0, false
		}
		n, err := strconv.ParseInt(s, 10, 64)
		if err != nil { // more digits than any file has bytes
			n = 1<<63 - 1
		}
		return n, true
	}
	if first == "" { // the last n bytes
		n, ok := number(last)
		if !ok {
			return all()
		}
		if n == 0 || size == 0 {
			return 0, 0, http.StatusRequestedRangeNotSatisfiable
		}
		n = min(n, size)
		return size - n, n, http.StatusPartialContent
	}
	a, ok := number(first)
	if !ok {
		return all()
	}
	z := size - 1
	if last != "" {
		n, ok := number(last)
		if !ok || n < a {
			return all()
		}
		z = min(n, z)
	}
	if a >= size {
		return 0, 0, http.StatusRequestedRangeNotSatisfiable
	}
	return a, z - a + 1, http.StatusPartialContent
}
