package agentproto_test

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/modelcontextprotocol/go-sdk/mcp"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/tonimelisma/latchkey/relay/agentproto"
)

const fixtureDir = "../../docs/design/contracts/fixtures"

func fixtures(t *testing.T, kind string) map[string][]byte {
	t.Helper()
	paths, err := filepath.Glob(filepath.Join(fixtureDir, kind, "*.json"))
	require.NoError(t, err)
	require.NotEmpty(t, paths, "no fixtures in %s", kind)
	out := make(map[string][]byte, len(paths))
	for _, p := range paths {
		data, err := os.ReadFile(p)
		require.NoError(t, err)
		out[filepath.Base(p)] = data
	}
	return out
}

func TestValidFixturesRoundTrip(t *testing.T) {
	for name, data := range fixtures(t, "valid") {
		t.Run(name, func(t *testing.T) {
			msg, err := agentproto.Decode(data)
			require.NoError(t, err)
			encoded, err := agentproto.Encode(msg)
			require.NoError(t, err)
			assert.JSONEq(t, string(data), string(encoded))
		})
	}
}

// A relay from before file transfers reads only the list it knows, so the file tools aren't in it:
// it would show Claude two tools that can only fail.
//
// Validates: FR-232
func TestAnOlderRelayIsNotToldOfTheFileTools(t *testing.T) {
	data, err := os.ReadFile("../../docs/design/contracts/fixtures/valid/tools-files.json")
	require.NoError(t, err)
	msg, err := agentproto.Decode(data)
	require.NoError(t, err)
	all := msg.(*agentproto.ToolsUpdate).Tools
	require.Len(t, all, 2, "this version has them in one list")
	for _, m := range []agentproto.Message{&agentproto.ToolsUpdate{Tools: all}, &agentproto.Hello{Tools: all}} {
		wire, err := agentproto.Encode(m)
		require.NoError(t, err)
		var known struct {
			Tools []struct{ Name string } `json:"tools"`
		}
		require.NoError(t, json.Unmarshal(wire, &known))
		require.Len(t, known.Tools, 1)
		assert.Equal(t, "battery_status", known.Tools[0].Name)
	}
	assert.Len(t, all, 2, "encoding leaves the message as it was")
}

func TestEveryMessageTypeHasAValidFixture(t *testing.T) {
	seen := map[agentproto.Type]bool{}
	for _, data := range fixtures(t, "valid") {
		msg, err := agentproto.Decode(data)
		require.NoError(t, err)
		seen[msg.MessageType()] = true
	}
	for _, typ := range agentproto.AllTypes {
		assert.True(t, seen[typ], "no valid fixture for %q", typ)
	}
}

func TestToleratedFixturesDecode(t *testing.T) {
	for name, data := range fixtures(t, "tolerated") {
		t.Run(name, func(t *testing.T) {
			_, err := agentproto.Decode(data)
			require.NoError(t, err)
		})
	}
}

func TestInvalidFixturesAreProtocolViolations(t *testing.T) {
	for name, data := range fixtures(t, "invalid") {
		t.Run(name, func(t *testing.T) {
			_, err := agentproto.Decode(data)
			require.ErrorIs(t, err, agentproto.ErrProtocolViolation)
		})
	}
}

func TestDecodeGivesTypedMessages(t *testing.T) {
	data, err := os.ReadFile(filepath.Join(fixtureDir, "valid", "hello.json"))
	require.NoError(t, err)
	msg, err := agentproto.Decode(data)
	require.NoError(t, err)
	hello, ok := msg.(*agentproto.Hello)
	require.True(t, ok, "got %T", msg)
	assert.Equal(t, "dev_8f3kq2m7xz", hello.DeviceID)
	assert.Equal(t, 82, hello.State.BatteryPercent)
	require.NotNil(t, hello.State.LidClosed)
	assert.True(t, *hello.State.LidClosed)
	require.NotNil(t, hello.State.TimeZone)
	assert.Equal(t, "America/Los_Angeles", *hello.State.TimeZone)
	assert.Equal(t, time.Date(2026, 10, 19, 17, 2, 10, 0, time.UTC), hello.State.ObservedAt)
	require.Len(t, hello.Tools, 1)
	assert.Equal(t, "battery_status", hello.Tools[0].Name)
}

