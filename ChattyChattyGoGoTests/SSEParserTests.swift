import XCTest
@testable import ChattyChattyGoGo

final class SSEParserTests: XCTestCase {
    func testOpenAIChatDelta() {
        var parser = SSEParser(family: .openAIChat)
        let line = "data: {\"choices\":[{\"delta\":{\"content\":\"Hello\"}}]}"
        guard case .content(let text) = parser.consume(line: line).first else {
            return XCTFail("expected content chunk")
        }
        XCTAssertEqual(text, "Hello")
    }

    func testOpenAIChatDoneMarker() {
        var parser = SSEParser(family: .openAIChat)
        XCTAssertTrue(parser.consume(line: "data: [DONE]").isEmpty)
        XCTAssertTrue(parser.isFinished)
    }

    func testOpenAIChatReasoningIsSeparated() {
        var parser = SSEParser(family: .openAIChat)
        let line = "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"thinking\"}}]}"
        guard case .reasoning(let text) = parser.consume(line: line).first else {
            return XCTFail("expected reasoning chunk")
        }
        XCTAssertEqual(text, "thinking")
    }

    func testOpenAIResponsesDelta() {
        var parser = SSEParser(family: .openAIResponses)
        XCTAssertTrue(parser.consume(line: "event: response.output_text.delta").isEmpty)
        let line = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hi\"}"
        guard case .content(let text) = parser.consume(line: line).first else {
            return XCTFail("expected content chunk")
        }
        XCTAssertEqual(text, "Hi")
    }

    func testAnthropicContentBlockDelta() {
        var parser = SSEParser(family: .anthropic)
        let line = "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"Bonjour\"}}"
        guard case .content(let text) = parser.consume(line: line).first else {
            return XCTFail("expected content chunk")
        }
        XCTAssertEqual(text, "Bonjour")
    }

    func testAnthropicThinkingDelta() {
        var parser = SSEParser(family: .anthropic)
        let line = "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"hmm\"}}"
        guard case .reasoning(let text) = parser.consume(line: line).first else {
            return XCTFail("expected reasoning chunk")
        }
        XCTAssertEqual(text, "hmm")
    }

    func testAnthropicMessageStop() {
        var parser = SSEParser(family: .anthropic)
        XCTAssertTrue(parser.consume(line: "data: {\"type\":\"message_stop\"}").isEmpty)
        XCTAssertTrue(parser.isFinished)
    }

    func testGoogleCandidateText() {
        var parser = SSEParser(family: .google)
        let line = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Ciao\"}]}}]}"
        guard case .content(let text) = parser.consume(line: line).first else {
            return XCTFail("expected content chunk")
        }
        XCTAssertEqual(text, "Ciao")
    }

    func testGoogleThoughtPartIsReasoning() {
        var parser = SSEParser(family: .google)
        let line = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"pondering\",\"thought\":true}]}}]}"
        guard case .reasoning(let text) = parser.consume(line: line).first else {
            return XCTFail("expected reasoning chunk")
        }
        XCTAssertEqual(text, "pondering")
    }

    func testCommentsAndUnknownFieldsAreIgnored() {
        var parser = SSEParser(family: .openAIChat)
        XCTAssertTrue(parser.consume(line: ": keep-alive").isEmpty)
        XCTAssertTrue(parser.consume(line: "id: 42").isEmpty)
        XCTAssertTrue(parser.consume(line: "").isEmpty)
    }

    func testMalformedPayloadIsIgnored() {
        var parser = SSEParser(family: .openAIChat)
        XCTAssertTrue(parser.consume(line: "data: {not json").isEmpty)
    }

