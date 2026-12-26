import SwiftUI

/// Where the commits of a worktree's branch are. One branch can have some in each place at the same time.
struct Commits: Equatable {
    var local = 0            // only on this Mac
    var pushed = 0           // pushed under this branch's own name, not in main
    var elsewhere = 0        // pushed, but as part of another branch, not in main
    var other: String?       // which one
    var none = false         // nothing was ever committed in this branch itself
    var inMain = 0           // made here and already in main, as far as this Mac's log of the branch knows
    var whole = Whole.some
    var main = "main"        // what this project calls it
    /// When one sentence says it all.
    enum Whole { case some, merged, mergedHere, nothing, unknown }

    struct Part: Identifiable { let text: String, symbol: String, color: Color, help: String; var id: String { text } }
    private static func n(_ c: Int, _ one: String, _ many: String) -> String { c == 1 ? "1 commit \(one)" : "\(c.formatted()) commits \(many)" }
    var parts: [Part] { parts(changes: 0) }
    /// With changes that are in no commit yet, "everything" would be wrong: only the commits are in main.
    func parts(changes: Int) -> [Part] {
        switch whole {
        case .merged where changes > 0: return [Part(text: "Its commits are in \(main), but the \(changes == 1 ? "uncommitted change is" : "\(changes) uncommitted changes are") not", symbol: "exclamationmark.circle.fill", color: .orange, help: "The changes exist only in this folder.")]
        case .merged: return [Part(text: "Everything is merged to \(main)", symbol: "checkmark.circle.fill", color: .green, help: "All of its commits, or the same changes, are in \(main), and that is pushed.")]
        case .mergedHere: return [Part(text: "Merged to \(main) on this Mac, but \(main) is not pushed", symbol: "arrow.up.circle.fill", color: .yellow, help: "Push \(main) to have it online too.")]
        case .nothing: return [Part(text: "No commits of its own", symbol: "circle", color: .gray, help: "Nothing was committed in this branch yet.")]
        case .unknown: return [Part(text: "Its commits could not be read", symbol: "questionmark.circle", color: .gray, help: "git gave no answer.")]
        case .some:
            var out: [Part] = []
            if none { out.append(Part(text: "No commits of its own", symbol: "circle", color: .gray, help: "Nothing was committed in this branch itself. What it holds came with the branch it was made from.")) }
            if local > 0 { out.append(Part(text: Self.n(local, "only on this Mac", "only on this Mac"), symbol: "arrow.up.circle.fill", color: .yellow, help: "Committed here and not pushed anywhere.")) }
            if pushed > 0 { out.append(Part(text: Self.n(pushed, "pushed to its own branch, not merged to \(main)", "pushed to its own branch, not merged to \(main)"), symbol: "cloud.fill", color: .blue, help: "Pushed, but only in this branch.")) }
            if elsewhere > 0 { let o = other ?? "another branch"; out.append(Part(text: Self.n(elsewhere, "in \(o), which is pushed, not merged to \(main)", "in \(o), which is pushed, not merged to \(main)"), symbol: "cloud.fill", color: .blue, help: "They are part of \(o). Deleting this worktree or branch does not touch them.")) }
            if inMain > 0 { out.append(Part(text: Self.n(inMain, "already in \(main)", "already in \(main)"), symbol: "checkmark.circle.fill", color: .green, help: "Counted from this Mac's log of the branch. Commits that were squashed into \(main) are not counted.")) }
            return out
        }
    }
    /// Nothing is only here, so it can go without a push.
    var isSafe: Bool { whole == .merged || whole == .nothing || (whole == .some && local == 0) }

