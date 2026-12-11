// Command relay is the Latchkey relay: the MCP server Claude connects to and the hub the Mac app
// dials into.
package main

import (
	"context"
	"crypto/tls"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"syscall"
	"time"

	"golang.org/x/crypto/acme/autocert"

	"github.com/tonimelisma/latchkey/relay/internal/account"
	"github.com/tonimelisma/latchkey/relay/internal/diag"
	"github.com/tonimelisma/latchkey/relay/internal/hub"
	"github.com/tonimelisma/latchkey/relay/internal/keyvault"
	"github.com/tonimelisma/latchkey/relay/internal/mcpserver"
	"github.com/tonimelisma/latchkey/relay/internal/reportlog"
	"github.com/tonimelisma/latchkey/relay/internal/server"
	"github.com/tonimelisma/latchkey/relay/internal/store"
	"github.com/tonimelisma/latchkey/relay/internal/trace"
)

// version is set at build time with -ldflags "-X main.version=...".
var version = "dev"

func main() {
	if len(os.Args) > 1 && os.Args[1] == "healthcheck" { // for the container's HEALTHCHECK (no shell in the image)
		os.Exit(healthcheck())
	}
	if len(os.Args) > 1 && os.Args[1] == "reset-keys" { // the operator's way out when the key file is lost (FR-189)
		os.Exit(resetKeys(os.Args[2:], os.Getenv, os.Stdout, os.Stderr))
	}
	if len(os.Args) > 1 && os.Args[1] == "profile" { // a profile of the running relay (FR-219)
		os.Exit(profileCommand(os.Args[2:], os.Getenv, os.Stdout, os.Stderr))
	}
	if len(os.Args) > 1 { // the operator's commands (FR-195); anything else is a mistake, not a reason to start a server
		os.Exit(operatorCommand(os.Args[1:], os.Getenv, os.Stdout, os.Stderr))
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	err := run(ctx)
	stop()
	if err != nil {
		fmt.Fprintln(os.Stderr, "relay:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context) error {
	begin := time.Now()
	getenv, err := withVaultSMTPPassword(ctx, os.Getenv, keyvault.Get)
	if err != nil {
		return err
	}
	cfg, err := loadConfig(getenv)
	if err != nil {
		return err
	}
	logger := slog.New(slog.NewTextHandler(os.Stderr, nil))
	slog.SetDefault(logger)

	configured := time.Now()
	db, err := store.OpenWithKeyFile(ctx, filepath.Join(cfg.DataDir, "relay.db"), cfg.KeyFile)
	if err != nil {
		return err
	}
	if path, created := db.KeyFileCreated(); created {
		logger.Info("created the key file that encrypts the relay's stored keys; keep a copy of it apart from the database", "key_file", path)
	}
	defer func() { _ = db.Close() }()
	if backup := db.MigrationBackup(); backup != "" {
		logger.Info("copied the database before updating its layout; to go back to the previous version, stop the relay and put this copy in place of relay.db", "copy", backup)
	}

	opened := time.Now()

	// Every relay keeps each account's full trace beside its database (FR-683).
	topts, err := server.TraceOptions(db, cfg.DataDir)
	if err != nil {
		return err
	}
	topts.Logger = logger
	traces, err := trace.New(topts)
	if err != nil {
		return err
	}
	traced := time.Now()

	r, err := server.New(ctx, server.Options{
		PublicURL: cfg.PublicURL, Store: db, AllowedEmails: cfg.AllowedEmails, Logger: logger, Version: version,
		TrustedProxies: cfg.TrustedProxies, AllowedClients: cfg.AllowedClientHosts, Operator: cfg.Operator,
		Mailer: mailer(cfg), SetupCode: cfg.SetupCode, Traces: traces,
		Hub:     hub.Config{RejoinWindow: 2 * time.Minute, RejoinWait: 20 * time.Second}, // FR-014b
		Reports: mcpserver.ReportsOptions{IntakeURL: cfg.ReportsIntakeURL, DeveloperKey: cfg.ReportsKey, Blocked: cfg.ReportsBlocked},
	})
	if err != nil {
		return err
	}

	srv := &http.Server{
		Addr:              ":" + strconv.Itoa(cfg.Port), // all interfaces, IPv4 and IPv6 (plan D10)
		Handler:           r.Handler,
		ReadHeaderTimeout: 10 * time.Second,
		// No ReadTimeout: it would stay armed while a tool call or an MCP event stream answers,
		// and end it. Request bodies have their own deadline in the server package's guard (FR-094).
		IdleTimeout:    2 * time.Minute, // idle keep-alive connections; Mac WebSockets are taken over and not affected
		MaxHeaderBytes: 64 << 10,
	}
	if cfg.ACMEEmail != "" {
		m := &autocert.Manager{
			Prompt:     autocert.AcceptTOS,
			Email:      cfg.ACMEEmail,
			HostPolicy: autocert.HostWhitelist(cfg.PublicURL.Hostname()),
			Cache:      autocert.DirCache(filepath.Join(cfg.DataDir, "certs")),
		}
		srv.TLSConfig = &tls.Config{GetCertificate: m.GetCertificate, NextProtos: []string{"h2", "http/1.1", "acme-tls/1"}, MinVersion: tls.VersionTLS12}
	}

	go server.Purge(ctx, r, logger)
	go r.SendReports(ctx) // spec 014 FR-1414
	go r.WatchOperator(ctx, server.OperatorPoll)
	go diag.LogStats(ctx, logger, diag.StatsEvery, r.Hub.Connected) // FR-218
	go diag.ServeProfiles(ctx, profileSocket(cfg.DataDir), logger)  // FR-219

	// Listen first, so the service manager is told the relay is ready only once it accepts
	// connections (spec 009 plan D3).
	ln, err := new(net.ListenConfig).Listen(ctx, "tcp", srv.Addr)
	if err != nil {
		return err
	}
	errc := make(chan error, 1)
	go func() {
		// The relay's start, for every account's problem reports: its version and how long each
		// step of starting took, so a long outage says where it went (FR-1442a).
		r.Logger.Info("relay started", "version", version,
			"settings_ms", configured.Sub(begin).Milliseconds(), "database_ms", opened.Sub(configured).Milliseconds(), "trace_ms", traced.Sub(opened).Milliseconds(),
			"server_ms", time.Since(traced).Milliseconds(), reportlog.RelayWide, true)
		logger.Info("relay listening", "port", cfg.Port, "public_url", cfg.PublicURL.String(), "tls", cfg.ACMEEmail != "", "trusted_proxies", cfg.TrustedProxies.Strings(), "allowed_client_hosts", cfg.AllowedClientHosts.Strings(), "version", version)
		if srv.TLSConfig != nil {
			errc <- srv.ServeTLS(ln, "", "")
		} else {
			errc <- srv.Serve(ln)
		}
	}()
	if err := notifySystemd(os.Getenv, "READY=1"); err != nil {
		logger.Warn("couldn't tell the service manager the relay is ready", "err", err)
	}
	select {
	case err := <-errc:
		return err
	case <-ctx.Done():
	}
	r.Logger.Info("relay shutting down", reportlog.RelayWide, true) // in every account's report (FR-1442a)
	_ = notifySystemd(os.Getenv, "STOPPING=1")
	// Within the 10 s a container manager gives before it kills: the running calls first
	// (FR-014a), then a security email of the last moments.
	shutdownCtx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	if err := r.Shutdown(shutdownCtx, srv); err != nil {
		return err
	}
	mailCtx, cancelMail := context.WithTimeout(context.Background(), 1500*time.Millisecond)
	defer cancelMail()
	r.DrainMail(mailCtx)
	return nil
}

// healthcheck asks the running relay's /healthz on this machine; 0 means healthy.
func healthcheck() int {
	port := 8080
	if p, err := strconv.Atoi(os.Getenv("PORT")); err == nil && p > 0 && p < 65536 {
		port = p
	}
	scheme := "http"
	if os.Getenv("ACME_EMAIL") != "" {
		scheme = "https"
	}
	ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
	defer cancel()
	target := fmt.Sprintf("%s://127.0.0.1:%d/healthz", scheme, port)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, target, nil) //nolint:gosec // loopback only
	if err != nil {
		return 1
	}
	client := &http.Client{Transport: &http.Transport{TLSClientConfig: &tls.Config{InsecureSkipVerify: true, MinVersion: tls.VersionTLS12}}} //nolint:gosec // local liveness probe of our own process
	resp, err := client.Do(req)                                                                                                              //nolint:gosec // loopback only, numeric port
	if err != nil {
		return 1
	}
	_ = resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return 1
	}
	return 0
}

// mailer is the relay's email server, or nil when it has none (a setup code instead, spec 009
// FR-908).
func mailer(cfg config) account.Mailer {
	if cfg.SMTPHost == "" {
		return nil
	}
	return account.NewSMTPMailer(account.SMTPConfig{
		Host: cfg.SMTPHost, Port: cfg.SMTPPort, User: cfg.SMTPUser, Password: cfg.SMTPPassword, From: cfg.SMTPFrom,
	})
}
