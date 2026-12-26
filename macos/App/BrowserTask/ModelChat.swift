import Foundation

/// One conversation with a model, in the format its company takes (FR-1810). Each answer of the
/// model's is kept and sent back as it came: it holds reasoning (signatures, encrypted text,
/// `reasoning_content`) that the companies want returned unchanged.
struct ModelChat: Sendable {
    struct Call: Equatable, Sendable {
        var id: String
        var name: String
        /// Nil when what the model wrote isn't a JSON object.
        var arguments: JSONValue?
    }

    struct Reply: Equatable, Sendable {
        var calls: [Call] = []
        var text = ""
        /// Why the answer can't be used, in words for Claude.
        var problem: String?
        var tokensIn = 0
        var tokensOut = 0
    }

    let model: TaskModel
    let key: String
    let system: String
    let tools: [Tool]
    private(set) var messages: [JSONValue]

    init(model: TaskModel, key: String, system: String, tools: [Tool], message: String) {
        self.model = model
        self.key = key
        self.system = system
        self.tools = tools
        messages = [Self.user(message)]
    }

    private static func user(_ content: JSONValue) -> JSONValue {
        .object(["role": .string("user"), "content": content])
    }
    private static func user(_ text: String) -> JSONValue { user(.string(text)) }

    mutating func say(_ text: String) { messages.append(Self.user(text)) }

    // MARK: request

    func request() throws -> URLRequest {
        var r = URLRequest(url: model.provider.endpoint)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if model.provider.wire == .messages {
            r.setValue(key, forHTTPHeaderField: "x-api-key")
            r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        } else {
            r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        r.httpBody = try JSONEncoder().encode(body)
        return r
    }

    var body: JSONValue {
        switch model.provider.wire {
        case .messages:
            .object([
                "model": .string(model.id), "max_tokens": .number(16000), "system": .string(system),
                "cache_control": .object(["type": .string("ephemeral")]),
                "tools": .array(
                    tools.map {
                        .object([
                            "name": .string($0.name), "description": .string($0.description ?? ""),
                            "input_schema": $0.inputSchema,
                        ])
                    }),
                "messages": .array(messages),
            ])
        case .responses:
            // store false: nothing of the owner's pages is kept there for later, so the model's
            // reasoning comes back encrypted for the next request instead.
            .object([
                "model": .string(model.id), "instructions": .string(system), "store": .bool(false),
                "include": .array([.string("reasoning.encrypted_content")]),
                "tools": .array(
                    tools.map {
                        .object([
                            "type": .string("function"), "name": .string($0.name),
                            "description": .string($0.description ?? ""), "parameters": $0.inputSchema,
                            "strict": .bool(false),
                        ])
                    }),
                "input": .array(messages),
            ])
        case .chat:
            .object([
                "model": .string(model.id),
                "tools": .array(
                    tools.map {
                        .object([
                            "type": .string("function"),
                            "function": .object([
                                "name": .string($0.name), "description": .string($0.description ?? ""),
                                "parameters": $0.inputSchema,
                            ]),
                        ])
                    }),
                "messages": .array(
                    [.object(["role": .string("system"), "content": .string(system)])] + messages),
            ])
        }
    }

    // MARK: answer

    /// Reads the model's answer and keeps it for the next request.
    mutating func read(_ data: Data) -> Reply {
        var r = parse(data)
        // It can quote what the company wrote, which can quote the key.
        r.problem = r.problem?.replacingOccurrences(of: key, with: "•••").oneLine(400)
        return r
    }

    private mutating func parse(_ data: Data) -> Reply {
        guard let v = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return Reply(problem: "its answer wasn't JSON")
        }
        return switch model.provider.wire {
        case .messages: readMessages(v)
        case .responses: readResponses(v)
        case .chat: readChat(v)
        }
    }

