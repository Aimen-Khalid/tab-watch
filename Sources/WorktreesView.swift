import SwiftUI
import AppKit

@MainActor final class TreesModel: ObservableObject {
    @Published var folders: [String] { didSet { if saves { UserDefaults.standard.set(folders, forKey: "projectFolders") } } }
    @Published var trees: [Tree]?
    @Published var looking = false
    @Published var deleting: Set<String> = []
    @Published var note: String?
    private let saves: Bool
    private let finder = TreeFinder(), queue = DispatchQueue(label: "trees", qos: .utility)
    private let sizing = DispatchQueue(label: "tree-size", qos: .utility)     // large folders must not hold up anything else
    private var again = false, at = Date.distantPast, measuring: Set<String> = []
    /// Of all worktrees, and whether some are still being measured.
    var room: (bytes: UInt64, whole: Bool) { let b = (trees ?? []).map(\.bytes); return (b.compactMap { $0 }.reduce(0, +), !b.contains { $0 == nil }) }
    init(saves: Bool = true) { self.saves = saves; folders = saves ? UserDefaults.standard.stringArray(forKey: "projectFolders") ?? [] : [] }

    var unused: [Tree] { (trees ?? []).filter { $0.users.isEmpty } }
    var safe: [Tree] { unused.filter { $0.caution == nil } }

    func choose() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = true
        p.prompt = "Choose"; p.message = "Choose the folder where you keep your projects. Projects in folders inside it are found too."
        guard p.runModal() == .OK else { return }
        // A folder inside one that is already chosen adds nothing.
        let all = Set(folders + p.urls.map(\.path)); folders = all.filter { f in !all.contains { $0 != f && f.hasPrefix($0 + "/") } }.sorted()
        look()
    }
    func remove(_ f: String) { folders.removeAll { $0 == f }; look() }
    /// When the page is opened or comes to the front again.
    func visit() { if Date().timeIntervalSince(at) > 30 { look() } }

    func look() {
        guard !folders.isEmpty else { trees = nil; return }
        guard !looking else { again = true; return }
        looking = true; at = Date(); let f = folders
        queue.async { [finder] in
            let list = finder.find(in: f)
            Task { @MainActor in
                let old = Dictionary((self.trees ?? []).map { ($0.id, $0.bytes) }, uniquingKeysWith: { a, _ in a })
                self.trees = list.map { t in var t = t; t.bytes = old[t.id] ?? nil; return t }; self.looking = false
                if self.again { self.again = false; self.look() } else { self.measure() }
            }
        }
    }
    private func measure() {
        for t in trees ?? [] where t.bytes == nil && !measuring.contains(t.id) {
            measuring.insert(t.id)
            sizing.async { let b = TreeFinder.size(t.id); Task { @MainActor in self.measuring.remove(t.id); if let i = self.trees?.firstIndex(where: { $0.id == t.id }) { self.trees![i].bytes = b } } }
        }
    }
    /// The button: sizes are measured anew as well.
    func lookAgain() { if trees != nil { for i in trees!.indices { trees![i].bytes = nil } }; look() }

    @Published var finishing: [String: String] = [:]        // what is being done to it now
    /// Reads what would be lost and what would stay, for the question.
    func prepare(_ t: Tree, _ then: @escaping @MainActor (DeletePlan) -> Void) {
        note = nil; finishing[t.id] = "Checking"
        DispatchQueue.global(qos: .userInitiated).async { let p = DeletePlan.read(t); Task { @MainActor in self.finishing[t.id] = nil; then(p) } }
    }
    func finish(_ t: Tree, _ p: Finish.Plan) {
        note = nil; finishing[t.id] = p.files.isEmpty ? "Pushing" : "Saving"
        queue.async { [finder] in
            let o = Finish.run(t, p, finder: finder)
            Task { @MainActor in
                self.finishing[t.id] = nil
                switch o {
                case .done: self.trees?.removeAll { $0.id == t.id }; self.note = "\(p.branch) is \(p.files.isEmpty ? "pushed" : "committed and pushed") to \(p.host), and its worktree is in the Trash."
                case .stopped(let w): self.note = "\(p.branch): \(w.hasSuffix(".") ? w : w + ".")"
                }
                self.look()
            }
        }
    }

    func delete(_ list: [Tree], warned: Bool) {
        note = nil; deleting.formUnion(list.map(\.id))
        queue.async { [finder] in
            let done = list.map { ($0, finder.delete($0, evenWithChanges: false, warned: warned)) }
            Task { @MainActor in
                let gone = done.filter { $0.1 == .deleted }.map(\.0), kept = done.compactMap { t, o -> String? in if case .skipped(let why) = o { return "\(t.place.name): \(why)" }; return nil }
                let room = gone.reduce(0) { $0 + ($1.bytes ?? 0) }
                self.trees?.removeAll { t in gone.contains { $0.id == t.id } }; self.deleting.subtract(list.map(\.id))
                self.note = [gone.isEmpty ? nil : "\(gone.count == 1 ? "\(gone[0].place.name) is" : "\(gone.count) worktrees are") in the Trash now. Empty the Trash to get \(room > 0 ? "about \(size(room))" : "the room") back.",
                             kept.isEmpty ? nil : "Left alone: " + kept.joined(separator: ". ") + "."].compactMap { $0 }.joined(separator: " ")
                self.look()
            }
        }
    }
}

