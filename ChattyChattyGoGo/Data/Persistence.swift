import Foundation
import SwiftData

/// Builds the app's data store.
enum Persistence {
    static let schema = Schema([Conversation.self, Message.self, Attachment.self, JevTrial.self, JevRun.self, JevRunAnswer.self])

    enum LoadOutcome {
        case loaded(ModelContainer)
        case failed(String)
    }

    /// Opens the on-device store without any fallback.
    ///
    /// The schema grows as the app gains features, and a store written by an older
    /// build may not always be migratable. Falling back to a temporary store would
    /// silently discard everything the user writes into it, so failures are
    /// reported to the caller instead (the app shows a recovery screen).
    static func load() -> LoadOutcome {
        do {
            return .loaded(try ModelContainer(for: schema))
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Opens the store, crashing if it cannot be read. Kept for previews/tests
    /// and other call sites that cannot present a recovery UI.
    static func makeContainer() -> ModelContainer {
        switch load() {
        case .loaded(let container):
            return container
        case .failed(let message):
            fatalError("Could not open the conversation store: \(message)")
        }
    }
}