    func testOpenAIChatParsesStreamedFunctionCallArguments() {
        var parser = SSEParser(family: .openAIChat)
        let first = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-1","type":"function","function":{"name":"calculator","arguments":"{\"expression\":\"2"}}]}}]}"#
        let second = #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"*3\"}"}}]},"finish_reason":"tool_calls"}]}"#
        XCTAssertTrue(parser.consume(line: first).isEmpty)
        guard case .toolCalls(let calls, _) = parser.consume(line: second).first else {
            return XCTFail("expected completed function call")
        }
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].id, "call-1")
        XCTAssertEqual(calls[0].name, "calculator")
        XCTAssertEqual(calls[0].arguments, #"{"expression":"2*3"}"#)
        XCTAssertFalse(parser.isFinished, "the stream may still report token usage before [DONE]")
        XCTAssertTrue(parser.consume(line: "data: [DONE]").isEmpty)
        XCTAssertTrue(parser.isFinished)
    }

    func testOpenAIResponsesExtractsFunctionCallsAndUsage() {
        var parser = SSEParser(family: .openAIResponses)
        let line = #"data: {"type":"response.completed","response":{"output":[{"type":"function_call","call_id":"call-2","name":"calculator","arguments":"{\"expression\":\"4+5\"}"}],"usage":{"input_tokens":12,"output_tokens":3}}}"#
        guard case .toolCalls(let calls, let usage) = parser.consume(line: line).first else {
            return XCTFail("expected Responses function call")
        }
        XCTAssertEqual(calls.first?.id, "call-2")
        XCTAssertEqual(calls.first?.name, "calculator")
        XCTAssertEqual(calls.first?.arguments, #"{"expression":"4+5"}"#)
        XCTAssertEqual(usage?.inputTokens, 12)
        XCTAssertTrue(parser.isFinished)
    }

    func testGoogleParsesFunctionCallParts() {
        var parser = SSEParser(family: .google)
        let line = #"data: {"usageMetadata":{"promptTokenCount":8,"candidatesTokenCount":2},"candidates":[{"content":{"parts":[{"functionCall":{"name":"calculator","args":{"expression":"6*7"}}}]},"finishReason":"STOP"}]}"#
        guard case .toolCalls(let calls, let usage) = parser.consume(line: line).first else {
            return XCTFail("expected Gemini function call")
        }
        XCTAssertEqual(calls.first?.name, "calculator")
        XCTAssertEqual(calls.first?.arguments, #"{"expression":"6*7"}"#)
        XCTAssertEqual(usage?.inputTokens, 8)
        XCTAssertTrue(parser.isFinished)
    }

    // MARK: - Multi-payload chunks and provider failures

    func testOpenAIChatChunkWithReasoningContentAndUsageYieldsAll() {
        var parser = SSEParser(family: .openAIChat)
        let line = #"data: {"choices":[{"delta":{"reasoning_content":"hmm","content":"Answer"}}],"usage":{"prompt_tokens":10,"completion_tokens":2}}"#
        let events = parser.consume(line: line)
        XCTAssertEqual(events.count, 3)
        guard case .usage = events[0], case .reasoning(let reasoning) = events[1], case .content(let text) = events[2] else {
            return XCTFail("expected usage, reasoning and content events, got \(events)")
        }
        XCTAssertEqual(reasoning, "hmm")
        XCTAssertEqual(text, "Answer")
    }

    func testGoogleChunkWithTextAndUsageYieldsBoth() {
        var parser = SSEParser(family: .google)
        let line = #"data: {"usageMetadata":{"promptTokenCount":8,"candidatesTokenCount":2},"candidates":[{"content":{"parts":[{"text":"Hello"}]}}]}"#
        let events = parser.consume(line: line)
        XCTAssertEqual(events.count, 2)
        guard case .content(let text) = events[0], case .usage(let usage) = events[1] else {
            return XCTFail("expected content then usage, got \(events)")
        }
        XCTAssertEqual(text, "Hello")
        XCTAssertEqual(usage.inputTokens, 8)
    }

    func testResponsesFunctionCallArgumentsDeltaIsNotChatText() {
        var parser = SSEParser(family: .openAIResponses)
        let line = #"data: {"type":"response.function_call_arguments.delta","delta":"{\"expression\":\"2\"}"}"#
        XCTAssertTrue(parser.consume(line: line).isEmpty)
    }

    func testResponsesFailedEventSurfacesFailure() {
        var parser = SSEParser(family: .openAIResponses)
        let line = #"data: {"type":"response.failed","response":{"error":{"message":"provider exploded"}}}"#
        guard case .failure(let message) = parser.consume(line: line).first else {
            return XCTFail("expected failure event")
        }
        XCTAssertEqual(message, "provider exploded")
        XCTAssertTrue(parser.isFinished)
    }

    func testAnthropicErrorEventSurfacesFailure() {
        var parser = SSEParser(family: .anthropic)
        let line = #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#
        guard case .failure(let message) = parser.consume(line: line).first else {
            return XCTFail("expected failure event")
        }
        XCTAssertEqual(message, "Overloaded")
    }

    func testGoogleBlockedPromptSurfacesFailure() {
        var parser = SSEParser(family: .google)
        let line = #"data: {"promptFeedback":{"blockReason":"SAFETY"}}"#
        guard case .failure(let message) = parser.consume(line: line).first else {
            return XCTFail("expected failure event")
        }
        XCTAssertTrue(message.contains("SAFETY"))
    }
}
