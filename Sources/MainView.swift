import SwiftUI

/// The one window: sessions, worktrees and history as tabs.
struct MainView: View {
    enum Page: String, CaseIterable { case sessions = "Sessions", worktrees = "Worktrees", history = "History" }
    @ObservedObject var model: Model
    @ObservedObject var viewers: Viewers
    @StateObject private var trees: TreesModel
    @State private var page: Page
    @State private var showSettings = false
    var forPicture = false
    init(model: Model, viewers: Viewers, page: Page = .sessions, trees: TreesModel? = nil, forPicture: Bool = false) {
        self.model = model; self.viewers = viewers; self.forPicture = forPicture
        _page = State(initialValue: page); _trees = StateObject(wrappedValue: trees ?? TreesModel())
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Picker("Page", selection: $page) { ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.large).fixedSize()
                HStack {
                    Spacer()
                    Button { showSettings.toggle() } label: { Image(systemName: "gearshape") }
                        .help("Settings").accessibilityLabel("Settings")
                        .popover(isPresented: $showSettings) { SettingsView(model: model) }
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            switch page {
            case .sessions: ContentView(model: model, viewers: viewers, forPicture: forPicture)
            case .worktrees: WorktreesView(trees: trees, model: model, forPicture: forPicture).onAppear { if !forPicture { trees.visit() } }
            case .history: HistoryView(store: .standard, colors: model.colors, forPicture: false, active: { model.windowOpen })
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .background {        // Command-1, 2 and 3
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { i, p in Button("") { page = p }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command) }.opacity(0).accessibilityHidden(true)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in if page == .worktrees, !forPicture { trees.visit() } }
    }
}
