import Foundation
import WebKit

/// A file Latchkey saves itself from a plain-HTTP address (FR-421b, issue #54): `URLSession`
/// stays under App Transport Security, which refuses plain HTTP to a name, so the file comes as
/// a download of a web view of Latchkey's own, which loads like a browser's
/// (`NSAllowsArbitraryLoadsInWebContent`, ADR 0228). In a store of its own, in memory, with no
/// cookies: none of the Owner's go over plain HTTP.
@MainActor
final class PlainHTTPFetch: NSObject, WKDownloadDelegate {
    struct Got: Sendable {
        var file: URL
        var type: String?
        var disposition: String?
        var final: String
    }

    private var response: URLResponse?
    private var staging: URL?
    private let finished = Ending()
    private var refusal: String?
    private let limit: Int

    private init(limit: Int) { self.limit = limit }

    /// Ends the save with what Claude is told, before anything more arrives.
    private func refuse(_ said: String, _ download: WKDownload?) {
        refusal = said
        download?.cancel { _ in }
        finished.end(CancellationError())
    }

    /// Fetches `url` into a temporary file within `within`; throws when the site answers an
    /// error, the file is over `limit` bytes, or it doesn't arrive in time.
    static func fetch(_ url: URL, limit: Int, within: Duration = .seconds(20)) async throws -> Got {
        let fetch = PlainHTTPFetch(limit: limit)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.customUserAgent = LockedBrowser.safariUserAgent
        // The delegate is set as WebKit hands the download over: after an await it could come too
        // late, and WebKit cancels a download whose answer arrives when nobody takes it.
        let download = await withCheckedContinuation { (c: CheckedContinuation<WKDownload, Never>) in
            view.startDownload(using: URLRequest(url: url, timeoutInterval: 15)) { d in
                d.delegate = fetch
                c.resume(returning: d)
            }
        }
        let ending = fetch.finished
        // A file that grows past the limit while it arrives (no length given) is stopped then.
        let watch = Task { @MainActor [weak download] in
            while !Task.isCancelled, let download {
                if download.progress.completedUnitCount > Int64(limit) {
                    fetch.refuse("The file is over \(limit / 1_000_000) MB; Latchkey saves at most that.", download)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        defer { watch.cancel() }
        let done: Result<Void, any Error>? = await Deadline.first(within: within) {
            do {
                try await ending.wait()
                return .success(())
            } catch {
                return .failure(error)
            }
        }
        withExtendedLifetime(view) {}  // the view lives until the download has ended
        guard let done else {
            download.cancel { _ in }
            fetch.finished.end(CancellationError())  // the wait ends with it
            fetch.removeStaging()
            if let refusal = fetch.refusal { throw SafariBrowser.Failure.failed(refusal) }
            throw SafariBrowser.Failure.failed(
                "The file didn't arrive within \(within.components.seconds) seconds; nothing was saved.")
        }
        if case .failure(let error) = done {
            fetch.removeStaging()
            if let refusal = fetch.refusal { throw SafariBrowser.Failure.failed(refusal) }
            throw error
        }
        guard let file = fetch.staging else {
            throw SafariBrowser.Failure.failed("The file didn't arrive; nothing was saved.")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        if size > limit {
            try? FileManager.default.removeItem(at: file)
            throw SafariBrowser.Failure.failed(
                "The file is \(size / 1_000_000) MB; Latchkey saves at most \(limit / 1_000_000) MB.")
        }
        let http = fetch.response as? HTTPURLResponse
        return Got(
            file: file, type: http?.value(forHTTPHeaderField: "Content-Type") ?? fetch.response?.mimeType,
            disposition: http?.value(forHTTPHeaderField: "Content-Disposition"),
            final: fetch.response?.url?.absoluteString ?? url.absoluteString)
    }

    private func removeStaging() {
        if let staging { try? FileManager.default.removeItem(at: staging) }
    }

    /// The download's end, once: whether it comes before or after the wait for it.
    final class Ending: @unchecked Sendable {
        private let lock = NSLock()
        private var waiting: CheckedContinuation<Void, any Error>?
        private var result: Result<Void, any Error>?

        func wait() async throws {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let now: Result<Void, any Error>? = lock.withLock {
                    if result == nil { waiting = c }
                    return result
                }
                if let now { c.resume(with: now) }
            }
        }

        func end(_ error: (any Error)?) {
            let r: Result<Void, any Error> = error.map { .failure($0) } ?? .success(())
            let c: CheckedContinuation<Void, any Error>? = lock.withLock {
                guard result == nil else { return nil }
                result = r
                defer { waiting = nil }
                return waiting
            }
            c?.resume(with: r)
        }
    }

    nonisolated func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        MainActor.assumeIsolated {
            self.response = response
            if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                completionHandler(nil)
                return refuse(
                    "The site answered \(status) for \(response.url?.host() ?? "the file"); nothing was saved.", nil)
            }
            if response.expectedContentLength > Int64(limit) {
                completionHandler(nil)
                return refuse(
                    "The file is \(response.expectedContentLength / 1_000_000) MB; Latchkey saves at most \(limit / 1_000_000) MB.",
                    nil)
            }
            let file = FileManager.default.temporaryDirectory.appending(path: "latchkey-fetch-\(UUID().uuidString)")
            staging = file
            completionHandler(file)
        }
    }

    /// No credentials over plain HTTP: a site that asks for a sign-in (NTLM, Kerberos, a password)
    /// gets none of the Mac's.
    nonisolated func download(
        _ download: WKDownload, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        MainActor.assumeIsolated { completionHandler(.cancelAuthenticationChallenge, nil) }
    }

    nonisolated func downloadDidFinish(_ download: WKDownload) {
        finished.end(nil)
    }

    nonisolated func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        finished.end(error)
    }
}
