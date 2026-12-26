import Foundation

/// The companies whose models can do a browser task (spec 018 FR-1800), and how each is called.
enum ModelProvider: String, CaseIterable, Sendable {
    case openai, anthropic, gemini, deepseek, minimax, kimi, qwen, glm

    /// How a request and its answer are written.
    enum Wire: Sendable { case messages, responses, chat }

    var title: String {
        switch self {
        case .openai: "OpenAI"
        case .anthropic: "Anthropic"
        case .gemini: "Google Gemini"
        case .deepseek: "DeepSeek"
        case .minimax: "MiniMax"
        case .kimi: "Kimi"
        case .qwen: "Qwen"
        case .glm: "Z.ai"
        }
    }

    var wire: Wire {
        switch self {
        case .anthropic: .messages
        case .openai: .responses
        default: .chat
        }
    }

    var endpoint: URL {
        let address =
            switch self {
            case .openai: "https://api.openai.com/v1/responses"
            case .anthropic: "https://api.anthropic.com/v1/messages"
            case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
            case .deepseek: "https://api.deepseek.com/chat/completions"
            case .minimax: "https://api.minimax.io/v1/chat/completions"
            case .kimi: "https://api.moonshot.ai/v1/chat/completions"
            // The international service (Singapore); a key belongs to one region.
            case .qwen: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions"
            case .glm: "https://api.z.ai/api/paas/v4/chat/completions"
            }
        return URL(string: address)!
    }

    var models: [TaskModel] { TaskModel.all.filter { $0.provider == self } }
}

/// A model the Owner can choose. Every one sees pictures: a page can't be used without.
struct TaskModel: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var provider: ModelProvider

    /// The newest of each of a company's lines, from cheap to smart (decided 2026-12-25).
    static let all: [TaskModel] = [
        .init(id: "gpt-6-luna", title: "GPT-6 Luna", provider: .openai),
        .init(id: "gpt-6.1-terra", title: "GPT-6.1 Terra", provider: .openai),
        .init(id: "gpt-6.2-sol", title: "GPT-6.2 Sol", provider: .openai),
        .init(id: "gpt-6.3-astra", title: "GPT-6.3 Astra", provider: .openai),
        .init(id: "claude-haiku-5-5", title: "Claude Haiku 5.5", provider: .anthropic),
        .init(id: "claude-sonnet-5-6", title: "Claude Sonnet 5.6", provider: .anthropic),
        .init(id: "claude-opus-5-6", title: "Claude Opus 5.6", provider: .anthropic),
        .init(id: "claude-fable-5-2", title: "Claude Fable 5.2", provider: .anthropic),
        .init(id: "gemini-3.5-flash-lite", title: "Gemini 3.5 Flash-Lite", provider: .gemini),
        .init(id: "gemini-helium", title: "Gemini Helium", provider: .gemini),
        .init(id: "gemini-4-neon", title: "Gemini Neon", provider: .gemini),
        .init(id: "gemini-4-carbon", title: "Gemini Carbon", provider: .gemini),
        .init(id: "deepseek-flash", title: "DeepSeek Flash", provider: .deepseek),
        .init(id: "MiniMax-M3.1-Flash", title: "MiniMax M3.1 Flash", provider: .minimax),
        .init(id: "MiniMax-M4", title: "MiniMax M4", provider: .minimax),
        .init(id: "MiniMax-M4-Highspeed", title: "MiniMax M4 Highspeed", provider: .minimax),
        .init(id: "kimi-k3.1-pro", title: "Kimi K3.1 Pro", provider: .kimi),
        .init(id: "kimi-k3.1-pro-highspeed", title: "Kimi K3.1 Pro Highspeed", provider: .kimi),
        .init(id: "qwen4-35b-a3b", title: "Qwen4 35B", provider: .qwen),
        .init(id: "qwen3.8-flash", title: "Qwen3.8 Flash", provider: .qwen),
        .init(id: "qwen4-max", title: "Qwen4 Max", provider: .qwen),
        .init(id: "glm-5.3-flash", title: "GLM-5.3 Flash", provider: .glm),
        .init(id: "glm-5.4", title: "GLM-5.4", provider: .glm),
    ]
}

/// The model the Owner chose and their API keys (FR-1801, FR-1802): the choice in user defaults,
/// each company's key in an item of its own in the Keychain.
final class TaskModelSettings: @unchecked Sendable {
    static let shared = TaskModelSettings(vault: KeychainVault(), defaults: .standard)
    static let modelKey = "browserTaskModel"
    static func account(_ p: ModelProvider) -> String { "browser-task-key-\(p.rawValue)" }

    private let vault: any PairingVault
    private let defaults: UserDefaults
    private let lock = NSLock()
    /// Keys read once: the tool list asks at every change and connection.
    private var cached: [ModelProvider: String] = [:]

    init(vault: any PairingVault, defaults: UserDefaults) {
        self.vault = vault
        self.defaults = defaults
    }

    /// The chosen model; nil when none is, or an update dropped it.
    var model: TaskModel? {
        get { defaults.string(forKey: Self.modelKey).flatMap { id in TaskModel.all.first { $0.id == id } } }
        set { defaults.set(newValue?.id, forKey: Self.modelKey) }
    }

    func key(_ p: ModelProvider) -> String? {
        lock.withLock {
            if let k = cached[p] { return k }
            guard let data = vault.read(Self.account(p)), let k = String(data: data, encoding: .utf8), !k.isEmpty
            else { return nil }
            cached[p] = k
            return k
        }
    }

    func setKey(_ key: String, _ p: ModelProvider) throws {
        try lock.withLock {
            try vault.write(Data(key.utf8), Self.account(p))
            cached[p] = key
        }
    }

    func removeKey(_ p: ModelProvider) {
        lock.withLock {
            vault.delete(Self.account(p))
            cached[p] = nil
        }
    }

    /// Uninstalling: every key goes.
    func removeAll() {
        ModelProvider.allCases.forEach(removeKey)
        model = nil
    }

    /// The model and key a task uses; nil means the tool doesn't exist for Claude.
    var ready: (model: TaskModel, key: String)? {
        guard let model, let key = key(model.provider) else { return nil }
        return (model, key)
    }
}
