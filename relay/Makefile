.PHONY: build test test-short e2e lint fmt run tidy tidy-check vuln secrets semgrep shellcheck deps security script-tests

# Pinned and built with the installed Go, so every contributor lints the same way.
GOLANGCI_LINT = go run github.com/golangci/golangci-lint/v2/cmd/golangci-lint@v2.15.0
GOVULNCHECK = go run golang.org/x/vuln/cmd/govulncheck@v1.9.0
GITLEAKS = go run github.com/zricethezav/gitleaks/v8@v8.30.1
SEMGREP = uvx --from semgrep==1.182.0 semgrep
OSV_SCANNER = go run github.com/google/osv-scanner/v2/cmd/osv-scanner@v2.7.0

build:
	go build -o bin/relay ./cmd/relay

test:
	go test -race ./...

# Skips the headless-Chrome test.
test-short:
	go test -race -short ./...

# The end-to-end checks the change selects (spec 015 FR-1500, relay/e2e/capabilities.json), the
# same command in a session and in CI (spec 016 FR-1610). RUNNER=linux (the default): the relay's
# own tools (headless Chrome) and the Linux program in a Debian container (Docker); RUNNER=mac:
# the Mac app's real tools from the build in DERIVED_DATA, on a Mac made for it only
# (it uses that Mac's home folder). BASE is what the change is compared with; empty: every check.
BASE ?= origin/main
RUNNER ?= linux
DERIVED_DATA ?=
e2e:
	go run ./cmd/e2e run -base "$(BASE)" -runner "$(RUNNER)" -derived-data "$(DERIVED_DATA)"

lint:
	$(GOLANGCI_LINT) run --allow-parallel-runners # linux's runs beside it (script/ci)

fmt:
	$(GOLANGCI_LINT) fmt

tidy:
	go mod tidy

# Fails if go.mod or go.sum aren't tidy.
tidy-check:
	go mod tidy -diff

# Known vulnerabilities the relay's code can reach (Go itself and every module). Fails on any.
vuln:
	$(GOVULNCHECK) ./...

# Secrets committed anywhere in the repository's history. Fails on any.
secrets:
	cd .. && $(GITLEAKS) git --redact --no-banner .

# Static analysis of the Go relay and the Swift app: Semgrep's public Go, Swift, secrets, and
# Dockerfile rules (fetched from the registry at run time, so not pinned) plus Latchkey's own
# rules in scripts/semgrep/, whose tests run first. Fails on any finding; a reviewed safe line
# carries `nosemgrep: <rule id> -- <why>`.
semgrep:
	cd .. && $(SEMGREP) --test --metrics=off scripts/semgrep
	cd .. && $(SEMGREP) scan --metrics=off --error --quiet --config p/golang --config p/swift \
		--config p/secrets --config p/dockerfile --config scripts/semgrep/latchkey.yml \
		--exclude 'scripts/semgrep' --exclude 'CLAUDE-SECURITY-*' --exclude '.claude/worktrees'

# Every tracked shell script, those without an ending too, at warning level and above: with the
# installed ShellCheck when it is the pinned version (a cloud session's scripts/cloud-setup.sh installs
# it), otherwise through uv.
SHELLCHECK_VERSION = 0.11.0
shellcheck:
	cd .. && if shellcheck --version 2>/dev/null | grep -qx 'version: $(SHELLCHECK_VERSION)'; then check=shellcheck; \
	else check='uvx --quiet --from shellcheck-py==$(SHELLCHECK_VERSION).1 shellcheck'; fi; \
	{ git ls-files '*.sh'; git grep -lE '^#!/bin/(ba)?sh' -- script .githooks; } | sort -u | xargs $$check -S warning

# Known vulnerabilities in dependencies: the relay's Go modules (OSV database) and the Mac app's
# Sparkle. Fails on any.
deps:
	$(OSV_SCANNER) -L go.mod
	../scripts/sparkle-advisories.sh

# Tests of the repository scripts, in temporary folders: no server, no network.
script-tests:
	cd .. && scripts/tests/release_tag_test.sh
	cd .. && scripts/tests/appcast_test.sh
	cd .. && scripts/tests/install_pairing_test.sh
	cd .. && scripts/tests/install_checks_test.sh
	cd .. && scripts/tests/auto_update_test.sh
	cd .. && scripts/tests/suite_lists_test.sh
	cd .. && scripts/tests/branch_cleanup_test.sh
	cd .. && scripts/tests/local_cleanup_test.sh
	cd .. && scripts/tests/stage_test.sh
	cd .. && scripts/tests/ci_test.py
	cd .. && scripts/tests/private_check_test.py
	cd .. && scripts/tests/pr_check_test.py
	cd .. && scripts/tests/release_test.sh
	cd .. && scripts/tests/with_docker_test.sh

# Every security check; script/ci runs it.
security: tidy-check vuln secrets semgrep shellcheck deps

# Local run with development defaults; override any variable on the command line.
run: export PUBLIC_URL ?= http://localhost:8080
run: export DATA_DIR ?= $(CURDIR)/.data
run: export SMTP_HOST ?= localhost
run: export SMTP_PORT ?= 1025
run: export SMTP_FROM ?= Latchkey <dev@localhost>
run:
	mkdir -p "$(DATA_DIR)"
	go run ./cmd/relay
