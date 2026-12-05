import Foundation

extension ModelInfo {
    /// Roughly how many tokens a string takes, using the usual characters-per-token rule.
    static func estimateTokens(in text: String) -> Int {
        Int((Double(text.count) / 4).rounded(.up))
    }
}

extension ModelCatalog {
    /// Context window of each model, in tokens, where OpenCode publishes one.
    ///
    /// Models without a published figure get `defaultLimit`, which is deliberately low:
    /// an over-long request is trimmed, an over-limit one is rejected by the provider.
    static let contextLimits: [String: Int] = [
        "grok-4.7": 200_000,
        "gpt-6-luna": 272_000,
        "gpt-5.6-luna": 272_000,
        "claude-haiku-5-5": 100_000,
        "qwen3.7-plus": 256_000,
        "gemini-4-argon-contributor": 1_000_000
    ]

    /// Assumed context window when the model has no published figure.
    static let defaultContextLimit = 64_000

    /// The context window to assume for a model.
    static func contextLimit(for modelID: String) -> Int {
        contextLimits[modelID] ?? defaultContextLimit
    }
}

/// Decides which part of a conversation is sent to the model.
enum ContextWindow {
    /// Tokens reserved for the answer, so the request does not fill the window.
    static let outputReserve = 4_096
    /// Never trim below this many messages, even if the window is full.
    static let minimumKeptMessages = 4

    struct Result: Sendable, Equatable {
        let kept: [WireMessage]
        let trimmed: Int
        /// Rough token count of the request that would actually be sent.
        let estimatedTokens: Int
    }

    /// Keeps the newest messages that fit the model's context window.
    ///
    /// The system prompt is not part of the list; the caller sends it separately and it
    /// is accounted for here.
    static func fit(
        _ messages: [WireMessage],
        systemPrompt: String?,
        modelID: String,
        additionalTokens: Int = 0
    ) -> Result {
        let budget = max(1_000, ModelCatalog.contextLimit(for: modelID) - outputReserve)
        var used = ModelInfo.estimateTokens(in: systemPrompt ?? "") + max(0, additionalTokens)

        var kept: [WireMessage] = []
        var index = messages.count - 1
        while index >= 0 {
            let message = messages[index]
            let cost = estimate(message) + 8
            if used + cost > budget, kept.count >= minimumKeptMessages {
                break
            }
            kept.append(message)
            used += cost
            index -= 1
        }
        kept.reverse()

        return Result(
            kept: kept,
            trimmed: index + 1,
            estimatedTokens: used
        )
    }

    /// Rough token cost of one wire message: its text, tool-call payloads, and
    /// attachments (extracted document text, or base64 media at ~4 chars/token).
    private static func estimate(_ message: WireMessage) -> Int {
        var characters = message.content.count
        characters += message.toolCallID?.count ?? 0
        characters += message.toolName?.count ?? 0
        for call in message.toolCalls {
            characters += call.name.count + call.arguments.count
        }
        for attachment in message.attachments {
            switch attachment {
            case .document(let text):
                characters += text.count
            case .image(_, let base64), .video(_, let base64), .audio(_, let base64):
                characters += base64.count
            }
        }
        return Int((Double(characters) / 4).rounded(.up))
    }
}
