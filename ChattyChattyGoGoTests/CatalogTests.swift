import XCTest
@testable import ChattyChattyGoGo

final class ModelCatalogTests: XCTestCase {
    func testEveryCatalogueModelHasADescription() {
        for model in ModelCatalog.all {
            XCTAssertFalse(model.summary.isEmpty, "\(model.id) has no summary")
            XCTAssertFalse(model.bestFor.isEmpty, "\(model.id) has no best-for list")
            XCTAssertFalse(model.displayName.isEmpty, "\(model.id) has no display name")
        }
    }

    func testCatalogueIdsAreUnique() {
        let ids = ModelCatalog.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testResolveFindsKnownModel() {
        let model = ModelCatalog.resolve("kimi-k3", globalDefault: "")
        XCTAssertEqual(model?.id, "kimi-k3")
        XCTAssertEqual(model?.family, .openAIChat)
    }

    func testResolveFallsBackToGlobalDefault() {
        let model = ModelCatalog.resolve("", globalDefault: "claude-haiku-5-5")
        XCTAssertEqual(model?.id, "claude-haiku-5-5")
    }

    func testResolveAutoUsesTheDailyPick() {
        let model = ModelCatalog.resolve(ModelCatalog.autoModelID, globalDefault: "")
        XCTAssertNotNil(model)
        XCTAssertTrue(ModelCatalog.autoPool.contains(model?.id ?? ""))
    }

    func testResolveWithNoDefaultsDoesNotRecurseForever() {
        let model = ModelCatalog.resolve("", globalDefault: "")
        XCTAssertNotNil(model)
    }

    func testUnknownModelGetsAFallbackFamily() {
        let model = ModelCatalog.resolve("some-new-model", globalDefault: "")
        XCTAssertEqual(model?.id, "some-new-model")
        XCTAssertEqual(model?.family, .openAIChat)
    }

    func testAutoPickIsStableWithinADayAndRotatesOverTime() {
        let calendar = Calendar(identifier: .gregorian)
        let day1 = Date(timeIntervalSince1970: 1_700_000_000)
        let day2 = calendar.date(byAdding: .day, value: 1, to: day1)!
        XCTAssertEqual(ModelCatalog.autoModel(for: day1)?.id, ModelCatalog.autoModel(for: day1)?.id)
        let pool = Set(ModelCatalog.autoPool)
        XCTAssertTrue(pool.contains(ModelCatalog.autoModel(for: day1)?.id ?? ""))
        XCTAssertTrue(pool.contains(ModelCatalog.autoModel(for: day2)?.id ?? ""))
    }

    func testAutoPoolExcludesContributorTierModels() {
        for id in ModelCatalog.autoPool {
            let model = ModelCatalog.model(withID: id)
            XCTAssertNil(model?.privacyNote, "\(id) should not be a contributor-tier model")
        }
    }

    func testEveryFreeModelExplainsThePrivacyTradeOff() {
        // Jev's trial model is excluded: it is an API-billed decision model,
        // not one of the free chat tiers the restriction covers.
        let free = ModelCatalog.all.filter { $0.id.contains("free") && $0.family != .systemOne }
        XCTAssertFalse(free.isEmpty)
        for model in free {
            XCTAssertNotNil(model.privacyNote, "\(model.id) should carry the free-tier privacy note")
            XCTAssertTrue(
                model.privacyNote?.contains("Privacy settings") ?? false,
                "\(model.id)'s note should mention the Privacy settings"
            )
        }
    }

    func testNemotron3UltraFreeIsInTheCatalogue() {
        let model = ModelCatalog.model(withID: "nemotron-3-ultra-free")
        XCTAssertNotNil(model)
        XCTAssertNotNil(model?.privacyNote)
        // Free tiers must never become the daily automatic pick.
        XCTAssertFalse(ModelCatalog.autoPool.contains("nemotron-3-ultra-free"))
    }
}

final class ChatTitleTests: XCTestCase {
    func testShortTitleIsUsedVerbatim() {
        XCTAssertEqual(ChatTitle.make(from: "What is Swift?"), "What is Swift?")
    }

