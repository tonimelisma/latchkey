import Foundation
import Testing

@testable import Latchkey

/// What the AI is shown of a long output, and how it reads the rest.
@Suite struct ShellOutputTests {
    /// fixtures/issues/error-at-the-start-of-long-output, through the tools the AI has.
    // Validates: FR-305, FR-305a
    @MainActor @Test func theStartOfALongOutputIsShown() async throws {
        let tools = Dictionary(
            uniqueKeysWithValues: ShellCapability.tools(jobs: ShellJobs()).map { ($0.tool.name, $0) })
        let run = try #require(tools["shell_run"])
        let check = try #require(tools["shell_check"])
        let command = try IssueTests.file("error-at-the-start-of-long-output/command.sh")
        let out = await run.handler(.object(["command": .string(command), "wait": .number(60)])).plainText
        #expect(out.contains("ERROR: the settings file has a mistake in line 3\n"), "\(out.prefix(300))")
        #expect(out.contains("6000 steps done, 1 error\n"))
        #expect(!out.contains("step 3000 of"))

        // Read on from where the start ended: every step is there once, in order.
        let told = try #require(out.firstMatch(of: /left out here.* job (job[0-9]+) and offset ([0-9]+)/))
        let job = JSONValue.string(String(told.1))
        let gap = try #require(out.range(of: "\n\n("))
        var all = String(out[..<gap.lowerBound])
        var offset = Int(told.2)
        while let at = offset {
            let part = await check.handler(.object(["job": job, "offset": .number(Double(at))])).plainText
            let head = try #require(part.range(of: "\n\n"))
            var text = part[head.upperBound...]
            offset = nil
            if let more = text.firstMatch(of: /\n\n\(Shortened to fit: read on with offset ([0-9]+)\.\)/) {
                offset = Int(more.1)
                text = text[..<more.range.lowerBound]
            }
            all += text
        }
        let lines = all.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        #expect(lines.count == 6002)
        #expect(lines.dropFirst(3000).first == "step 3000 of 6000 went on without its settings")

        let some = await check.handler(.object(["job": job, "offset": .number(0), "length": .number(5)])).plainText
        #expect(some.hasSuffix("\n\nERROR\n\n(Shortened to fit: read on with offset 5.)"), "\(some.prefix(300))")
        let past = await check.handler(.object(["job": job, "offset": .number(9_000_000)]))
        #expect(past.isError && past.plainText.contains("past its end"))
    }

    /// Of an output too long to keep, the start and the end stay, and what is gone is said.
    // Validates: FR-305, FR-305a
    @Test func anOutputTooLongToKeepKeepsItsStart() {
        var output = ShellOutput()
        output.append(Data("FIRST\n".utf8))
        for _ in 0..<300 { output.append(Data(repeating: UInt8(ascii: "a"), count: 10_000)) }
        output.append(Data("\nLAST".utf8))
        let (text, before) = output.takeNew()
        #expect(before == 0)
        #expect(text.hasPrefix("FIRST\n") && text.hasSuffix("\nLAST") && text.contains("isn't kept"))
        #expect(text.count < ShellOutput.kept + 100)
        output.append(Data("\nmore".utf8))
        let next = output.takeNew()
        #expect(next.text == "\nmore", "only what is new")
        #expect(next.before == output.all.count - 5)
    }

    /// Reading an output again leaves what is new for the next check.
    // Validates: FR-303, FR-305a
    @Test func readingAgainLeavesWhatIsNew() {
        var output = ShellOutput()
        output.append(Data("one\n".utf8))
        _ = output.takeNew()
        output.append(Data("two\n".utf8))
        #expect(output.all == "one\ntwo\n")
        #expect(output.takeNew().text == "two\n")
        output.forgetSeen()
        #expect(output.takeNew().text == "one\ntwo\n")
    }

    /// How to read on counts from the start of all of the command's output.
    // Validates: FR-305
    @Test func whatIsLeftOutIsSaid() {
        let long = String(repeating: "x", count: ShellOutput.shown + 10)
        let ends = ShellOutput.ends("A" + long + "Z", job: "job7", before: 100)
        #expect(ends.hasPrefix("Ax") && ends.hasSuffix("xZ"))
        #expect(ends.contains("(12 characters are left out here."))
        #expect(ends.contains("job job7 and offset 25100."))
        #expect(ShellOutput.ends("short", job: "job7", before: 0) == "short")
    }
}