func TestToolDeadline(t *testing.T) {
	tests := []struct {
		name string
		meta mcp.Meta
		want time.Duration
	}{
		{"no meta", nil, 10 * time.Second},
		{"declared", mcp.Meta{agentproto.DeadlineMetaKey: float64(5000)}, 5 * time.Second},
		// A shell wait of up to 3 minutes plus its margin fits (problem report, 2026-12-02).
		{"a 3-minute shell wait", mcp.Meta{agentproto.DeadlineMetaKey: float64(195000)}, 195 * time.Second},
		{"capped", mcp.Meta{agentproto.DeadlineMetaKey: float64(300000)}, 200 * time.Second},
		{"zero", mcp.Meta{agentproto.DeadlineMetaKey: float64(0)}, 10 * time.Second},
		{"negative", mcp.Meta{agentproto.DeadlineMetaKey: float64(-5)}, 10 * time.Second},
		{"not a number", mcp.Meta{agentproto.DeadlineMetaKey: "5000"}, 10 * time.Second},
		// Too large for a Duration: converted first, these wrapped around to a negative deadline.
		{"overflows nanoseconds", mcp.Meta{agentproto.DeadlineMetaKey: float64(1 << 62)}, 200 * time.Second},
		{"overflows int64", mcp.Meta{agentproto.DeadlineMetaKey: 1e300}, 200 * time.Second},
		{"infinite", mcp.Meta{agentproto.DeadlineMetaKey: math.Inf(1)}, 200 * time.Second},
		{"not a number at all", mcp.Meta{agentproto.DeadlineMetaKey: math.NaN()}, 10 * time.Second},
		{"a fraction of a millisecond", mcp.Meta{agentproto.DeadlineMetaKey: 0.4}, time.Millisecond},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			tool := &mcp.Tool{Name: "x", Meta: tt.meta}
			assert.Equal(t, tt.want, agentproto.ToolDeadline(tool))
		})
	}
}

func TestSignatureInput(t *testing.T) {
	got := agentproto.SignatureInput("abc", "dev_1")
	assert.Equal(t, []byte("latchkey-agent-v1\nabc\ndev_1"), got)
}

func sign(t *testing.T, key *ecdsa.PrivateKey, nonce, deviceID string) string {
	t.Helper()
	digest := sha256.Sum256(agentproto.SignatureInput(nonce, deviceID))
	der, err := ecdsa.SignASN1(rand.Reader, key, digest[:])
	require.NoError(t, err)
	return base64.RawURLEncoding.EncodeToString(der)
}

func TestVerifySignature(t *testing.T) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	other, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	require.NoError(t, err)
	nonce, err := agentproto.NewNonce()
	require.NoError(t, err)
	sig := sign(t, key, nonce, "dev_1")

	require.NoError(t, agentproto.VerifySignature(&key.PublicKey, nonce, "dev_1", sig))

	cases := map[string]struct {
		pub      *ecdsa.PublicKey
		nonce    string
		deviceID string
		sig      string
	}{
		"wrong key":      {&other.PublicKey, nonce, "dev_1", sig},
		"other nonce":    {&key.PublicKey, nonce + "x", "dev_1", sig},
		"other device":   {&key.PublicKey, nonce, "dev_2", sig},
		"padded base64":  {&key.PublicKey, nonce, "dev_1", sig + "="},
		"not base64":     {&key.PublicKey, nonce, "dev_1", "!!!"},
		"empty":          {&key.PublicKey, nonce, "dev_1", ""},
		"truncated":      {&key.PublicKey, nonce, "dev_1", sig[:len(sig)/2]},
		"std base64 alt": {&key.PublicKey, nonce, "dev_1", base64.StdEncoding.EncodeToString([]byte("garbage"))},
	}
	for name, c := range cases {
		t.Run(name, func(t *testing.T) {
			require.ErrorIs(t, agentproto.VerifySignature(c.pub, c.nonce, c.deviceID, c.sig), agentproto.ErrBadSignature)
		})
	}
}

func TestNewNonceIs32RandomBytes(t *testing.T) {
	a, err := agentproto.NewNonce()
	require.NoError(t, err)
	b, err := agentproto.NewNonce()
	require.NoError(t, err)
	assert.NotEqual(t, a, b)
	raw, err := base64.RawURLEncoding.DecodeString(a)
	require.NoError(t, err)
	assert.Len(t, raw, 32)
}

// Each of these messages has one tool that breaks a rule: it alone is left out, with why.
//
// Validates: FR-091a
func TestLeftOutFixturesLoseOneTool(t *testing.T) {
	for name, data := range fixtures(t, "left-out") {
		t.Run(name, func(t *testing.T) {
			msg, err := agentproto.Decode(data)
			require.NoError(t, err)
			var leftOut []agentproto.LeftOutTool
			switch m := msg.(type) {
			case *agentproto.Hello:
				leftOut = m.LeftOut
			case *agentproto.ToolsUpdate:
				leftOut = m.LeftOut
			}
			require.Len(t, leftOut, 1, "%T", msg)
			require.Error(t, leftOut[0].Why)
			encoded, err := agentproto.Encode(msg)
			require.NoError(t, err)
			assert.NotContains(t, string(encoded), "LeftOut", "only for the relay, never on the wire")
		})
	}
}

