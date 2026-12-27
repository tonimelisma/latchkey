package transfer

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
)

// pipe is one transfer waiting for its machine's request. One request may take it.
type pipe struct {
	token  key
	method string
	peers  chan *peer // the machine's request, at most one
	closed bool       // under Broker.mu
}

// peer is the machine's request; its handler returns only after done, so the app's handler may
// use its body or its answer until then.
type peer struct {
	w    http.ResponseWriter
	r    *http.Request
	done chan error
}

// call is a transfer the machine has been asked for.
type call struct {
	b      *Broker
	id     string
	pipe   *pipe
	peer   *peer
	answer chan answer
	cancel context.CancelFunc
}

type answer struct {
	res *agentproto.Result
	err error
}

// failure is why a transfer didn't happen: what the app is told.
type failure struct {
	status int
	text   string
}

func (f *failure) Error() string { return f.text }

// ask asks the machine for a transfer and waits for its request, or for its answer when it won't
// make one (a refusal; or nothing to move, length 0). args's ID and Token are set here.
func (b *Broker) ask(ctx context.Context, o Owner, args agentproto.TransferArgs) (*call, *failure) {
	args.ID, args.Token = token(), token()
	p := &pipe{token: keyOf(args.Token), method: http.MethodPost, peers: make(chan *peer, 1)}
	if args.Direction == agentproto.TransferReceive {
		p.method = http.MethodGet
	}
	b.mu.Lock()
	b.pipes[args.ID] = p
	b.mu.Unlock()
	raw, err := json.Marshal(args)
	if err != nil {
		return nil, &failure{http.StatusInternalServerError, "The transfer couldn't be started."}
	}
	callCtx, cancel := context.WithCancel(context.WithoutCancel(ctx))
	c := &call{b: b, id: args.ID, pipe: p, answer: make(chan answer, 1), cancel: cancel}
	go func() {
		res, _, err := b.hub.CallWithID(callCtx, o.Device, agentproto.NewCallID(), agentproto.TransferTool, raw,
			agentproto.MaxTransferTime+time.Minute, hub.CallOptions{})
		c.answer <- answer{res, err}
	}()
	wait := time.NewTimer(b.peerWait)
	defer wait.Stop()
	select {
	case c.peer = <-p.peers:
		return c, nil
	case a := <-c.answer:
		if f := refused(a); f != nil {
			c.close(f)
			return nil, f
		}
		if args.Length == 0 && args.Direction == agentproto.TransferSend {
			return c, nil // an empty file: the machine only said it is still that file
		}
		f := &failure{http.StatusBadGateway, "The machine didn't send the file."}
		c.close(f)
		return nil, f
	case <-wait.C:
		f := &failure{http.StatusGatewayTimeout, "The machine didn't start the transfer in time."}
		c.close(f)
		return nil, f
	case <-ctx.Done():
		f := &failure{http.StatusServiceUnavailable, "The transfer was cancelled."}
		c.close(f)
		return nil, f
	}
}

// close ends the machine's request, with why when the transfer failed, and withdraws the call
// unless its answer is still to come.
func (c *call) close(why error) {
	c.b.mu.Lock()
	c.pipe.closed = true
	delete(c.b.pipes, c.id)
	c.b.mu.Unlock()
	if c.peer == nil {
		select {
		case c.peer = <-c.pipe.peers: // it came as the transfer was given up
		default:
		}
	}
	if c.peer != nil {
		c.peer.done <- why
	}
	if why != nil {
		c.cancel()
	} else {
		time.AfterFunc(c.b.answerWait, c.cancel)
	}
}

// refused turns the machine's answer into a failure; nil when it did the transfer.
func refused(a answer) *failure {
	switch {
	case errors.Is(a.err, hub.ErrOffline), errors.Is(a.err, hub.ErrRevoked):
		return &failure{http.StatusServiceUnavailable, "The machine isn't connected."}
	case a.err != nil:
		return &failure{http.StatusBadGateway, "The connection to the machine ended."}
	case !a.res.IsError:
		return nil
	}
	var why agentproto.TransferRefusal
	_ = json.Unmarshal(a.res.StructuredContent, &why)
	text := said(a.res)
	switch why.Code {
	case agentproto.TransferChanged:
		return &failure{http.StatusGone, text}
	case agentproto.TransferMismatch:
		return &failure{http.StatusUnprocessableEntity, text}
	}
	return &failure{http.StatusBadGateway, text}
}

func said(res *agentproto.Result) string {
	var parts []struct {
		Text string `json:"text"`
	}
	if json.Unmarshal(res.Content, &parts) != nil || len(parts) == 0 || parts[0].Text == "" {
		return "The machine refused the transfer."
	}
	return parts[0].Text
}

// ServeMachine is the machine's own request: POST with a file's bytes, or GET for them.
func (b *Broker) ServeMachine(w http.ResponseWriter, r *http.Request) {
	secret, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	b.mu.Lock()
	p := b.pipes[r.PathValue("id")]
	if !ok || p == nil || p.closed || p.method != r.Method || !sameToken(p.token, secret) {
		b.mu.Unlock()
		http.Error(w, "No such transfer.", http.StatusNotFound)
		return
	}
	delete(b.pipes, r.PathValue("id")) // one request only
	me := &peer{w: w, r: r, done: make(chan error, 1)}
	p.peers <- me
	b.mu.Unlock()
	switch err := <-me.done; {
	case err == nil && r.Method == http.MethodPost:
		w.WriteHeader(http.StatusNoContent)
	case err != nil:
		panic(http.ErrAbortHandler) // a cut connection is how the machine learns the file isn't whole
	}
}

// errShort means the bytes ended before their number.
var errShort = errors.New("the bytes ended early")

// move copies exactly n bytes from a request's body to an answer, allowing no pause longer than
// idle in either and no transfer longer than agentproto.MaxTransferTime. src and dst name whose
// connection each belongs to.
func (b *Broker) move(ctx context.Context, dst http.ResponseWriter, src io.Reader, srcConn http.ResponseWriter, n int64) (int64, error) {
	ctx, stop := context.WithTimeout(ctx, agentproto.MaxTransferTime)
	defer stop()
	in, out := http.NewResponseController(srcConn), http.NewResponseController(dst)
	defer func() {
		_ = in.SetReadDeadline(time.Time{})
		_ = out.SetWriteDeadline(time.Time{})
	}()
	buf := make([]byte, 128<<10)
	var moved int64
	for moved < n {
		if err := ctx.Err(); err != nil {
			return moved, err
		}
		_ = in.SetReadDeadline(time.Now().Add(b.idle))
		got, err := src.Read(buf[:min(int64(len(buf)), n-moved)])
		if got > 0 {
			_ = out.SetWriteDeadline(time.Now().Add(b.idle))
			if _, werr := dst.Write(buf[:got]); werr != nil {
				return moved, werr
			}
			moved += int64(got)
		}
		if err == nil {
			continue
		}
		if moved == n {
			break
		}
		if errors.Is(err, io.EOF) {
			err = errShort
		}
		return moved, err
	}
	return moved, out.Flush()
}
