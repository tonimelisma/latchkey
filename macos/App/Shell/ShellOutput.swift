import Foundation

/// What a command printed (FR-305, FR-305a): its start and its newest part are kept, and what the AI
/// has seen of it is remembered.
struct ShellOutput {
    /// The most bytes kept of one command, `keptStart` of them from the output's start.
    static let kept = 1_000_000
    static let keptStart = 250_000
    /// The most characters of it in one answer, half from each end.
    static let shown = 50_000

    private var bytes = Data()
    /// How many bytes after the first `keptStart` are gone.
    private var dropped = 0
    /// How many bytes from the start the AI has been shown, or told that they were left out.
    private var seen = 0

    mutating func append(_ new: Data) {
        bytes.append(new)
        let over = bytes.count - Self.kept
        guard over > 0 else { return }
        // removeSubrange, not removeFirst: on Data, removeFirst re-slices, so the indices stop
        // starting at 0 and the memory is never freed.
        let from = bytes.startIndex + Self.keptStart
        bytes.removeSubrange(from..<from + over)
        dropped += over
    }

    /// Everything that is kept; reading it marks nothing seen.
    var all: String { text(from: 0) }

    /// What the AI hasn't seen, which then counts as seen, and how many characters of `all` came
    /// before it.
    mutating func takeNew() -> (text: String, before: Int) {
        let new = text(from: seen)
        let before = seen > 0 ? max(0, all.count - new.count) : 0
        seen = bytes.count + dropped
        return (new, before)
    }

    /// The next `takeNew` gives everything again.
    mutating func forgetSeen() { seen = 0 }

    /// The output from byte `from` on, cleaned for reading, with a note where some of it isn't kept.
    private func text(from: Int) -> String {
        if dropped == 0 { return clean(from, bytes.count) }
        if from >= Self.keptStart + dropped { return clean(from - dropped, bytes.count) }
        let gap = "\n(\((dropped + 1023) / 1024) KB of the output that came here isn't kept.)\n"
        return clean(min(from, Self.keptStart), Self.keptStart) + gap + clean(Self.keptStart, bytes.count)
    }

    private func clean(_ from: Int, _ to: Int) -> String {
        let part = bytes[(bytes.startIndex + from)..<(bytes.startIndex + to)]
        return TerminalText.clean(String(decoding: part, as: UTF8.self))
    }

    /// The start and the end of a text longer than `shown`, saying between them how much is left out and
    /// how to read it. `before` is how many characters of the job's output came before the text.
    static func ends(_ text: String, job: String, before: Int) -> String {
        let cut = text.count - shown
        guard cut > 0 else { return text }
        let half = shown / 2
        let note =
            "(\(cut) characters are left out here. To read them: shell_check with job \(job) and offset \(before + half).)"
        return "\(text.prefix(half))\n\n\(note)\n\n\(text.suffix(shown - half))"
    }
}