/// All worktrees of the projects in the chosen folders, who works in them, and the ones nobody uses.
struct WorktreesView: View {
    @ObservedObject var trees: TreesModel
    @ObservedObject var model: Model
    enum Part: String, CaseIterable { case all = "All", working = "Working now", idle = "Open, idle", asleep = "Not running", unused = "Not used" }
    @State var part = Part.all
    /// Each worktree has one state, that of its busiest session.
    private func part(of t: Tree) -> Part {
        if t.users.isEmpty { return .unused }
        let s = t.users.map(state); return s.contains(.working) ? .working : s.contains(.idle) ? .idle : .asleep
    }
    private func shown(_ p: Part) -> [Tree] {
        let all = trees.trees ?? [], order = Part.allCases
        return p == .all ? all.enumerated().sorted { (order.firstIndex(of: part(of: $0.element))!, $0.offset) < (order.firstIndex(of: part(of: $1.element))!, $1.offset) }.map(\.element) : all.filter { part(of: $0) == p }
    }
    private func explain(_ p: Part) -> String? {
        switch p {
        case .all: return nil
        case .working: return "Claude or Codex is working in these right now."
        case .idle: return "A session is open here and waiting for you."
        case .asleep: return "Their sessions are closed but not archived. Archive a session and its worktree moves to Not used."
        case .unused: return nil
        }
    }
    @State private var asked: Ask?
    @State private var going: DeletePlan?
    var forPicture = false
    struct Ask: Identifiable { let id = UUID(); let title: String, message: String; let list: [Tree] }

