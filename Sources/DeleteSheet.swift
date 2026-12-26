import SwiftUI

/// What deleting one worktree would mean, read fresh when the button is clicked.
struct DeletePlan: Identifiable {
    let tree: Tree
    let files: [String]              // in no commit: these are lost
    let ignored: [String]            // files git does not keep, such as .env
    let save: Finish.Answer
    var id: String { tree.id }
    var losesWork: Bool { !files.isEmpty || tree.loose > 0 }

    /// Things that come back by themselves are not worth a warning.
    static let remade: Set<String> = ["node_modules", ".DS_Store", "dist", "build", "out", "target", "__pycache__", ".next", ".turbo", ".cache", ".venv", "venv", "Pods", "DerivedData", "coverage", ".pytest_cache", ".gradle", ".idea", "tmp"]
    static func read(_ t: Tree) -> DeletePlan {
        var t = TreeFinder.detail(t); t.programs = TreeFinder.programs(in: [t.id])[t.id] ?? []
        let s = GitPlaces.run(t.id, ["status", "--porcelain", "-z", "--untracked-files=all", "--no-renames"]) ?? ""
        t.seen = s
        let files = s.split(separator: "\0").map(String.init).filter { $0.count > 3 }.map { ($0.prefix(2).contains("D") ? "Deleted: " : "") + $0.dropFirst(3) }
        let ignored = (GitPlaces.run(t.id, ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"]) ?? "").split(separator: "\0").map(String.init)
            .filter { p in !p.split(separator: "/").contains { remade.contains(String($0)) } && !p.hasSuffix(".log") && !p.hasSuffix(".pyc") && !p.hasSuffix(".tsbuildinfo") }
        return DeletePlan(tree: t, files: files, ignored: ignored, save: t.isSafe ? .stop("") : Finish.plan(t))
    }
}

struct DeleteSheet: View {
    let plan: DeletePlan
    let working: [String], quiet: [String]          // sessions, by name
    let saveFirst: (Finish.Plan) -> Void, delete: () -> Void, cancel: () -> Void
    private var t: Tree { plan.tree }
    private func n(_ c: Int, _ one: String, _ many: String) -> String { c == 1 ? "1 " + one : "\(c.formatted()) " + many }
    private var lost: String { [plan.files.isEmpty ? nil : n(plan.files.count, "uncommitted change", "uncommitted changes"), t.loose > 0 ? n(t.loose, "commit", "commits") : nil].compactMap { $0 }.joined(separator: " and ") }
    private var ready: Finish.Plan? { if case .ready(let p) = plan.save { return p }; return nil }
    private var why: String? { if case .stop(let w) = plan.save, !w.isEmpty { return w }; return nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Delete the worktree \(t.place.name)?").font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text("In \(t.place.project)\(t.bytes.map { ", \(diskSize($0))" } ?? "")").foregroundStyle(.secondary)
            }
            if plan.losesWork {
                box(.red, "exclamationmark.triangle.fill", "You will lose \(lost)") {
                    if !plan.files.isEmpty { names(plan.files) }
                    if t.loose > 0 { Text("The \(t.loose == 1 ? "commit is" : "commits are") on no branch, so git clears \(t.loose == 1 ? "it" : "them") away after a while, and emptying the Trash does not matter for that.") }
                    if !plan.files.isEmpty { Text("\(plan.files.count == 1 ? "It exists" : "They exist") only in this folder. The folder goes to the Trash, and \(plan.files.count == 1 ? "it is" : "they are") gone for good once the Trash is emptied.") }
                }
            } else {
                box(.green, "checkmark.circle.fill", "You will not lose any work") { Text("Everything in it is committed, and commits stay in the branch.") }
            }
            if !plan.ignored.isEmpty {
                box(.orange, "doc.badge.ellipsis", "\(n(plan.ignored.count, "file or folder", "files and folders")) that git ignores will go too") { names(plan.ignored); Text("Git keeps no copy of these. Copy out what you still need, such as passwords or local data.") }
            }
            if !working.isEmpty || !t.programs.isEmpty {
                box(.orange, "bolt.fill", working.isEmpty ? "Something is running in it" : "\(working.joined(separator: " and ")) \(working.count == 1 ? "is" : "are") working in it right now") { Text("\(t.programs.isEmpty ? "The session" : t.programs.prefix(4).joined(separator: ", ")) will stop working properly without the folder.") }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("What stays").fontWeight(.medium)
                if let b = t.place.branch {
                    Text("The branch \(b), with all of its commits:")
                    CommitPlaces(commits: t.commits, changes: 0).foregroundStyle(.primary).padding(.leading, 2)
                    if t.host == nil { Text("This project has no copy online, so everything is only on this Mac.") }
                } else { Text("Nothing: no branch is checked out in it.") }
                if !quiet.isEmpty { Text("\(quiet.count == 1 ? "The conversation \(quiet[0])" : "The conversations of \(quiet.count) sessions"), which will not find this folder any more.") }
            }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let why { Text("It can't be saved from here: \(why).").font(.callout).fixedSize(horizontal: false, vertical: true) }
            if let p = ready { Text("\(p.files.isEmpty ? "Push first" : "Save first") \(p.files.isEmpty ? "" : "commits these files as \u{201C}\(Finish.message)\u{201D}, ")pushes the branch to \(p.host), where others with access can see it, and only then deletes the worktree. If a step fails, nothing is deleted.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 10) {
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button(role: .destructive, action: delete) { Text(plan.losesWork ? "Delete and lose \(lost)" : "Delete worktree").foregroundStyle(plan.losesWork ? Color.red : .primary) }
                if let p = ready { Button(p.files.isEmpty ? "Push first, then delete" : "Save first, then delete") { saveFirst(p) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!working.isEmpty || !t.programs.isEmpty) }
            }
        }.padding(22).frame(width: 560)
    }

    private func box<V: View>(_ c: Color, _ symbol: String, _ title: String, @ViewBuilder _ more: () -> V) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(c).font(.title3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) { Text(title).font(.headline); VStack(alignment: .leading, spacing: 6) { more() }.font(.callout) }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }.padding(12).background(RoundedRectangle(cornerRadius: 9).fill(c.opacity(0.11))).overlay(RoundedRectangle(cornerRadius: 9).stroke(c.opacity(0.4)))
    }
    private func names(_ l: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(l.prefix(8), id: \.self) { Text($0).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled) }
            if l.count > 8 { Text("and \(l.count - 8) more").help(l.dropFirst(8).prefix(60).joined(separator: "\n")) }
        }
    }
}

/// Where the commits of a branch are, one line for each place. The list and the question both show this, so they always agree.
struct CommitPlaces: View {
    let commits: Commits, changes: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(commits.parts(changes: changes)) { p in
                HStack(alignment: .firstTextBaseline, spacing: 6) { Image(systemName: p.symbol).foregroundStyle(p.color).frame(width: 16).accessibilityHidden(true); Text(p.text).monospacedDigit().fixedSize(horizontal: false, vertical: true) }.help(p.help)
            }
        }.font(.callout)
    }
}
