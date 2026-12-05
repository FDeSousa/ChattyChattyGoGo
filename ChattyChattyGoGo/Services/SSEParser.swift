import Foundation

/// Incremental parser for the server-sent-event streams returned by the OpenCode Go gateway.
///
/// The gateway exposes four provider dialects; each one frames its deltas and its token
/// usage differently, so the parser is aware of which family the stream belongs to.
///
/// One chunk can carry several payloads at once (text *and* usage, reasoning *and* a
/// finished tool call), so `consume(line:)` returns every event that chunk produced.
/// Providers can also report failures inside an HTTP 200 stream (`response.failed`,
/// Anthropic `error`, a blocked Gemini prompt); those arrive as `.failure` events so
/// the caller can surface them as errors instead of an empty "successful" answer.
struct SSEParser {
    private struct PartialFunctionCall {
        var id = ""
        var name = ""
        var arguments = ""
    }

    let family: APIFamily
    private var eventName: String?
    private var openAIToolCalls: [Int: PartialFunctionCall] = [:]
    private var openAIToolCallsEmitted = false
    private(set) var isFinished = false

    init(family: APIFamily) {
        self.family = family
    }

    /// Feed one raw line of the event stream. Returns every event the line carried.
    mutating func consume(line: String) -> [StreamEvent] {
        if line.isEmpty {
            eventName = nil
            return []
        }
        if line.hasPrefix(":") { return [] } // comment / keep-alive

        guard let separator = line.firstIndex(of: ":") else { return [] }
        let field = String(line[line.startIndex..<separator])
        var value = String(line[line.index(after: separator)...])
        if value.hasPrefix(" ") { value.removeFirst() }

        switch field {
        case "event":
            eventName = value
            return []
        case "data":
            return handle(data: value)
        default:
            return []
        }
    }

