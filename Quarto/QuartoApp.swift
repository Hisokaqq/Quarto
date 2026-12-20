import SwiftData
import SwiftUI

@main
struct QuartoApp: App {
    @Environment(\.openWindow) private var openWindow

    @State private var viewModel: ReaderViewModel
    @State private var showingPasteSheet = false
    @State private var showingPDFImporter = false
    @State private var isSidebarVisible = true

    init() {
        AppStorageMigrator.migrateLegacyDataIfNeeded()
        _viewModel = State(initialValue: ReaderViewModel())
    }

    var body: some Scene {
        WindowGroup("Quarto") {
            ContentView(
                viewModel: viewModel,
                showingPasteSheet: $showingPasteSheet,
                showingPDFImporter: $showingPDFImporter,
                isSidebarVisible: $isSidebarVisible
            )
        }
        .windowStyle(.hiddenTitleBar)
        .modelContainer(for: [LibraryDocument.self, Bookmark.self])
        .defaultSize(width: 1240, height: 820)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Quarto") {
                    openWindow(id: AboutWindowID.value)
                }
            }

            CommandGroup(replacing: .newItem) {
                Button("Paste or Type Text…") {
                    showingPasteSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Import File…") {
                    showingPDFImporter = true
                }
                .keyboardShortcut("o", modifiers: .command)

                Divider()

                Button("Export Bookmarks to Markdown…") {
                    viewModel.showingExportMarkdownSheet = true
                }
            }

            CommandGroup(after: .textEditing) {
                Divider()

                Button("Find in Document…") {
                    viewModel.presentSearchBar()
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!viewModel.hasActiveContent)

                Button(viewModel.isCurrentSentenceBookmarked ? "Remove Bookmark" : "Bookmark Sentence") {
                    viewModel.toggleBookmarkForCurrentSentence()
                }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(viewModel.activeDocument == nil || viewModel.chunks.isEmpty)
            }

            CommandGroup(replacing: .sidebar) {
                Button(isSidebarVisible ? "Hide Library Sidebar" : "Show Library Sidebar") {
                    withAnimation(.snappy(duration: 0.2)) {
                        isSidebarVisible.toggle()
                    }
                }
                .keyboardShortcut("\\", modifiers: .command)
            }

            CommandMenu("Playback") {
                Button(viewModel.snapshot.isPlaying ? "Pause" : "Play") {
                    viewModel.togglePlayPause()
                }
                .disabled(viewModel.chunks.isEmpty)

                Divider()

                Button("Previous Sentence") {
                    viewModel.previousSentence()
                }
                .disabled(viewModel.chunks.isEmpty)

                Button("Next Sentence") {
                    viewModel.nextSentence()
                }
                .disabled(viewModel.chunks.isEmpty)

                Divider()

                Button("Increase Speed (+0.25×)") {
                    viewModel.adjustSpeed(by: 0.25)
                }
                .keyboardShortcut("+", modifiers: .command)

                Button("Decrease Speed (-0.25×)") {
                    viewModel.adjustSpeed(by: -0.25)
                }
                .keyboardShortcut("-", modifiers: .command)
            }
        }

        Window("Quarto Quick Read", id: QuickReadWindowID.value) {
            QuickReadPanelView(viewModel: viewModel)
        }
        .windowStyle(.hiddenTitleBar)
        .windowLevel(.floating)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)
        .defaultSize(width: 460, height: 310)
        .defaultPosition(.topTrailing)

        Window("About Quarto", id: AboutWindowID.value) {
            AboutQuartoView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)

        Settings {
            SettingsView(viewModel: viewModel)
        }
    }
}
