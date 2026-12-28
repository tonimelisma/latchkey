# 0273. The offscreen browser's own cookies are kept encrypted

- Status: accepted
- Date: 2026-12-28

## Decision

The Mac's offscreen browser keeps its own Secure cookies across launches in an AES-GCM encrypted
archive under Application Support. The random key is a Latchkey Keychain item of its own. It
never stores a cookie for a domain Safari's cookies were copied into, never keeps localStorage,
IndexedDB or service-worker state, and keeps session cookies for at most 14 days. Restoring a
new store inserts only those cookies, before the first page loads; the archive is not a WebKit
profile and is separate from Safari.

## Why

A fresh cookie jar made every own-browser session look new to sites, prompting sign-in and MFA.
A persistent `WKWebsiteDataStore` was rejected (ADR 0153, ADR 0251) because its files are readable
by the user's shell and it would keep copied Safari cookies. A cookie-only archive with a Keychain
key gives session continuity without persisting site storage or exposing values on disk.