    var body: some View {
        VStack(spacing: 0) {
            if !trees.folders.isEmpty { head.padding(16); Divider() }
            if trees.folders.isEmpty { empty }
            else if trees.trees == nil { ProgressView("Looking for projects").frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if forPicture { list.frame(maxHeight: .infinity, alignment: .top) } else { ScrollView { list } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $going) { p in
            let names = { (on: Bool) in p.tree.users.filter { (state($0) == .working) == on }.map(\.title) }, before = Set(p.tree.users.filter { state($0) == .working }.map(\.id))
            // A session may start while the question is open.
            let new = { p.tree.users.first { state($0) == .working && !before.contains($0.id) }?.title }
            DeleteSheet(plan: p, working: names(true), quiet: names(false), saveFirst: { f in going = nil; if let n = new() { trees.note = "\(n) has started working in it, so nothing was done." } else { trees.finish(p.tree, f) } },
                        delete: { going = nil; if let n = new() { trees.note = "\(n) has started working in it, so nothing was done." } else { trees.delete([p.tree], warned: true) } }, cancel: { going = nil })
        }
        .alert(asked?.title ?? "", isPresented: Binding(get: { asked != nil }, set: { if !$0 { asked = nil } }), presenting: asked) { a in
            Button("Delete \(a.list.count == 1 ? "worktree" : "\(a.list.count) worktrees")", role: .destructive) { trees.delete(a.list, warned: false) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Your projects").font(.title3.weight(.semibold))
                if trees.looking, trees.trees != nil { ProgressView().controlSize(.small) }
                Spacer()
                if !trees.folders.isEmpty {
                    Button("Look again") { trees.lookAgain() }.disabled(trees.looking)
                }
            }
            if !trees.folders.isEmpty {
                HStack(spacing: 8) {
                    Text("Projects in").foregroundStyle(.secondary)
                    ForEach(trees.folders, id: \.self) { f in
                        HStack(spacing: 5) {
                            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
                            Text((f as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                            Button { trees.remove(f) } label: { Image(systemName: "xmark").font(.caption) }.buttonStyle(.borderless).help("Stop looking in this folder. Nothing in it is changed.").accessibilityLabel("Stop looking in \(f)")
                        }.padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(Color.secondary.opacity(0.12)))
                    }
                    Button { trees.choose() } label: { Label("Add folder", systemImage: "plus") }.help("Look for projects in another folder too")
                    Spacer(minLength: 0)
                }
                if let n = trees.trees?.count, n > 0 {
                    let room = trees.room
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(room.bytes > 0 ? size(room.bytes) : "Measuring").font(.title2.weight(.semibold)).monospacedDigit()
                        Text("\(room.bytes > 0 && !room.whole ? "so far, " : "")in \(n) worktree\(n == 1 ? "" : "s")").foregroundStyle(.secondary)
                    }
                }
                Picker("Show", selection: $part) { ForEach(Part.allCases, id: \.self) { p in Text("\(p.rawValue) (\(shown(p).count))").tag(p) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if let n = trees.note, !n.isEmpty { Text(n).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Text("Where do you keep your projects?").font(.headline)
            Text("Choose a folder, such as Documents. Every project inside it is found, with all of its worktrees and the sessions that use them.").foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
            Button("Choose a folder") { trees.choose() }.controlSize(.large).keyboardShortcut(.defaultAction)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        let shown = shown(part), projects = Dictionary(grouping: shown, by: \.main)
        return VStack(alignment: .leading, spacing: 18) {
            if part == .unused, !shown.isEmpty { clean(shown) }
            if !shown.isEmpty { Label("Deleting a worktree never deletes commits or branches. Only changes that are not committed can be lost, and you are shown them first.", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if !shown.isEmpty, let e = explain(part) { Text(e).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            if shown.isEmpty { Text(part == .all ? "These projects have no worktrees." : part == .unused ? "Every worktree has a session." : "None right now.").foregroundStyle(.secondary) }
            ForEach(projects.keys.sorted { ($0 as NSString).lastPathComponent < ($1 as NSString).lastPathComponent }, id: \.self) { p in
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text((p as NSString).lastPathComponent).font(.headline)
                        Text((p as NSString).abbreviatingWithTildeInPath).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    VStack(alignment: .leading, spacing: 12) { ForEach(projects[p]!) { t in row(t); if t.id != projects[p]!.last?.id { Divider() } } }
                        .padding(14).background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor))).overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
                }
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func clean(_ shown: [Tree]) -> some View {
        let safe = trees.safe, left = shown.count - safe.count, room = safe.compactMap(\.bytes).reduce(0, +)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(safe.isEmpty ? "None of these can be deleted without losing something" : "\(safe.count) can go without losing any work\(room > 0 ? ", about \(size(room))" : "")").fontWeight(.medium)
                Text(left == 0 ? "They go to the Trash. Their branches and commits stay." : "\(left) \(left == 1 ? "has" : "have") something you might need, such as uncommitted changes, and \(left == 1 ? "stays" : "stay").").font(.callout).foregroundStyle(.secondary)
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(trees.deleting.isEmpty ? "Delete all unused" : "Deleting") {
                asked = Ask(title: "Delete \(safe.count == 1 ? "this worktree" : "these \(safe.count) worktrees")?", message: "You will not lose any work: everything in \(safe.count == 1 ? "it" : "them") is committed.\n\n" + safe.prefix(10).map { "\($0.place.name) in \($0.place.project)" }.joined(separator: "\n") + (safe.count > 10 ? "\nand \(safe.count - 10) more" : "") + "\n\nDeleted: the worktree folders. They go to the Trash.\nKept: their branches, with all commits.\n\nFiles that git ignores, such as .env, go to the Trash as well. If you use one of these yourself in another app, cancel." + (left > 0 ? " \(left) with something you might need \(left == 1 ? "is" : "are") left alone." : ""), list: safe)
            }.disabled(safe.isEmpty || !trees.deleting.isEmpty)
        }.padding(12).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
    }

    private func state(_ u: TreeUser) -> Group.State { model.snap?.groups.first { $0.id == u.id }?.state ?? .asleep }

    private func row(_ t: Tree) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(t.place.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                HStack(spacing: 6) {
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: t.id)) } label: { Text(t.place.shortRoot).lineLimit(1).truncationMode(.middle) }.buttonStyle(.link).help("Open in Finder")
                    Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t.id, forType: .string) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help("Copy the path").accessibilityLabel("Copy the path of \(t.place.name)")
                }.font(.callout)
                CommitPlaces(commits: t.commits, changes: t.place.work?.changes ?? 0)
                if let l = t.lastCommit { Text("Last commit \(Scanner.ago(l))").font(.callout).foregroundStyle(.secondary) }
                ForEach(t.users.sorted { rank($0) < rank($1) }.prefix(4)) { u in user(u) }
                if t.users.count > 4 { Text("and \(t.users.count - 4) more sessions").font(.callout).foregroundStyle(.secondary).help(t.users.map(\.title).joined(separator: "\n")) }
                if let c = t.caution, t.blocked || (t.users.isEmpty && t.loose > 0) { Label(c, systemImage: t.locked ? "lock" : "exclamationmark.triangle").font(.callout).foregroundStyle(.orange) }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 8) {
                Text(t.bytes.map { size($0) } ?? "Measuring").font(.callout.weight(t.bytes == nil ? .regular : .medium)).foregroundStyle(t.bytes == nil ? .secondary : .primary).monospacedDigit().fixedSize().help("Room this folder takes on the disk, with files that git ignores")
                label(t.place.work?.changes)
            }
            let changes = t.place.work?.changes ?? 0
            Button(trees.finishing[t.id] ?? (trees.deleting.contains(t.id) ? "Deleting" : "Delete worktree\u{2026}")) { trees.prepare(t) { going = $0 } }
                .disabled(t.fixed || t.place.work == nil || trees.deleting.contains(t.id) || trees.finishing[t.id] != nil)
                .help(t.fixed ? t.caution ?? "" : changes > 0 ? "Not everything in it is saved. You are shown what, and can save it first." : "Removes the folder. The branch and its commits stay.").accessibilityLabel("Delete the worktree \(t.place.name)")
            if changes > 0 { Text("Has unsaved work").font(.caption).foregroundStyle(.red) }
            }
        }
    }
    private func label(_ changes: Int?) -> some View {
        let color: Color = changes == 0 ? .green : changes == nil ? .gray : .orange
        return HStack(spacing: 5) {
            Image(systemName: changes == 0 ? "checkmark.circle.fill" : changes == nil ? "questionmark.circle" : "pencil.circle.fill").foregroundStyle(color).accessibilityHidden(true)
            Text(changes.map { $0 == 0 ? "All committed" : $0 == 1 ? "1 uncommitted change" : "\($0.formatted()) uncommitted changes" } ?? "Changes not known").fontWeight(.medium).monospacedDigit()
        }
        .font(.callout).padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(color.opacity(0.16))).fixedSize()
        .help(changes == 0 ? "Every change is in a commit." : "Files that were changed or added and are in no commit yet. A new folder counts as one.")
    }