// Validates: FR-091a
func TestSoundToolsKeepsTheRest(t *testing.T) {
	obj := map[string]any{"type": "object"}
	with := func(property string) map[string]any {
		return map[string]any{"type": "object", "properties": map[string]any{property: map[string]any{"type": "string"}}}
	}
	sound, leftOut := agentproto.SoundTools([]*mcp.Tool{
		{Name: "battery_status", InputSchema: obj},
		{Name: "names_the_machine", InputSchema: with(agentproto.MachineArgument)},
		nil,
		{Name: "names_the_caller", InputSchema: with(agentproto.CallerArgument)},
		{Name: agentproto.RelayToolLaptopStatus, InputSchema: obj},
		{Name: "battery_status", Description: "again", InputSchema: obj},
		{Name: "other.v2", InputSchema: obj, OutputSchema: obj},
	})
	var names []string
	for _, tool := range sound {
		names = append(names, tool.Name)
	}
	assert.Equal(t, []string{"battery_status", "other.v2"}, names)
	assert.Empty(t, sound[0].Description, "of two with one name the first stays")
	names = nil
	for _, tool := range leftOut {
		names = append(names, tool.Name)
	}
	assert.Equal(t, []string{"names_the_machine", "", "names_the_caller", agentproto.RelayToolLaptopStatus, "battery_status"}, names)

	sound, leftOut = agentproto.SoundTools(nil)
	assert.Empty(t, sound)
	assert.Empty(t, leftOut)
}

// A tool the MCP SDK's AddTool would panic on must be left out on arrival, never reach the SDK
// (security scan: x-mcp-header annotations).
func TestSoundToolsLeavesOutWhatTheSDKRefuses(t *testing.T) {
	schema := func(props string) map[string]any {
		var m map[string]any
		require.NoError(t, json.Unmarshal([]byte(`{"type":"object","properties":`+props+`}`), &m))
		return m
	}
	bad := map[string]string{
		"header on an object":         `{"p":{"type":"object","x-mcp-header":"X-A"}}`,
		"header on an array":          `{"p":{"type":"array","x-mcp-header":"X-A"}}`,
		"header value not a string":   `{"p":{"type":"string","x-mcp-header":7}}`,
		"empty header":                `{"p":{"type":"string","x-mcp-header":""}}`,
		"header with a space":         `{"p":{"type":"string","x-mcp-header":"X A"}}`,
		"header with a newline":       `{"p":{"type":"string","x-mcp-header":"X\nA"}}`,
		"duplicate, case-insensitive": `{"a":{"type":"string","x-mcp-header":"X-A"},"b":{"type":"object","properties":{"c":{"type":"integer","x-mcp-header":"x-a"}}}}`,
		"nested header on an object":  `{"a":{"type":"object","properties":{"b":{"type":"object","x-mcp-header":"X-B"}}}}`,
	}
	for name, props := range bad {
		tool := &mcp.Tool{Name: "t", InputSchema: schema(props)}
		sound, leftOut := agentproto.SoundTools([]*mcp.Tool{tool})
		assert.Empty(t, sound, name)
		assert.Len(t, leftOut, 1, name)
	}
	good := []*mcp.Tool{
		{Name: "a", InputSchema: schema(`{"p":{"type":"string","x-mcp-header":"X-A"},"q":{"type":"boolean","x-mcp-header":"X-B"}}`)},
		{Name: "b", InputSchema: schema(`{"p":{"type":"object","properties":{"n":{"type":"integer","x-mcp-header":"X-A"}}}}`)},
	}
	sound, leftOut := agentproto.SoundTools(good)
	assert.Equal(t, good, sound)
	assert.Empty(t, leftOut)
	srv := mcp.NewServer(&mcp.Implementation{Name: "check", Version: "0"}, nil)
	for _, tool := range good {
		assert.NotPanics(t, func() {
			srv.AddTool(tool, func(context.Context, *mcp.CallToolRequest) (*mcp.CallToolResult, error) { return nil, nil })
		}, "everything SoundTools keeps, AddTool accepts")
	}
}

type signatureFixture struct {
	PublicKey string `json:"public_key"`
	Nonce     string `json:"nonce"`
	DeviceID  string `json:"device_id"`
	Signature string `json:"signature"`
}

