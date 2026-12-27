# Research 017: a browser on Linux

Findings as of 2026-12-25, for [the browser on a Linux server](../requirements/linux-browser.md), then planned as a container.

- **Drivers.** chromedp 0.24.8 (Go) drives Chromium through a pipe and is already in the relay's
  tests. playwright-go lags behind Playwright and needs Node.js beside it.
- **Frames.** Chromium runs another site's frame in a process of its own; chromedp doesn't attach to it
  by itself, but can when given its target. A frame of another host of the same site stays in the
  page's process and is reached by its frame ID. Both were tried with real clicks and typing.
- **Session cookies.** Chromium's profile keeps no cookie without an end date after a restart; the
  protocol's `Storage.getCookies` and `Storage.setCookies` carry them over (tested).
- **The sandbox in Docker.** Docker's default seccomp profile refuses the user namespaces Chromium's
  sandbox makes. The usual advice, `--no-sandbox`, removes the main protection against a hostile page;
  a profile that allows `clone`, `unshare` and `chroot` keeps it.
- **Real sites, headless Chrome 158 on a home connection.** Wikipedia, GitHub's and Google's sign-in
  pages, iCloud and Target open and read well. Reddit and Etsy refused the browser, and Amazon's
  front page came back empty.
- **Real sites from the container, on a GitHub runner.** The same, and Amazon opens. Reddit ("blocked by
  network security") and Etsy (a check that says automated activity on the network) refuse it. Google
  answers with its simpler sign-in page. Nobody has signed in to a real account from it yet.