    private static func list(_ v: JSONValue?) -> [JSONValue] { if case .array(let a)? = v { a } else { [] } }
    private static func count(_ v: JSONValue?) -> Int {
        if case .number(let n)? = v, n > 0 { Int(min(n, 1e12)) } else { 0 }
    }
    private static func object(_ v: JSONValue?) -> JSONValue? { if case .object? = v { v } else { nil } }
    private static func parsed(_ text: String?) -> JSONValue? {
        guard let text else { return nil }
        // A call without arguments is written as empty text by some.
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .object([:]) }
        return object(try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))
    }

    private mutating func readMessages(_ v: JSONValue) -> Reply {
        let u = v["usage"]
        var r = Reply(
            tokensIn: Self.count(u?["input_tokens"]) + Self.count(u?["cache_read_input_tokens"])
                + Self.count(u?["cache_creation_input_tokens"]),
            tokensOut: Self.count(u?["output_tokens"]))
        let content = Self.list(v["content"])
        switch v["stop_reason"]?.stringValue {
        case "tool_use", "end_turn", "stop_sequence": break
        case "refusal": r.problem = "it declined the task"
        case "max_tokens": r.problem = "its answer was cut off for length"
        case let other: r.problem = "it stopped with \(other?.prefix(40) ?? "no reason given")"
        }
        guard r.problem == nil else { return r }
        for c in content {
            switch c["type"]?.stringValue {
            case "tool_use":
                r.calls.append(
                    Call(
                        id: c["id"]?.stringValue ?? "", name: c["name"]?.stringValue ?? "",
                        arguments: Self.object(c["input"])))
            case "text": r.text += c["text"]?.stringValue ?? ""
            default: break
            }
        }
        if content.isEmpty {
            r.problem = "its answer was empty"
        } else {
            messages.append(.object(["role": .string("assistant"), "content": .array(content)]))
        }
        return r
    }

    private mutating func readResponses(_ v: JSONValue) -> Reply {
        var r = Reply(
            tokensIn: Self.count(v["usage"]?["input_tokens"]), tokensOut: Self.count(v["usage"]?["output_tokens"]))
        guard v["status"]?.stringValue == "completed" else {
            let why = v["incomplete_details"]?["reason"]?.stringValue ?? v["error"]?["message"]?.stringValue
            r.problem = "its answer was cut off" + (why.map { " (\($0.prefix(200)))" } ?? "")
            return r
        }
        let output = Self.list(v["output"])
        for item in output {
            switch item["type"]?.stringValue {
            case "function_call":
                r.calls.append(
                    Call(
                        id: item["call_id"]?.stringValue ?? "", name: item["name"]?.stringValue ?? "",
                        arguments: Self.parsed(item["arguments"]?.stringValue)))
            case "message":
                for part in Self.list(item["content"]) {
                    r.text += part["text"]?.stringValue ?? part["refusal"]?.stringValue ?? ""
                }
            default: break
            }
        }
        messages += output
        return r
    }

    private mutating func readChat(_ v: JSONValue) -> Reply {
        var r = Reply(
            tokensIn: Self.count(v["usage"]?["prompt_tokens"]), tokensOut: Self.count(v["usage"]?["completion_tokens"]))
        guard let choice = Self.list(v["choices"]).first, case .object(var message)? = choice["message"] else {
            let why = v["error"]?["message"]?.stringValue ?? v["base_resp"]?["status_msg"]?.stringValue
            r.problem = "its answer held no message" + (why.map { " (\($0.prefix(200)))" } ?? "")
            return r
        }
        switch choice["finish_reason"]?.stringValue {
        case "length":
            r.problem = "its answer was cut off for length"
            return r
        case "content_filter", "sensitive":
            r.problem = "its company's filter stopped it"
            return r
        case "stop", "tool_calls", nil: break
        case let other?:
            // Interrupted some other way: what it holds may be half an answer.
            r.problem = "its answer ended with \(other.oneLine(40))"
            return r
        }
        for c in Self.list(message["tool_calls"]) {
            r.calls.append(
                Call(
                    id: c["id"]?.stringValue ?? "", name: c["function"]?["name"]?.stringValue ?? "",
                    arguments: Self.parsed(c["function"]?["arguments"]?.stringValue)))
        }
        r.text = message["content"]?.stringValue ?? ""
        // An answer names fields it leaves empty (refusal, audio: null) that a request may not take.
        message = message.filter { $0.value != .null }
        message["role"] = .string("assistant")
        if message["content"] == nil { message["content"] = .string("") }
        messages.append(.object(message))
        return r
    }

    // MARK: tool results

    /// Gives the model what its calls answered, pictures included.
    mutating func answer(_ results: [(id: String, result: ToolResult)]) {
        switch model.provider.wire {
        case .messages:
            messages.append(
                Self.user(
                    .array(
                        results.map { id, r in
                            .object([
                                "type": .string("tool_result"), "tool_use_id": .string(id),
                                "is_error": .bool(r.isError),
                                "content": .array(
                                    Self.parts(r).map {
                                        switch $0 {
                                        case .text(let t): .object(["type": .string("text"), "text": .string(t)])
                                        case .image(let data, let type):
                                            .object([
                                                "type": .string("image"),
                                                "source": .object([
                                                    "type": .string("base64"), "media_type": .string(type),
                                                    "data": .string(data),
                                                ]),
                                            ])
                                        }
                                    }),
                            ])
                        })))
        case .responses:
            messages += results.map { id, r in
                .object([
                    "type": .string("function_call_output"), "call_id": .string(id),
                    "output": .array(
                        Self.parts(r).map {
                            switch $0 {
                            case .text(let t): .object(["type": .string("input_text"), "text": .string(t)])
                            case .image(let data, let type):
                                .object([
                                    "type": .string("input_image"),
                                    "image_url": .string("data:\(type);base64,\(data)"),
                                ])
                            }
                        }),
                ])
            }
        case .chat:
            // A tool's answer holds only text there: the pictures follow in a message of their own,
            // after every call's answer.
            var pictures: [JSONValue] = []
            for (id, r) in results {
                var text: [String] = []
                for p in Self.parts(r) {
                    switch p {
                    case .text(let t): text.append(t)
                    case .image(let data, let type):
                        pictures.append(
                            .object([
                                "type": .string("image_url"),
                                "image_url": .object(["url": .string("data:\(type);base64,\(data)")]),
                            ]))
                        text.append("The picture is in the next message.")
                    }
                }
                messages.append(
                    .object([
                        "role": .string("tool"), "tool_call_id": .string(id),
                        "content": .string(text.joined(separator: "\n")),
                    ]))
            }
            if !pictures.isEmpty {
                let line = JSONValue.object([
                    "type": .string("text"), "text": .string("The picture browser_look answered with:"),
                ])
                messages.append(Self.user(.array([line] + pictures)))
            }
        }
    }

    private enum Part { case text(String), image(data: String, type: String) }

    private static func parts(_ r: ToolResult) -> [Part] {
        let found = list(r.content).compactMap { p -> Part? in
            if p["type"]?.stringValue == "image", let data = p["data"]?.stringValue {
                return .image(data: data, type: p["mimeType"]?.stringValue ?? "image/png")
            }
            guard let t = p["text"]?.stringValue, !t.isEmpty else { return nil }
            return .text(t)
        }
        return found.isEmpty ? [.text("(no text)")] : found
    }
}

