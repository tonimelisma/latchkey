# Contract: the Sign-in tools (spec 013)

Spec 013.

Both exist only while the Owner's Sign-in setting is On (FR-1340). Answers are text only.

A Linux server with the browser on offers both too ([design](../linux-browser.md)), as below except: no `code_from` or
`check_code`; a sign-in also fills on another host of its registered domain, and in a frame only when
every frame around it is on the site too; with none held it says they come from the Mac by themselves.

## logins_find (read-only)

- Title: "Find Saved Sign-ins". Annotations: readOnly true, openWorld false.
- Input: `site` (optional text): only sign-ins whose site is, contains, or covers it.
- Answer: when the copies were taken in; the totals ("N sign-ins for M sites;" then "none has a
  verification code in Passwords." or "K with a verification code, marked below; the rest have
  none."; feedback report 2026-11-21); then one line per sign-in, `site — user name` plus "(has a
  verification code)" when it has one. Sign-ins with the same site and user name that differ in the password or
  the code generator are numbered, each with its title: `(number 2 of 2 with this user name: "Old shop")`; one that
  differs in nothing but the title is listed once (FR-1762, on both machines). Never a password or code. With none:
  "Latchkey holds no sign-ins yet. The Mac's owner can hand them over from Latchkey's menu →
  Export Passwords to Latchkey…".

## logins_fill (write; replaces logins_sign_in, 2026-11-22)

decided 2026-11-22: "Fill-only tool". Latchkey types; the AI reads the page and decides (FR-1371).

- Title: "Fill a Saved Sign-in". Annotations: readOnly false, destructive false, openWorld true.
  Limit 30 s (one fill and one press; nothing waits for a code).
- Input: `page` (the AI's page, like "p4k2"), `field` (required: the field's reference from
  browser_look, like "e18"), `fill` (required: `user`, `password`, or `code`), `press` (the
  button's reference to press right after; required for `password` and `code`), `user` (which
  saved user name, when there are several), `number` (which of several sign-ins with the same user name, by
  logins_find's number), `code` (a code the AI read in the owner's texts or
  email, or the owner gave, 4 to 10 letters or digits; with `fill` `code`).
- What goes where (FR-1372): `password` only into an `input type=password` that isn't a
  one-character box; `user` only into a text, email, or phone input; `code` into a password input,
  across one-character boxes starting at `field`, or into a text, number, or phone input marked or
  named for a code (one-time-code, numeric, code, otp, verif, PIN, digit, 2FA, token, security);
  else "… (it is a text (not a code) field)". A password or code Latchkey typed is shown as •••
  wherever it appears, in this answer and the browser tools' later ones. A Passwords code a refused field didn't take stays for the
  next call.
- Where the code comes from (FR-1375): the code `code` the AI passed (read by the AI from the
  owner's texts with messages_find and messages_read, or email with its own tool or mail_find and
  mail_read), else the current code of the sign-in's generator from Passwords (each 30-second code
  once, counted once typed). Neither: an error, nothing typed: "Latchkey holds no code generator
  for <site> in Passwords, so nothing was typed. Read the code yourself (…), then call again with
  code." After a code the AI passed: "If it came by text or email, delete that text
  (messages_delete) or archive that email now."
- A code sent by WhatsApp (FR-1383): the description says to choose a text or an email instead, and,
  when WhatsApp is the only way, to ask the owner for the code and pass it as `code`. Neither
  `code_from` nor `check_code` looks in WhatsApp: its codes are hidden on linked devices
  ([research](../../research/2026-11-20-sign-in.md), "Codes sent by WhatsApp").
- The codes experiment (FR-1376): `code_from` (`text` or `email`, with `fill` `code`, without `code`
  or `check_code`): Latchkey finds the site's newest unused code since the password it typed (10
  minutes, else the last 3) and types it; the answer never holds it: "Typed the code from the
  owner's <texts|email> into <field>, then pressed <press>. Latchkey deleted the text it came in."
  (or "archived the email it came in", "will … when the Mac is next unlocked", "couldn't …: <why>",
  "<Messages|Mail> isn't Read & write in Latchkey's settings, so … stays"). None yet (no error): "No
  <text|email> with a code for <site> has come since HH:MM (<n> seconds ago), so nothing was typed.
  If the site said it sent one, wait as long as you like and call again." Messages or Mail Off: an
  error. `check_code` true (with `code`): typed only if a text or email for the site since then
  holds exactly that code, else an error "No text or email for <site> since HH:MM holds that code,
  so nothing was typed."; then cleaned up as above. Choices:
  [research](../../research/2026-11-20-sign-in.md) "Codes experiment".
- Answer: "Typed the saved <user name|password> for <site> (<user>) into <field>[, then pressed
  <press>]." / "Typed <the code from Passwords|the code you passed> into <field> (<n> boxes),
  then pressed <press>." Then the page as browser_look shows it (with
  password and code fields hidden). Never "signed in", "refused", or any judgement of the page.
- Errors (isError, nothing pressed): no sign-in for the page's site (the sites it holds, at most
  20); several user names (listed); several sign-ins with the same user name and no `number`, for a password or a code of
  Latchkey's (listed with their numbers and titles); a `number` there isn't; not https; the Owner's tab; no page; the field missing; the
  wrong kind of field ("e12 isn't a password field: it is a text field"); the field didn't hold
  what was typed (a page that rewrites input); `press` missing for password or code.

## browser_look sign_in_again on a site Latchkey signs in to itself (FR-1374)

- Unlocked: the page moves into a background Safari tab of the AI's at the same address, under the
  same name; the answer is that tab's page, as for any other site (FR-459).
- Locked: "Latchkey signs in to <site> itself in its own browser and takes none of Safari's
  sign-ins for it. Safari's own sign-in can be used once the Mac is unlocked: then call
  browser_look with sign_in_again again."
- The first line of every answer from Latchkey's own browser on such a site (FR-1355): "… your page
  "<name>", with Latchkey's own sign-in for <site>, not a copy of Safari's, so the owner's Safari
  stays signed in (if the page asks to sign in, type the saved sign-in with logins_fill; or, while
  the Mac is unlocked, browser_look sign_in_again moves the page into a Safari tab of yours, with
  the owner's own Safari sign-in)." (The way into Safari added after the problem report of
  2026-11-26: a site opened signed out and the answer named only logins_fill.)
