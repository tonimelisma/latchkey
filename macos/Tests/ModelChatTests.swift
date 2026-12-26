import Foundation
import Testing

@testable import Latchkey

/// The three formats models are talked to in (spec 018 FR-1810), without a network.
@Suite struct ModelChatTests {
    static func model(_ id: String) -> TaskModel { TaskModel.all.first { $0.id == id }! }
    static func chat(_ id: String) -> ModelChat {
        ModelChat(
            model: model(id), key: "test-key", system: "Be good.", tools: [BrowserTask.finish],
            message: "Complete the check in page \"p4k2\".")
    }
    static func json(_ s: String) -> Data { Data(s.utf8) }
    static let picture = ToolResult.image(Data([1, 2, 3]), mimeType: "image/png")

    // Validates: FR-1800
    @Test func theModelsAreTheNewestOfEachLineOnce() {
        #expect(TaskModel.all.count == 23)
        #expect(Set(TaskModel.all.map(\.id)).count == TaskModel.all.count)
        for p in ModelProvider.allCases {
            #expect(!p.models.isEmpty, "\(p)")
            #expect(p.endpoint.scheme == "https", "\(p)")
        }
    }

    // Validates: FR-1810
    @Test func anthropicsMessagesKeepTheThinkingAndCarryPictures() throws {
        var c = Self.chat("claude-opus-5-6")
        let r = try c.request()
        #expect(r.value(forHTTPHeaderField: "x-api-key") == "test-key")
        #expect(r.value(forHTTPHeaderField: "Authorization") == nil)
        let reply = c.read(
            Self.json(
                #"{"stop_reason":"tool_use","content":[{"type":"thinking","thinking":"","signature":"s1"},{"type":"tool_use","id":"t1","name":"browser_look","input":{"screenshot":true}}],"usage":{"input_tokens":5,"cache_read_input_tokens":7,"output_tokens":2}}"#
            ))
        #expect(reply.calls == [.init(id: "t1", name: "browser_look", arguments: .object(["screenshot": .bool(true)]))])
        #expect(reply.tokensIn == 12 && reply.tokensOut == 2)
        c.answer([("t1", Self.picture)])
        let sent = c.body.jsonText
        #expect(sent.contains(#""signature":"s1""#), "the thinking goes back as it came")
        #expect(sent.contains(#""data":"AQID","media_type":"image/png","type":"base64""#))
        #expect(sent.contains(#""tool_use_id":"t1""#))
    }

    // Validates: FR-1810
    @Test func openAIsResponsesKeepTheReasoningAndCarryPictures() throws {
        var c = Self.chat("gpt-6-luna")
        #expect(try c.request().value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        #expect(c.body["store"] == .bool(false), "nothing of the page is kept there")
        let reply = c.read(
            Self.json(
                #"{"status":"completed","output":[{"type":"reasoning","id":"r1","encrypted_content":"x9"},{"type":"function_call","call_id":"c1","name":"browser_look","arguments":"{\"screenshot\":true}"}]}"#
            ))
        #expect(reply.calls.map(\.id) == ["c1"])
        c.answer([("c1", Self.picture)])
        let sent = c.body.jsonText
        #expect(sent.contains(#""encrypted_content":"x9""#))
        #expect(sent.contains(#""image_url":"data:image/png;base64,AQID","type":"input_image""#))
        #expect(sent.contains(#""call_id":"c1","output""#))
    }

