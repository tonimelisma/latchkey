// Package transfer moves whole files between a connected app and a machine (ADR 0255,
// docs/design/files.md "Whole files"). The app gets a random address on the relay; when it is used, the relay
// asks the machine for a transfer over its WebSocket, the machine makes one HTTPS request of its
// own, and the relay joins the two requests. The bytes are never stored here, and the addresses
// live in memory only: a restart of the relay ends them.
package transfer

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/tonimelisma/latchkey/relay/agentproto"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
)

// ClientPath is where an app gets or sends a file: this and the address's token.
const ClientPath = "/files/"

// How long an address and a files_put's second call are accepted, and how many there may be.
const (
	DownloadLife = time.Hour
	UploadLife   = 30 * time.Minute
	// StateLife covers a transfer begun as its address ended (agentproto.MaxTransferTime) and the
	// second call; the machine keeps the file a little longer (agentproto.StagedFor).
	StateLife = 70 * time.Minute

	maxPerUser = 1000 // addresses outstanding for one account
	maxRunning = 8    // transfers running at once for one account
)

var (
	// ErrTooMany means the account has as many addresses outstanding as it may.
	ErrTooMany = errors.New("too many file transfers outstanding")
	// ErrState means a requestState is unknown, expired, used, or for another call.
	ErrState = errors.New("unknown request state")
	// ErrNotArrived means the file's bytes haven't arrived.
	ErrNotArrived = errors.New("the file's bytes haven't arrived")
)

// Caller sends a call to a machine (hub.Hub).
type Caller interface {
	CallWithID(ctx context.Context, deviceID, callID, tool string, args json.RawMessage,
		deadline time.Duration, o hub.CallOptions) (*agentproto.Result, hub.Delivery, error)
}

// Broker holds the addresses and the transfers running now.
type Broker struct {
	hub    Caller
	public *url.URL
	log    *slog.Logger
	now    func() time.Time

	// peerWait is how long a machine may take to make its request, answerWait how long to check
	// and keep a file after its last byte, idle a pause in the bytes; fields so tests can shorten them.
	peerWait, answerWait, idle time.Duration

	mu        sync.Mutex
	downloads map[key]*download
	uploads   map[key]*upload
	states    map[key]*upload
	pipes     map[string]*pipe
	running   map[*offer]int // the transfers running now, by the offer they are for
}

// key is the SHA-256 of a token: the tokens themselves are never kept.
type key [sha256.Size]byte

func keyOf(token string) key { return sha256.Sum256([]byte(token)) }

// Owner is whose an address is: it ends with the app's access or the machine's pairing.
type Owner struct {
	User   string
	Grant  string
	Device string
}

// offer is what a download and an upload have in common.
type offer struct {
	owner   Owner
	expires time.Time
	ctx     context.Context // ends when the access behind it does
	end     context.CancelFunc
}

type download struct {
	offer
	file agentproto.File
}

// Upload states.
const (
	waiting = iota
	receiving
	arrived
)

type upload struct {
	offer
	id           string // the staged file's name on the machine
	size         int64
	sha256       string
	state        int
	call         [sha256.Size]byte // the call it belongs to: tool and arguments
	addressEnds  time.Time
	address, req key
}

// New returns a broker that hands out addresses under public.
func New(h Caller, public *url.URL, log *slog.Logger, now func() time.Time) *Broker {
	return &Broker{
		hub: h, public: public, log: log, now: now,
		peerWait: 25 * time.Second, answerWait: 50 * time.Second, idle: agentproto.TransferIdle,
		downloads: map[key]*download{}, uploads: map[key]*upload{}, states: map[key]*upload{},
		pipes: map[string]*pipe{}, running: map[*offer]int{},
	}
}

func token() string {
	var b [32]byte
	_, _ = rand.Read(b[:]) // never fails (crypto/rand)
	return base64.RawURLEncoding.EncodeToString(b[:])
}

func (b *Broker) address(token string) string {
	return strings.TrimSuffix(b.public.String(), "/") + ClientPath + token
}

func newOffer(o Owner, expires time.Time) offer {
	ctx, end := context.WithCancel(context.Background())
	return offer{owner: o, expires: expires, ctx: ctx, end: end}
}