    /// Without asking the server: it compares with what this Mac last heard from it.
    static func of(_ p: Place, main: String?) -> Commits { var c = read(p, main: main); if let main { c.main = main }; return c }
    private static func read(_ p: Place, main: String?) -> Commits {
        func run(_ a: [String]) -> String? { GitPlaces.run(p.root, a)?.trimmingCharacters(in: .whitespacesAndNewlines) }
        func number(_ a: [String]) -> Int? { run(a).flatMap { Int($0) } }
        let remotes = run(["remote"]).map { !$0.isEmpty } ?? false
        guard let main, let branch = p.branch, branch != main else {
            guard let alone = number(["rev-list", "--count", "HEAD", "--not", "--remotes"]) else { return Commits(whole: .unknown) }
            return alone == 0 && remotes ? Commits(whole: .nothing) : Commits(local: alone)
        }
        let server = "refs/remotes/origin/" + main, here = "refs/heads/" + main
        let known = [server, here].filter { run(["rev-parse", "-q", "--verify", $0]) != nil }
        guard !known.isEmpty, let own = number(["rev-list", "--count", "HEAD", "--not"] + known), let alone = remotes ? number(["rev-list", "--count", "HEAD", "--not", "--remotes"] + known) : own else { return Commits(whole: .unknown) }
        /// Every commit is in it, or merging it would change nothing, which also holds after a squash or a rebase.
        func contains(_ r: String) -> Bool {
            guard known.contains(r) else { return false }
            if number(["rev-list", "--count", "HEAD", "--not", r]) == 0 { return true }
            guard let tree = run(["rev-parse", r + "^{tree}"]), let after = run(["merge-tree", "--write-tree", r, "HEAD"]) else { return false }
            return after.split(separator: "\n").first.map(String.init) == tree
        }
        // The commits made in this branch, from its log on this Mac.
        let made = Set((run(["reflog", "show", "--format=%H %gs", "refs/heads/" + branch]) ?? "").split(separator: "\n").compactMap { l -> String? in
            let w = l.split(separator: " ", maxSplits: 1); guard w.count == 2, ["commit", "cherry-pick", "rebase"].contains(where: w[1].hasPrefix) else { return nil }; return String(w[0]) })
        let onServer = contains(server), onMain = contains(here)
        if onServer || onMain {
            // A branch without a commit of its own looks merged as well. Its log tells them apart, and so does a merge.
            let aside = run(["rev-list", "--first-parent", onServer ? server : here]).map { l in run(["rev-parse", "HEAD"]).map { !l.contains($0) } ?? false } ?? false
            if made.isEmpty, !aside { return Commits(whole: .nothing) }
            return Commits(whole: onServer || !remotes ? .merged : .mergedHere)
        }
        // The branch it was made from, when that is not main: many projects collect their work in one such as develop.
        func online(_ n: String) -> String? { let r = "refs/remotes/origin/" + n; return n != main && n != branch && run(["rev-parse", "-q", "--verify", r]) != nil ? r : nil }
        let from = run(["reflog", "show", "--format=%gs", "refs/heads/" + branch])?.split(separator: "\n").last.flatMap { $0.hasPrefix("branch: Created from ") ? String($0.dropFirst(21)).replacingOccurrences(of: "refs/remotes/", with: "").replacingOccurrences(of: "origin/", with: "") : nil }
        let base = ([from].compactMap { $0 } + ["developer", "develop", "development", "dev", "staging", "next"]).lazy.compactMap { n in online(n).map { (n, $0) } }.first
        let names = (run(["for-each-ref", "--format=%(refname)", "refs/remotes/*/" + branch]) ?? "").split(separator: "\n").map(String.init), upstream = run(["rev-parse", "-q", "--symbolic-full-name", "@{upstream}"])
        let mineOnline = Set(names + [upstream].compactMap { $0 }.filter { $0.hasPrefix("refs/remotes/") && !known.contains($0) && $0 != base?.1 })
        /// How many are left when all of these are taken out.
        func left(_ without: [String]) -> Int? { number(["rev-list", "--count", "HEAD", "--not"] + known + without) }
        let beyondBase = base.flatMap { left([$0.1]) } ?? own, beyondMine = mineOnline.isEmpty ? beyondBase : left([base?.1].compactMap { $0 } + mineOnline) ?? beyondBase
        let inBase = own - beyondBase, rest = max(0, beyondMine - alone)
        var out = Commits(local: alone, pushed: max(0, beyondBase - beyondMine), elsewhere: inBase + rest, other: inBase > 0 ? base?.0 : nil)
        if rest > 0 {
            let hereOnly = Set((run(["rev-list", "HEAD", "--not", "--remotes"] + known) ?? "").split(separator: "\n"))
            if let newest = (run(["rev-list", "HEAD", "--not"] + known + [base?.1].compactMap { $0 } + mineOnline) ?? "").split(separator: "\n").first(where: { !hereOnly.contains($0) }) {
                let holding = (run(["for-each-ref", "--sort=-committerdate", "--contains", String(newest), "--format=%(refname:lstrip=3)", "refs/remotes"]) ?? "").split(separator: "\n").map(String.init).first { $0 != "HEAD" }
                out.other = [out.other, holding].compactMap { $0 }.joined(separator: " and ")
            }
        }
        out.none = made.isEmpty && out.local == 0 && out.pushed == 0 && out.elsewhere > 0
        if !made.isEmpty, let r = known.first {
            // Still part of the branch, and part of main.
            let shared = Set((run(["rev-list", "--max-count=20000", r]) ?? "").split(separator: "\n").map(String.init)), mine = Set((run(["rev-list", "--max-count=20000", "HEAD"]) ?? "").split(separator: "\n").map(String.init))
            out.inMain = made.filter { shared.contains($0) && mine.contains($0) }.count
        }
        return out
    }
}