/// Sends a request to a model's company.
struct ModelSender: Sendable {
    /// The answer's bytes, its status, and its Retry-After.
    var send: @Sendable (URLRequest) async throws -> (data: Data, status: Int, retryAfter: String?)
    /// Waits between attempts (tests don't).
    var pause: @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    static let live: ModelSender = {
        let config = URLSessionConfiguration.ephemeral
        // A model can think for minutes before its answer's first byte; Claude's call doesn't wait
        // for it.
        config.timeoutIntervalForRequest = 600
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        return ModelSender(send: { r in
            let (data, answer) = try await session.data(for: r, delegate: NoRedirects())
            let http = answer as? HTTPURLResponse
            return (data, http?.statusCode ?? 0, http?.value(forHTTPHeaderField: "Retry-After"))
        })
    }()

    /// A redirect would carry the key and the page to another address.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
            newRequest _: URLRequest
        ) async -> URLRequest? { nil }
    }

    struct Failed: Error, Equatable { var message: String }

    /// The company's answer; a busy one is asked up to 3 times.
    func answer(_ r: URLRequest, key: String, provider: ModelProvider) async throws -> Data {
        var wait = Duration.seconds(2)
        for attempt in 1... {
            let got: (data: Data, status: Int, retryAfter: String?)
            do { got = try await send(r) } catch {
                throw Failed(message: "\(provider.title) couldn't be reached: \(error.localizedDescription)")
            }
            if got.status == 200 { return got.data }
            if attempt < 3, [429, 500, 502, 503, 504, 529].contains(got.status), !Task.isCancelled {
                await pause(got.retryAfter.flatMap(Int.init).map { .seconds(min(max($0, 1), 30)) } ?? wait)
                wait *= 4
                continue
            }
            // The key goes before the cut, which could leave half of it.
            let said = String(decoding: got.data, as: UTF8.self)
                .replacingOccurrences(of: key, with: "•••").oneLine(300)
            let why =
                [401, 403].contains(got.status)
                ? "\(provider.title) refused the API key. The Mac's owner can change it in Latchkey's Settings, under What Claude Can Do."
                : "\(provider.title) answered with an error."
            throw Failed(message: "\(why) (HTTP \(got.status): \(said))")
        }
        fatalError("the loop ends by returning or throwing")
    }
}