// room drops what has expired and says whether the account may have another address. Under mu.
func (b *Broker) room(user string) bool {
	now, n := b.now(), 0
	for k, d := range b.downloads {
		if !now.Before(d.expires) {
			delete(b.downloads, k)
		} else if d.owner.User == user {
			n++
		}
	}
	for k, u := range b.states {
		if !now.Before(u.expires) {
			b.drop(k, u)
		} else if u.owner.User == user {
			n++
		}
	}
	return n < maxPerUser
}

func (b *Broker) drop(state key, u *upload) {
	delete(b.states, state)
	delete(b.uploads, u.address)
}

// OfferDownload gives file an address, which works until the time returned.
func (b *Broker) OfferDownload(o Owner, file agentproto.File) (address string, ends time.Time, err error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if !b.room(o.User) {
		return "", time.Time{}, ErrTooMany
	}
	t := token()
	ends = b.now().Add(DownloadLife)
	b.downloads[keyOf(t)] = &download{offer: newOffer(o, ends), file: file}
	return b.address(t), ends, nil
}

// UploadOffer is an address for a file's bytes and the requestState of the call that asked.
type UploadOffer struct {
	Address string
	State   string
	Ends    time.Time
}

// OfferUpload gives an address for size bytes with that SHA-256 (base64url). call is a hash of
// the tool and its arguments, which the second call must match.
func (b *Broker) OfferUpload(o Owner, size int64, sha string, call [sha256.Size]byte) (UploadOffer, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if !b.room(o.User) {
		return UploadOffer{}, ErrTooMany
	}
	now, t, state := b.now(), token(), token()
	u := &upload{
		offer: newOffer(o, now.Add(StateLife)), id: token(), size: size, sha256: sha, call: call,
		addressEnds: now.Add(UploadLife), address: keyOf(t), req: keyOf(state),
	}
	b.uploads[u.address], b.states[u.req] = u, u
	return UploadOffer{Address: b.address(t), State: state, Ends: u.addressEnds}, nil
}

// TakeUpload checks a second call's requestState and uses it up, giving the staged file's name
// and its machine. ErrState when it isn't this app's, this call's, or was used; ErrNotArrived,
// which doesn't use it up, while the bytes aren't on the machine.
func (b *Broker) TakeUpload(user, grant, state string, call [sha256.Size]byte) (id, device string, err error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	k := keyOf(state)
	u := b.states[k]
	if u == nil || !b.now().Before(u.expires) || u.owner.User != user || u.owner.Grant != grant || u.call != call {
		return "", "", ErrState
	}
	if u.state != arrived {
		return "", "", ErrNotArrived
	}
	b.drop(k, u)
	return u.id, u.owner.Device, nil
}

// End ends the addresses of an account, or only one app's of it when grant isn't empty, and the
// transfers running for them.
func (b *Broker) End(user, grant string) {
	b.mu.Lock()
	defer b.mu.Unlock()
	mine := func(o Owner) bool { return o.User == user && (grant == "" || o.Grant == grant) }
	for k, d := range b.downloads {
		if mine(d.owner) {
			d.end()
			delete(b.downloads, k)
		}
	}
	for k, u := range b.states {
		if mine(u.owner) {
			u.end()
			b.drop(k, u)
		}
	}
	// A transfer may outlive its address, which is then in neither of the maps above.
	for o := range b.running {
		if mine(o.owner) {
			o.end()
		}
	}
}

// begin counts a transfer as running; false when its account has enough of them.
func (b *Broker) begin(o *offer) bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	n := 0
	for r, count := range b.running {
		if r.owner.User == o.owner.User {
			n += count
		}
	}
	if n >= maxRunning {
		return false
	}
	b.running[o]++
	return true
}

func (b *Broker) finish(o *offer) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.running[o]--; b.running[o] <= 0 {
		delete(b.running, o)
	}
}

// etag names the state of the file, so an app that gets it in parts gets parts of one state.
func (d *download) etag() string {
	sum := sha256.Sum256([]byte(d.owner.Device + "\n" + d.file.Path + "\n" + d.file.Version))
	return `"` + hex.EncodeToString(sum[:16]) + `"`
}

func sameToken(a key, t string) bool {
	k := keyOf(t)
	return subtle.ConstantTimeCompare(a[:], k[:]) == 1
}