    // Validates: FR-1810
    @Test func chatCompletionsKeepTheReasoningAndPutPicturesAfterEveryAnswer() {
        var c = Self.chat("kimi-k3.1-pro")
        let reply = c.read(
            Self.json(
                #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"refusal":null,"reasoning_content":"hm","tool_calls":[{"id":"a","type":"function","extra_content":{"google":{"thought_signature":"g1"}},"function":{"name":"browser_look","arguments":"{\"screenshot\":true}"}},{"id":"b","type":"function","function":{"name":"browser_look","arguments":""}}]}}]}"#
            ))
        #expect(reply.calls.map(\.id) == ["a", "b"])
        #expect(reply.calls[1].arguments == .object([:]))
        c.answer([("a", Self.picture), ("b", .text("the page"))])
        guard case .array(let m)? = c.body["messages"] else { return #expect(Bool(false)) }
        #expect(m.map { $0["role"]?.stringValue } == ["system", "user", "assistant", "tool", "tool", "user"])
        #expect(m[2]["reasoning_content"] == .string("hm"))
        #expect(m[2]["refusal"] == nil, "an empty field isn't sent back")
        #expect(m[2].jsonText.contains("g1"), "a thought signature goes back where it came")
        #expect(m[5].jsonText.contains("data:image/png;base64,AQID"))
    }

    /// An answer cut off or refused is never acted on.
    // Validates: FR-1811
    @Test func anAnswerCutOffOrRefusedRunsNothing() {
        for (id, body) in [
            (
                "claude-opus-5-6",
                #"{"stop_reason":"max_tokens","content":[{"type":"tool_use","id":"t","name":"browser_act","input":{}}]}"#
            ),
            ("claude-opus-5-6", #"{"stop_reason":"refusal","content":[]}"#),
            (
                "gpt-6-luna",
                #"{"status":"incomplete","output":[{"type":"function_call","call_id":"c","name":"browser_act","arguments":"{}"}]}"#
            ),
            (
                "glm-5.4",
                #"{"choices":[{"finish_reason":"length","message":{"tool_calls":[{"id":"a","function":{"name":"browser_act","arguments":"{}"}}]}}]}"#
            ),
            (
                "deepseek-flash",
                #"{"choices":[{"finish_reason":"interrupted","message":{"tool_calls":[{"id":"a","function":{"name":"browser_act","arguments":"{}"}}]}}]}"#
            ),
            ("glm-5.4", "not json"),
        ] {
            var c = Self.chat(id)
            let r = c.read(Self.json(body))
            #expect(r.problem != nil && r.calls.isEmpty, "\(id): \(body)")
        }
    }

    // Validates: FR-1811
    @Test func aBusyCompanyIsAskedAgainAndARefusedKeyIsNotShown() async throws {
        let asked = Locked(0)
        let busy = ModelSender(
            send: { _ in
                asked.mutate { $0 += 1 }
                return asked.value < 3 ? (Data(), 429, nil) : (Data("ok".utf8), 200, nil)
            }, pause: { _ in })
        let request = URLRequest(url: ModelProvider.glm.endpoint)
        #expect(try await busy.answer(request, key: "k-123", provider: .glm) == Data("ok".utf8))
        let refused = ModelSender(send: { _ in (Data("bad key k-123".utf8), 401, nil) }, pause: { _ in })
        await #expect {
            try await refused.answer(request, key: "k-123", provider: .glm)
        } throws: { e in
            let said = (e as? ModelSender.Failed)?.message ?? ""
            return said.contains("refused the API key") && !said.contains("k-123")
        }
    }

    /// Wherever a company quotes the key, Claude doesn't get it, not even half.
    // Validates: FR-1802, FR-1811
    @Test func aQuotedKeyIsNeverPassedOn() async throws {
        let key = "test-key"
        for before in 270...310 {
            let body = String(repeating: "x", count: before) + key
            let sender = ModelSender(send: { _ in (Data(body.utf8), 400, nil) }, pause: { _ in })
            await #expect {
                try await sender.answer(URLRequest(url: ModelProvider.glm.endpoint), key: key, provider: .glm)
            } throws: { e in
                let said = (e as? ModelSender.Failed)?.message ?? key
                return !said.contains("xt")
            }
        }
        var c = Self.chat("glm-5.4")
        let problem = c.read(Self.json(#"{"error":{"message":"bad key test-key"}}"#)).problem
        #expect(problem?.contains("bad key") == true && problem?.contains(key) == false)
    }

    // Validates: FR-1811
    @Test func aCompanyThatStaysBusyIsAskedThreeTimes() async {
        let asked = Locked(0)
        let busy = ModelSender(
            send: { _ in
                asked.mutate { $0 += 1 }
                return (Data(), 503, nil)
            }, pause: { _ in })
        await #expect(throws: ModelSender.Failed.self) {
            try await busy.answer(URLRequest(url: ModelProvider.qwen.endpoint), key: "k", provider: .qwen)
        }
        #expect(asked.value == 3)
    }

    /// Each company's key goes to its own address.
    // Validates: FR-1802
    @Test func aKeyGoesOnlyToItsOwnCompany() throws {
        let hosts: [ModelProvider: String] = [
            .openai: "api.openai.com", .anthropic: "api.anthropic.com",
            .gemini: "generativelanguage.googleapis.com", .deepseek: "api.deepseek.com",
            .minimax: "api.minimax.io", .kimi: "api.moonshot.ai", .qwen: "dashscope-intl.aliyuncs.com",
            .glm: "api.z.ai",
        ]
        for m in TaskModel.all {
            #expect(try Self.chat(m.id).request().url?.host() == hosts[m.provider], "\(m.id)")
        }
    }

    @Test func absurdTokenCountsDontCrash() {
        var c = Self.chat("glm-5.4")
        let r = c.read(
            Self.json(
                #"{"choices":[{"message":{"content":"hi"}}],"usage":{"prompt_tokens":9e300,"completion_tokens":-5}}"#))
        #expect(r.tokensIn == 1_000_000_000_000 && r.tokensOut == 0)
    }

    // Validates: FR-1802
    @Test func theChoiceIsInSettingsAndTheKeyInTheKeychain() throws {
        let name = "browser-task-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let vault = MemoryVault()
        let s = TaskModelSettings(vault: vault, defaults: defaults)
        #expect(s.ready == nil)
        s.model = Self.model("glm-5.4")
        #expect(s.ready == nil, "no key yet")
        try s.setKey("k-123", .glm)
        #expect(s.ready?.key == "k-123" && s.ready?.model.id == "glm-5.4")
        #expect(!defaults.dictionaryRepresentation().values.contains { "\($0)".contains("k-123") })
        #expect(TaskModelSettings(vault: vault, defaults: defaults).ready?.key == "k-123", "after a restart")
        s.model = Self.model("gpt-6-luna")
        #expect(s.ready == nil, "each company has its own key")
        s.removeAll()
        #expect(vault.items.isEmpty && s.model == nil)
    }
}