    private mutating func handle(data payload: String) -> [StreamEvent] {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [] }
        if trimmed == "[DONE]" {
            isFinished = true
            let calls = openAIToolCallsEmitted ? [] : finalizedOpenAIToolCalls()
            if !calls.isEmpty { return [.toolCalls(calls)] }
            return []
        }
        guard let data = trimmed.data(using: .utf8) else { return [] }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }

        switch family {
        case .openAIChat:
            return openAIChatEvents(object)
        case .openAIResponses:
            return openAIResponsesEvents(object)
        case .anthropic:
            return anthropicEvents(object)
        case .google:
            return googleEvents(object)
        case .systemOne:
            // Jev never streams; the chat path never reaches this parser.
            return []
        }
    }

    // MARK: - OpenAI chat completions

    private mutating func openAIChatEvents(_ object: [String: Any]) -> [StreamEvent] {
        var events: [StreamEvent] = []
        // The usage block usually arrives in its own chunk, with no choices,
        // but a chunk can carry both, so collect instead of returning early.
        if let usage = openAIUsage(object["usage"] as? [String: Any]) {
            events.append(.usage(usage))
        }
        guard let choices = object["choices"] as? [[String: Any]], let choice = choices.first else {
            return events
        }
        if let delta = choice["delta"] as? [String: Any],
           let toolDeltas = delta["tool_calls"] as? [[String: Any]] {
            for toolDelta in toolDeltas {
                let index = (toolDelta["index"] as? NSNumber)?.intValue ?? openAIToolCalls.count
                var partial = openAIToolCalls[index] ?? PartialFunctionCall()
                if let id = toolDelta["id"] as? String, !id.isEmpty { partial.id = id }
                if let function = toolDelta["function"] as? [String: Any] {
                    if let name = function["name"] as? String { partial.name += name }
                    if let arguments = function["arguments"] as? String { partial.arguments += arguments }
                }
                openAIToolCalls[index] = partial
            }
        }
        if let delta = choice["delta"] as? [String: Any] {
            if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty {
                events.append(.reasoning(reasoning))
            }
            if let text = delta["content"] as? String, !text.isEmpty {
                events.append(.content(text))
            }
            if let parts = delta["content"] as? [[String: Any]] {
                let text = parts.compactMap { $0["text"] as? String }.joined()
                if !text.isEmpty { events.append(.content(text)) }
            }
        }
        if (choice["finish_reason"] as? String) == "tool_calls" {
            let calls = finalizedOpenAIToolCalls()
            if !calls.isEmpty {
                openAIToolCallsEmitted = true
                events.append(.toolCalls(calls))
            }
        }
        return events
    }

    private func finalizedOpenAIToolCalls() -> [FunctionToolCall] {
        openAIToolCalls.keys.sorted().compactMap { index in
            guard let call = openAIToolCalls[index], !call.name.isEmpty else { return nil }
            return FunctionToolCall(
                id: call.id.isEmpty ? "call_\(index)" : call.id,
                name: call.name,
                arguments: call.arguments.isEmpty ? "{}" : call.arguments
            )
        }
    }

    private func openAIUsage(_ usage: [String: Any]?) -> TokenUsage? {
        guard let usage else { return nil }
        let input = (usage["prompt_tokens"] as? NSNumber)?.intValue ?? 0
        let output = (usage["completion_tokens"] as? NSNumber)?.intValue ?? 0
        let cached = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? NSNumber
        return TokenUsage(inputTokens: input, outputTokens: output, cachedInputTokens: cached?.intValue ?? 0)
    }

    // MARK: - OpenAI responses

    private mutating func openAIResponsesEvents(_ object: [String: Any]) -> [StreamEvent] {
        let type = object["type"] as? String ?? eventName ?? ""
        switch type {
        case "response.output_text.delta":
            let text = object["delta"] as? String ?? ""
            return text.isEmpty ? [] : [.content(text)]
        case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
            let text = object["delta"] as? String ?? ""
            return text.isEmpty ? [] : [.reasoning(text)]
        case "response.completed":
            isFinished = true
            let response = object["response"] as? [String: Any] ?? [:]
            let output = response["output"] as? [[String: Any]] ?? []
            let calls = output.compactMap { item -> FunctionToolCall? in
                guard (item["type"] as? String) == "function_call",
                      let name = item["name"] as? String else { return nil }
                return FunctionToolCall(
                    id: item["call_id"] as? String ?? item["id"] as? String ?? UUID().uuidString,
                    name: name,
                    arguments: item["arguments"] as? String ?? "{}"
                )
            }
            var usageResult: TokenUsage?
            if let usage = response["usage"] as? [String: Any] {
                let input = (usage["input_tokens"] as? NSNumber)?.intValue ?? 0
                let output = (usage["output_tokens"] as? NSNumber)?.intValue ?? 0
                let cached = (usage["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? NSNumber
                usageResult = TokenUsage(inputTokens: input, outputTokens: output, cachedInputTokens: cached?.intValue ?? 0)
            }
            if !calls.isEmpty { return [.toolCalls(calls, usage: usageResult)] }
            if let usageResult { return [.usage(usageResult)] }
            return []
        case "response.failed":
            isFinished = true
            let response = object["response"] as? [String: Any] ?? [:]
            let error = response["error"] as? [String: Any] ?? object["error"] as? [String: Any] ?? [:]
            let message = (error["message"] as? String)
                ?? (error["code"] as? String)
                ?? "The provider failed to complete this response."
            return [.failure(message)]
        case "response.incomplete":
            isFinished = true
            let response = object["response"] as? [String: Any] ?? [:]
            let reason = (response["incomplete_details"] as? [String: Any])?["reason"] as? String
            let suffix = reason.map { " (\($0))" } ?? ""
            return [.failure("The provider stopped before finishing this response\(suffix).")]
        default:
            // Whitelist content-bearing events: `response.function_call_arguments.delta`
            // and friends must never leak into the chat text. Only a payload with no
            // type at all (some gateways omit it) is treated as a text delta.
            if type.isEmpty, let text = object["delta"] as? String, !text.isEmpty {
                return [.content(text)]
            }
            return []
        }
    }

    // MARK: - Anthropic messages

    private mutating func anthropicEvents(_ object: [String: Any]) -> [StreamEvent] {
        let type = object["type"] as? String ?? eventName ?? ""
        switch type {
        case "message_start":
            let usage = (object["message"] as? [String: Any])?["usage"] as? [String: Any]
            let input = (usage?["input_tokens"] as? NSNumber)?.intValue ?? 0
            let cached = (usage?["cache_read_input_tokens"] as? NSNumber)?.intValue ?? 0
            return [.usage(TokenUsage(inputTokens: input, outputTokens: 0, cachedInputTokens: cached))]
        case "content_block_delta":
            guard let delta = object["delta"] as? [String: Any] else { return [] }
            let deltaType = delta["type"] as? String ?? ""
            if deltaType == "thinking_delta", let thinking = delta["thinking"] as? String, !thinking.isEmpty {
                return [.reasoning(thinking)]
            }
            if deltaType == "signature_delta" { return [] }
            if let text = delta["text"] as? String, !text.isEmpty {
                return [.content(text)]
            }
            return []
        case "message_delta":
            let usage = object["usage"] as? [String: Any]
            let output = (usage?["output_tokens"] as? NSNumber)?.intValue ?? 0
            return [.usage(TokenUsage(inputTokens: 0, outputTokens: output, cachedInputTokens: 0))]
        case "message_stop":
            isFinished = true
            return []
        case "error":
            isFinished = true
            let error = object["error"] as? [String: Any] ?? [:]
            let message = (error["message"] as? String)
                ?? (error["type"] as? String)
                ?? "The provider reported an error."
            return [.failure(message)]
        default:
            return []
        }
    }

    // MARK: - Google Gemini

    private mutating func googleEvents(_ object: [String: Any]) -> [StreamEvent] {
        var usageResult: TokenUsage?
        if let metadata = object["usageMetadata"] as? [String: Any] {
            let input = (metadata["promptTokenCount"] as? NSNumber)?.intValue ?? 0
            let output = (metadata["candidatesTokenCount"] as? NSNumber)?.intValue ?? 0
            let cached = (metadata["cachedContentTokenCount"] as? NSNumber)?.intValue ?? 0
            usageResult = TokenUsage(inputTokens: input, outputTokens: output, cachedInputTokens: cached)
        }
        // A blocked prompt arrives with no candidates at all.
        if let feedback = object["promptFeedback"] as? [String: Any],
           let reason = feedback["blockReason"] as? String, !reason.isEmpty {
            isFinished = true
            return [.failure("The provider blocked this prompt (\(reason)).")]
        }
        guard let candidates = object["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            return usageResult.map { [.usage($0)] } ?? []
        }
        var text = ""
        var thought = ""
        var toolCalls: [FunctionToolCall] = []
        for part in parts {
            if let functionCall = part["functionCall"] as? [String: Any],
               let name = functionCall["name"] as? String {
                let arguments = functionCall["args"] as? [String: Any] ?? [:]
                let data = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])) ?? Data("{}".utf8)
                toolCalls.append(FunctionToolCall(
                    id: functionCall["id"] as? String ?? UUID().uuidString,
                    name: name,
                    arguments: String(data: data, encoding: .utf8) ?? "{}"
                ))
                continue
            }
            guard let value = part["text"] as? String, !value.isEmpty else { continue }
            if (part["thought"] as? Bool) == true {
                thought += value
            } else {
                text += value
            }
        }
        var events: [StreamEvent] = []
        if !thought.isEmpty { events.append(.reasoning(thought)) }
        if !text.isEmpty { events.append(.content(text)) }
        if !toolCalls.isEmpty {
            isFinished = true
            events.append(.toolCalls(toolCalls, usage: usageResult))
        } else if let usageResult {
            events.append(.usage(usageResult))
        }
        return events
    }
}
