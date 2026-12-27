package transfer

import (
	"log/slog"
	"net/url"
	"testing"
	"time"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

// A transfer may run on after its address ended, and the address is then forgotten at the next
// offer: ending the app's access must still reach the transfer.
//
// Validates: FR-236
func TestEndingAccessEndsATransferWhoseAddressIsGone(t *testing.T) {
	now := time.Now()
	b := New(nil, &url.URL{Scheme: "https", Host: "relay.example.com"}, slog.New(slog.DiscardHandler), func() time.Time { return now })
	mine, other := Owner{User: "u", Grant: "a"}, Owner{User: "u", Grant: "b"}
	_, _, err := b.OfferDownload(mine, agentproto.File{Path: "/f"})
	require.NoError(t, err)
	var d *download
	for _, d = range b.downloads {
	}
	require.True(t, b.begin(&d.offer))
	now = now.Add(DownloadLife + time.Minute)
	_, _, err = b.OfferDownload(other, agentproto.File{Path: "/g"})
	require.NoError(t, err)
	require.Len(t, b.downloads, 1, "the first address is forgotten")

	b.End("u", "b")
	require.NoError(t, d.ctx.Err(), "another app's access is not this one's")
	b.End("u", "a")
	require.Error(t, d.ctx.Err())
	b.finish(&d.offer)
	assert.Empty(t, b.running)
}

// Validates: FR-238
func TestAnAccountRunsSoManyTransfersAtOnce(t *testing.T) {
	b := New(nil, &url.URL{}, slog.New(slog.DiscardHandler), time.Now)
	one, two := newOffer(Owner{User: "u"}, time.Now()), newOffer(Owner{User: "u"}, time.Now())
	for i := range maxRunning {
		require.True(t, b.begin([]*offer{&one, &two}[i%2]))
	}
	assert.False(t, b.begin(&one))
	another := newOffer(Owner{User: "v"}, time.Now())
	assert.True(t, b.begin(&another), "another account has its own")
	b.finish(&two)
	assert.True(t, b.begin(&one))
}