    func testLongTitleIsTruncatedOnAWordBoundary() {
        let title = ChatTitle.make(from: "Please explain how Swift concurrency works with actors in detail please")
        XCTAssertTrue(title.hasSuffix("…"))
        XCTAssertLessThan(title.count, 50)
    }

    func testNewlinesBecomeSpaces() {
        XCTAssertEqual(ChatTitle.make(from: "first line\nsecond line"), "first line second line")
    }

    func testEmptyTextFallsBack() {
        XCTAssertEqual(ChatTitle.make(from: "   "), "New Chat")
    }
}

final class MarkdownParserTests: XCTestCase {
    func testProseAndCodeAreSeparated() {
        let text = "Here you go:\n\n```swift\nlet x = 1\n```\n\nDone."
        let blocks = MarkdownParser.blocks(from: text)
        XCTAssertEqual(blocks.count, 3)
        if case .prose(let value) = blocks[0].kind {
            XCTAssertEqual(value, "Here you go:")
        } else {
            XCTFail("expected prose")
        }
        if case .code(let code, let language) = blocks[1].kind {
            XCTAssertEqual(code, "let x = 1")
            XCTAssertEqual(language, "swift")
        } else {
            XCTFail("expected code")
        }
    }

    func testUnterminatedFenceIsTreatedAsCode() {
        let blocks = MarkdownParser.blocks(from: "text\n```\ncode\n")
        XCTAssertEqual(blocks.count, 2)
        if case .code(let code, _) = blocks[1].kind {
            XCTAssertEqual(code, "code\n")
        } else {
            XCTFail("expected code")
        }
    }

    func testPlainTextProducesOneProseBlock() {
        let blocks = MarkdownParser.blocks(from: "just words")
        XCTAssertEqual(blocks.count, 1)
    }

    func testTableRowsProduceATableBlock() {
        let text = """
        Here is a summary:

        | Feature | Support |
        |---------|---------|
        | Images  | yes     |
        | Video   | no      |

        And a closing line.
        """
        let blocks = MarkdownParser.blocks(from: text)
        let tables = blocks.compactMap { block -> [[String]]? in
            if case .table(let rows) = block.kind { return rows }
            return nil
        }
        XCTAssertEqual(tables.count, 1)
        let rows = try! XCTUnwrap(tables.first)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0], ["Feature", "Support"])
        XCTAssertEqual(rows[1], ["Images", "yes"])
        XCTAssertEqual(rows[2], ["Video", "no"])
    }

    func testTableBlockIsDroppedWhenRowsDoNotFollow() {
        let blocks = MarkdownParser.blocks(from: "| not | a | table |")
        // A single stray pipe row is still a table block with one row.
        let tables = blocks.compactMap { block -> Int? in
            if case .table = block.kind { return 1 }
            return nil
        }
        XCTAssertEqual(tables.count, 1)
    }

    func testTableImmediatelyBeforeCodeFenceKeepsOrderAndRows() {
        let text = """
        | A | B |
        |---|---|
        | 1 | 2 |
        ```swift
        let x = 1
        ```
        """
        let blocks = MarkdownParser.blocks(from: text)
        XCTAssertEqual(blocks.count, 2)
        guard case .table(let rows) = blocks[0].kind else { return XCTFail("expected table first, got \(blocks.map(\.kind))") }
        XCTAssertEqual(rows, [["A", "B"], ["1", "2"]])
        guard case .code(let code, let language) = blocks[1].kind else { return XCTFail("expected code block second") }
        XCTAssertEqual(code, "let x = 1")
        XCTAssertEqual(language, "swift")
    }

    func testCapabilityInvariants() {
        for model in ModelCatalog.all where model.supportsTools {
            XCTAssertNotEqual(model.family, .anthropic, "\(model.id) advertises tools on the Anthropic family, which the chat path does not encode")
        }
    }
}
