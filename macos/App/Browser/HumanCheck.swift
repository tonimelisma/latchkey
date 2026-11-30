import Foundation

/// A page that asks the person at the browser to show they are human (spec 005 FR-499, FR-499a;
/// ADR 0217): a CAPTCHA widget, a "verify you are human" or "press and hold" step, a challenge
/// page in front of a site. Latchkey never does that step for anyone: it recognizes it and tells
/// Claude plainly that the site wants the person to do it themselves, in their own browser,
/// instead of leaving Claude to click at it or wait (issues #26, #27: eBay's check page and
/// Amazon's check box at sign-in). Recognized from what the page shows only: the frames it
/// shows (their addresses), a few elements that only such checks have, and, on a short page, its
/// title and text. Nothing is solved, skipped or hidden from the site.
enum HumanCheck {
    /// A frame of one of these, showing (at least 30 × 30 points), is a check's widget: matched
    /// on the frame's address, `host` as the end of its host name and `path` inside its path
    /// (either may be empty). reCAPTCHA's invisible badge (`size=invisible`) asks nothing of the
    /// person and isn't counted.
    struct Widget: Sendable {
        let host: String
        let path: String
        let name: String
        /// The widget has an invisible form (`size=invisible`) that asks nothing.
        var invisibleBadge = false
    }

    static let widgets: [Widget] = [
        Widget(host: "", path: "/recaptcha/api2/anchor", name: "Google's reCAPTCHA", invisibleBadge: true),
        Widget(host: "", path: "/recaptcha/api2/bframe", name: "Google's reCAPTCHA"),
        Widget(host: "", path: "/recaptcha/enterprise/anchor", name: "Google's reCAPTCHA", invisibleBadge: true),
        Widget(host: "", path: "/recaptcha/enterprise/bframe", name: "Google's reCAPTCHA"),
        Widget(host: "challenges.cloudflare.com", path: "", name: "Cloudflare's check"),
        Widget(host: "", path: "/cdn-cgi/challenge-platform/", name: "Cloudflare's check"),
        Widget(host: "hcaptcha.com", path: "", name: "hCaptcha"),
        Widget(host: "arkoselabs.com", path: "", name: "Arkose Labs' puzzle"),
        Widget(host: "funcaptcha.com", path: "", name: "Arkose Labs' puzzle"),
        Widget(host: "captcha-delivery.com", path: "", name: "DataDome's check"),
        Widget(host: "geetest.com", path: "", name: "GeeTest's puzzle"),
        Widget(host: "awswaf.com", path: "", name: "AWS WAF's CAPTCHA"),
    ]

    /// What the page script found of elements only such checks have (`PageScripts.read`'s
    /// `checks`), by the names it gives them.
    static let markNames = [
        "press-and-hold": "a press-and-hold check",
        "captcha": "a CAPTCHA",
    ]

    /// Words of a check page's title or text. Looked for only on a short page (a check page
    /// says little else), so an article about CAPTCHAs isn't one.
    static let phrases = [
        "verify you are human", "verify you're human", "verify that you are human",
        "verify you are a human", "confirm you are human", "confirm that you are human",
        "confirm you are a human", "prove you are human", "prove you're human", "are you a robot",
        "are you a human", "i'm not a robot", "i am not a robot", "robot or human",
        "not a robot", "press & hold", "press and hold to confirm", "performing security verification",
        "checking your browser before", "checking if the site connection is secure",
        "pardon our interruption", "enter the characters you see", "type the characters you see",
        "solve this puzzle", "complete the security check", "human verification",
    ]

    /// A page is short when its text is at most this long.
    static let shortPage = 3_000

    /// The check the page shows, by name, or nil. `frames`: the addresses of the frames that
    /// show on it; `marks`: the page script's names for check elements that show.
    static func seen(title: String, text: String, total: Int, frames: [String], marks: [String]) -> String? {
        for f in frames {
            if let w = widget(of: f) { return w.name }
        }
        // A picture or field named like a CAPTCHA, and the words, count only on a short page (a
        // check page says little else): an article's screenshot named captcha.png isn't one.
        guard total <= shortPage else { return nil }
        for m in marks {
            if let n = markNames[m] { return n }
        }
        let words = (title + "\n" + text.prefix(shortPage)).lowercased()
            .replacingOccurrences(of: "\u{2019}", with: "'")
        return phrases.contains { words.contains($0) } ? "a check that a person is at the browser" : nil
    }

    static func seen(_ p: PageScripts.Page) -> String? {
        seen(title: p.title, text: p.text, total: p.total, frames: p.frames, marks: p.checks)
    }

    /// The widget a frame's address belongs to, if any: its host without a final dot, and its
    /// path decoded with "." and ".." resolved, so a spelling a server takes alike matches alike.
    static func widget(of address: String) -> Widget? {
        guard var u = URLComponents(string: address), var host = u.host?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        let invisible = (u.queryItems ?? []).filter { $0.name.lowercased() == "size" }
        u.query = nil
        u.fragment = nil
        let path =
            "/"
            + (u.url?.standardized.path.lowercased() ?? u.path.lowercased())
            .split(separator: "/").joined(separator: "/") + "/"
        return widgets.first { w in
            guard (w.host.isEmpty || host == w.host || host.hasSuffix("." + w.host)),
                w.path.isEmpty || path.contains(w.path.hasSuffix("/") ? w.path : w.path + "/")
            else { return false }
            // reCAPTCHA's invisible badge asks nothing of the person; only when every size says so.
            return
                !(w.invisibleBadge && !invisible.isEmpty
                && invisible.allSatisfy { $0.value?.lowercased() == "invisible" })
        }
    }

    /// What Claude is told at the top of such a page's answer.
    static func note(_ what: String) -> String {
        "Latchkey: this page asks the person to show they are human (\(what)). Latchkey doesn't do that step "
            + "for anyone, and clicking or typing at it won't get past it: unless the page goes on by itself, tell "
            + "the person the site wants them to do this step themselves, in their own browser, then carry on once they have (in Safari, "
            + "browser_look tabs lists their tab)."
    }

    /// The answer to a click, hover or other action on a control inside such a check's frame.
    static func refusal(_ ref: String, _ what: String) -> String {
        "\(ref) is part of \(what), which asks the person to show they are human. Latchkey doesn't do that "
            + "step for anyone, so nothing was done: tell the person the site wants them to do it themselves, "
            + "in their own browser."
    }
}