    private func rank(_ u: TreeUser) -> Int { [.working: 0, .idle: 1][state(u)] ?? 2 }

    private func user(_ u: TreeUser) -> some View {
        let s = state(u), link = u.tool == .codex ? CodexRecords.link(u.id) : URL(string: "claude://claude.ai/epitaxy/\(u.id)")
        return HStack(spacing: 7) {
            Text(u.tool.rawValue).font(.caption.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill((u.tool == .codex ? Color.chartCodex : .chartClaude).opacity(0.18))).fixedSize()
            Button { if let link { NSWorkspace.shared.open(link) } } label: { Text(u.title).lineLimit(1).truncationMode(.tail) }.buttonStyle(.plain).help("Open this session in \(u.tool.rawValue)")
            HStack(spacing: 4) {
                Circle().fill(s == .working ? Color.green : s == .idle ? Color.secondary.opacity(0.6) : .clear).overlay(Circle().stroke(Color.secondary.opacity(s == .asleep ? 0.6 : 0))).frame(width: 7, height: 7)
                Text(s == .working ? "Working now" : s == .idle ? "Open, idle" : "Not running\(u.last.map { ", last used \(Scanner.ago($0))" } ?? "")")
            }.foregroundStyle(.secondary).fixedSize()
        }.font(.callout)
    }
}
