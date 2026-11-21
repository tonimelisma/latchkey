# Research 013: Signing in by itself

Started 2026-11-20. Sources are cited inline; "tested" means run on the maintainer's Mac.

## Passkeys in an app's own web view (tested 2026-11-20, macOS 27.0.1, set up like Latchkey's own browser)

A probe app built like Latchkey's own browser (a `WKWebView` with a memory-only data store, no
browser entitlement, page loaded as `https://example.com/`) found:

- `PublicKeyCredential` and `navigator.credentials` exist, and the page is a secure context.
- `PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable()` answers **false**, so
  sites that check it first hide their passkey button.
- `navigator.credentials.get({publicKey: …})` fails at once with `NotAllowedError: The document
  is not focused.` An off-screen view is never focused, so WebKit's own passkey path can't be
  used there even with the entitlement.
- A `WKUserScript` injected at document start in the page's own world replaced
  `navigator.credentials` (`Object.defineProperty`), and the page's `get` call reached the
  script with its `publicKey` options. So Latchkey can answer a site's passkey request itself;
  the script must also make `isUserVerifyingPlatformAuthenticatorAvailable` (and conditional
  mediation's check) answer true, or sites won't ask.