// TestCrossLanguageSignatures: a Go-made signature fixture for the Swift tests (written once),
// and the Swift-made one (written by the Swift tests) must verify here.
func TestCrossLanguageSignatures(t *testing.T) {
	dir := filepath.Join(fixtureDir, "signatures")
	goFile := filepath.Join(dir, "go.json")
	if _, err := os.Stat(goFile); os.IsNotExist(err) {
		key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		require.NoError(t, err)
		der, err := x509.MarshalPKIXPublicKey(&key.PublicKey)
		require.NoError(t, err)
		nonce := "q3Jt0b8bK9mH2y1cX7vLZ0aP4sE6dR5fG8hJ1kM2nQo"
		data, err := json.MarshalIndent(signatureFixture{
			PublicKey: base64.RawURLEncoding.EncodeToString(der), Nonce: nonce, DeviceID: "dev_go",
			Signature: sign(t, key, nonce, "dev_go"),
		}, "", "  ")
		require.NoError(t, err)
		require.NoError(t, os.MkdirAll(dir, 0o755))
		require.NoError(t, os.WriteFile(goFile, append(data, '\n'), 0o600))
	}
	for _, name := range []string{"go.json", "swift.json"} {
		data, err := os.ReadFile(filepath.Join(dir, name))
		if os.IsNotExist(err) && name == "swift.json" {
			t.Log("swift.json not written yet; run the Mac app tests")
			continue
		}
		require.NoError(t, err)
		var f signatureFixture
		require.NoError(t, json.Unmarshal(data, &f))
		der, err := base64.RawURLEncoding.DecodeString(f.PublicKey)
		require.NoError(t, err)
		pub, err := x509.ParsePKIXPublicKey(der)
		require.NoError(t, err)
		ec, ok := pub.(*ecdsa.PublicKey)
		require.True(t, ok)
		require.NoError(t, agentproto.VerifySignature(ec, f.Nonce, f.DeviceID, f.Signature), name)
	}
}

// A tool list is capped in count and in bytes (FR-091); the byte cap is checked on the raw JSON,
// before any tool is built.
//
// Validates: FR-091
func TestToolListCaps(t *testing.T) {
	obj := map[string]any{"type": "object"}
	list := func(n int, description string) []*mcp.Tool {
		tools := make([]*mcp.Tool, n)
		for i := range tools {
			tools[i] = &mcp.Tool{Name: fmt.Sprintf("tool_%d", i), Description: description, InputSchema: obj}
		}
		return tools
	}
	frame := func(tools []*mcp.Tool) []byte {
		data, err := agentproto.Encode(&agentproto.ToolsUpdate{Tools: tools})
		require.NoError(t, err)
		return data
	}
	_, err := agentproto.Decode(frame(list(agentproto.MaxTools, "")))
	require.NoError(t, err)
	_, err = agentproto.Decode(frame(list(agentproto.MaxTools+1, "")))
	require.ErrorIs(t, err, agentproto.ErrProtocolViolation, "too many")
	big := frame(list(4, strings.Repeat("d", agentproto.MaxToolsBytes/4)))
	require.Less(t, len(big), agentproto.MaxFrameBytes)
	_, err = agentproto.Decode(big)
	require.ErrorIs(t, err, agentproto.ErrProtocolViolation, "too many bytes")
	assert.Contains(t, err.Error(), "512 KiB")
	fits := frame(list(4, strings.Repeat("d", agentproto.MaxToolsBytes/5)))
	_, err = agentproto.Decode(fits)
	require.NoError(t, err)
}

// The relay reads who a hello is from without parsing its tools or state.
func TestDecodeHelloAuth(t *testing.T) {
	id, sig, err := agentproto.DecodeHelloAuth([]byte(
		`{"type":"hello","device_id":"dev_1","signature":"sig","tools":[{"name":"laptop_status"}],"state":"nonsense"}`))
	require.NoError(t, err, "nothing but the type, the ID and the signature is looked at")
	assert.Equal(t, "dev_1", id)
	assert.Equal(t, "sig", sig)
	for name, raw := range map[string]string{
		"not json": `hello`, "unknown type": `{"type":"reboot"}`, "another type": `{"type":"state","state":{}}`,
		"no type": `{"device_id":"dev_1"}`, "id not a string": `{"type":"hello","device_id":7}`,
	} {
		_, _, err := agentproto.DecodeHelloAuth([]byte(raw))
		require.ErrorIs(t, err, agentproto.ErrProtocolViolation, name)
	}
}
