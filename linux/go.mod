module github.com/tonimelisma/latchkey/linux

go 1.26.10

toolchain go1.27.5

replace github.com/tonimelisma/latchkey/relay => ../relay

require (
	github.com/chromedp/cdproto v0.162.6
	github.com/chromedp/chromedp v0.24.8
	github.com/coder/websocket v1.8.17
	github.com/creack/pty v1.1.24
	github.com/klippa-app/go-pdfium v1.22.0
	github.com/ledongthuc/pdf v0.0.0-20261020125853-5e46805f718e
	github.com/modelcontextprotocol/go-sdk v1.9.1
	github.com/stretchr/testify v1.12.1
	github.com/tetratelabs/wazero v1.12.0
	github.com/tonimelisma/latchkey/relay v0.0.0
	golang.org/x/image v0.49.0
	golang.org/x/net v0.65.0
	golang.org/x/sys v0.51.0
)

require (
	github.com/go-json-experiment/json v0.0.0-20260213210345-44df1a37e875 // indirect
	github.com/google/jsonschema-go v0.4.3 // indirect
	github.com/google/uuid v1.6.0 // indirect
	github.com/jolestar/go-commons-pool/v2 v2.1.2 // indirect
	github.com/segmentio/asm v1.2.1 // indirect
	github.com/segmentio/encoding v0.5.4 // indirect
	github.com/yosida95/uritemplate/v3 v3.0.2 // indirect
	go.yaml.in/yaml/v3 v3.0.6 // indirect
	golang.org/x/oauth2 v0.38.0 // indirect
	golang.org/x/sync v0.25.0 // indirect
	golang.org/x/text v0.45.0 // indirect
	golang.org/x/time v0.16.0 // indirect
)
