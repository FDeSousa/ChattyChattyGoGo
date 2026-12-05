import SwiftData
import SwiftUI

@main
struct ChattyChattyGoGoApp: App {
    @State private var appState = AppState()
    @State private var container: ModelContainer?
    @State private var loadError: String?
    @State private var isLoadingStore = false

    var body: some Scene {
        WindowGroup {
            Group {
                if let container {
                    RootView()
                        .modelContainer(container)
                } else if let loadError {
                    PersistenceErrorView(message: loadError) {
                        loadStore()
                    }
                } else {
                    ProgressView("Opening your chats…")
                }
            }
            .environment(appState)
            .preferredColorScheme(appState.theme.colorScheme)
            .task {
                if container == nil, loadError == nil {
                    loadStore()
                }
            }
        }
    }

    private func loadStore() {
        guard !isLoadingStore else { return }
        isLoadingStore = true
        loadError = nil
        switch Persistence.load() {
        case .loaded(let loaded):
            container = loaded
        case .failed(let message):
            loadError = message
        }
        isLoadingStore = false
    }
}

/// Shown when the on-device store cannot be opened (for example after a
/// schema change from an older build). Deliberately offers a retry rather
/// than silently starting over with an empty, disposable store.
private struct PersistenceErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            ContentUnavailableView(
                "Your chat library could not be opened",
                systemImage: "externaldrive.badge.exclamationmark",
                description: Text(message)
            )
            Text("Your existing chats were not deleted. If this keeps happening after a retry, reinstalling the app over itself (same signing identity) preserves the store file; as a last resort, an exported backup can be re-imported once the store opens again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try again", action: onRetry)
                .buttonStyle(.borderedProminent)
        }
        .padding(24)
    }
}
