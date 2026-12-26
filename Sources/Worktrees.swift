import Foundation

/// A session that worked in a worktree and has not been archived.
struct TreeUser: Identifiable, Equatable { let id: String; let title: String; let tool: Tool; var last: Date? }

struct Tree: Identifiable, Equatable {
    var place: Place
    let main: String                 // the project's main folder
    var locked = false
    var users: [TreeUser] = []
    var programs: [String] = []      // running with this folder as their own
    var loose = 0                    // commits that are on no branch, when none is checked out
    var holds = false                // another worktree lies inside
    var commits = Commits(whole: .unknown)
    var onServer = false             // the branch was pushed, as far as this Mac knows
    var host: String?                // where the project is kept online, in the word people use for it
    var seen: String?                // the list of changes the person was shown
    var lastCommit: Date?
    var bytes: UInt64?
    var id: String { place.root }
    /// Why the button for all leaves it alone. Nil when nothing would be lost.
    var caution: String? {
        if locked { return "Locked in git" }
        if holds { return "Another worktree is inside it" }
        if !programs.isEmpty { return "\(programs.prefix(2).joined(separator: " and ")) \(programs.count == 1 ? "is" : "are") running in it" }
        guard let w = place.work else { return "Its changes could not be counted" }
        if w.changes > 0 { return w.changes == 1 ? "1 uncommitted change" : "\(w.changes) uncommitted changes" }
        if loose > 0 { return loose == 1 ? "1 commit that is on no branch" : "\(loose) commits that are on no branch" }
        return nil
    }
    /// These are left out of everything that does not warn first.
    var isSafe: Bool { place.work?.changes == 0 && commits.isSafe && loose == 0 }
    /// Not even with a warning: git holds on to it, or another worktree would go with it.
    var fixed: Bool { locked || holds }
    var blocked: Bool { locked || holds || !programs.isEmpty }
}

/// Finds the projects in the chosen folders, their worktrees, and who works in them. It runs beside the window and only when asked.
final class TreeFinder {
    private let records: Records, codex: CodexRecords
    init(records: Records = Records(), codex: CodexRecords = CodexRecords()) { self.records = records; self.codex = codex }

    static let skipped: Set<String> = ["node_modules", "Library", ".git", "Pods", "DerivedData", "venv", ".venv", "build", "dist", ".next", "target", ".Trash"]

    /// The main folders of all projects, down to six folders deep. Projects inside a project are left out. A worktree leads to its project, also when that lies elsewhere.
    static func projects(in folders: [String]) -> [String] {
        var out = Set<String>(); let fm = FileManager.default
        func walk(_ dir: String, _ depth: Int) {
            let dot = dir + "/.git"; var isFolder: ObjCBool = false
            if fm.fileExists(atPath: dot, isDirectory: &isFolder) {
                if isFolder.boolValue { out.insert(dir) }
                else if let t = fm.contents(atPath: dot).map({ String(decoding: $0.prefix(4096), as: UTF8.self) }), let r = t.range(of: "gitdir: "), let e = t.range(of: "/.git/worktrees/") { out.insert(String(t[r.upperBound..<e.lowerBound])) }
            }
            // git knows the worktrees of a project, so there is no need to look through its files.
            guard depth < 6, depth == 0 || !fm.fileExists(atPath: dot) else { return }
            for n in subfolders(dir) where !skipped.contains(n) && !n.hasSuffix(".app") && !n.hasSuffix(".photoslibrary") { walk(dir + "/" + n, depth + 1) }
        }
        for f in folders { walk((f as NSString).standardizingPath, 0) }
        return out.filter { fm.fileExists(atPath: $0 + "/.git") }.sorted()
    }

    /// Only real folders. Links are not followed.
    private static func subfolders(_ dir: String) -> [String] {
        guard let d = opendir(dir) else { return [] }
        defer { closedir(d) }
        var out: [String] = []
        while let e = readdir(d) {
            guard e.pointee.d_type == UInt8(DT_DIR) else { continue }
            let n = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
            if n != ".", n != ".." { out.append(n) }
        }
        return out
    }

    /// All worktrees of a project except its main folder. Entries whose folder is gone are left out.
    static func trees(of main: String) -> [Tree] {
        guard let text = GitPlaces.run(main, ["worktree", "list", "--porcelain"]) else { return [] }
        return text.components(separatedBy: "\n\n").dropFirst().compactMap { block in
            var path: String?, head = "", branch: String?, locked = false
            for l in block.split(separator: "\n") {
                if l.hasPrefix("worktree ") { path = String(l.dropFirst(9)) } else if l.hasPrefix("HEAD ") { head = String(l.dropFirst(5).prefix(7)) }
                else if l.hasPrefix("branch refs/heads/") { branch = String(l.dropFirst(18)) } else if l.hasPrefix("locked") { locked = true }
            }
            guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
            return Tree(place: Place(root: path, project: (main as NSString).lastPathComponent, branch: branch, commit: branch == nil ? head : nil, isWorktree: true), main: main, locked: locked)
        }
    }

    private static func inside(_ path: String, _ root: String) -> Bool { path == root || path.hasPrefix(root + "/") }

    /// The programs that work in each folder now.
    static func programs(in roots: [String]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for pid in Sys.pids() where pid != getpid() && Sys.identity(pid) != nil {
            guard let f = Sys.folder(pid), let r = roots.filter({ inside(f, $0) }).max(by: { $0.count < $1.count }) else { continue }
            let n = (Sys.arguments(pid).args.first.map { ($0 as NSString).lastPathComponent } ?? "A program").replacingOccurrences(of: "-zsh", with: "zsh")
            if n == "chrome_crashpad_handler" { continue }        // stays behind after a browser and does nothing
            if out[r]?.contains(n) != true { out[r, default: []].append(n) }
        }
        return out
    }

    static func hostName(_ url: String) -> String? {
        guard !url.isEmpty else { return nil }
        let h = url.replacingOccurrences(of: #"^[a-z+]+://([^/@]*@)?|^[^/@:]+@"#, with: "", options: .regularExpression).prefix { $0 != "/" && $0 != ":" }.lowercased()
        for (k, v) in ["github": "GitHub", "gitlab": "GitLab", "bitbucket": "Bitbucket", "dev.azure": "Azure DevOps", "codeberg": "Codeberg"] where h.contains(k) { return v }
        return h.contains(".") && !h.hasPrefix(".") ? h : "the server"
    }
    static func detail(_ t: Tree) -> Tree {
        var t = t
        t.place.work = GitPlaces.count(t.place)
        if let b = t.place.branch { t.onServer = GitPlaces.run(t.id, ["for-each-ref", "--count=1", "--format=x", "refs/remotes/*/" + b])?.isEmpty == false }
        t.host = GitPlaces.run(t.id, ["remote", "get-url", "origin"]).flatMap { hostName($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        t.commits = Commits.of(t.place, main: t.place.work?.main)
        t.lastCommit = GitPlaces.run(t.id, ["log", "-1", "--format=%ct"]).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.map { Date(timeIntervalSince1970: $0) }
        if t.place.branch == nil { t.loose = GitPlaces.run(t.id, ["rev-list", "--count", "HEAD", "--not", "--branches", "--remotes", "--tags"]).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 1 }
        return t
    }

    func find(in folders: [String]) -> [Tree] {
        var list = Self.projects(in: folders).flatMap(Self.trees)
        var seen = Set<String>(); list = list.filter { seen.insert($0.id).inserted }
        let lock = NSLock(), start = list
        DispatchQueue.concurrentPerform(iterations: start.count) { i in let t = Self.detail(start[i]); lock.lock(); list[i] = t; lock.unlock() }
        let roots = list.map(\.id), users = self.users(of: roots), programs = Self.programs(in: roots)
        for i in list.indices {
            list[i].users = users[list[i].id] ?? []; list[i].programs = programs[list[i].id] ?? []
            list[i].holds = roots.contains { $0 != list[i].id && Self.inside($0, list[i].id) }
        }
        return list.sorted { ($0.place.project, $0.place.name) < ($1.place.project, $1.place.name) }
    }

    /// Everyone who worked in each folder. A session counts until it is archived.
    func users(of roots: [String]) -> [String: [TreeUser]] {
        var out: [String: [String: TreeUser]] = [:]
        for s in records.everySession() where !s.archived {
            for f in s.folders { if let r = roots.filter({ Self.inside(f, $0) }).max(by: { $0.count < $1.count }) { out[r, default: [:]][s.id] = TreeUser(id: s.id, title: s.title, tool: .claude, last: s.last) } }
        }
        for (r, ids) in codex.users(of: roots) { for id in ids { out[r, default: [:]][CodexRecords.prefix + id] = TreeUser(id: CodexRecords.prefix + id, title: codex.title(id), tool: .codex, last: codex.lastActivity(id)) } }
        return out.mapValues { $0.values.sorted { ($0.last ?? .distantPast, $0.id) > ($1.last ?? .distantPast, $1.id) } }
    }

    /// Room on the disk, with everything git ignores.
    static func size(_ path: String) -> UInt64? {
        let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/du"); p.arguments = ["-sk", path]; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let t = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        return t.split(separator: "\t").first.flatMap { UInt64($0) }.map { $0 * 1024 }
    }

    enum Outcome: Equatable { case deleted, skipped(String) }
    /// Puts a worktree in the Trash and takes it off git's list. The branch and its commits stay in the project.
    /// Everything is looked at again first, because a session may have started in it since the page was drawn.
    func delete(_ old: Tree, evenWithChanges: Bool, evenIfUsed: Bool = false, warned: Bool = false) -> Outcome {
        guard var t = Self.trees(of: old.main).first(where: { $0.id == old.id }) else { return .skipped("It is no longer there") }
        t = Self.detail(t); t.programs = Self.programs(in: [t.id])[t.id] ?? []
        t.holds = Self.trees(of: t.main).contains { $0.id != t.id && Self.inside($0.id, t.id) }
        if !evenIfUsed, !warned, let u = users(of: [t.id])[t.id]?.first { return .skipped("\(u.title) works in it") }
        if t.fixed || (t.blocked && !warned) { return .skipped(t.caution ?? "It is in use") }
        // The person has read what would be lost. Only that may be lost.
        if warned, let n = t.programs.first(where: { !old.programs.contains($0) }) { return .skipped("\(n) has started running in it") }
        if warned, let s = old.seen, GitPlaces.run(t.id, ["status", "--porcelain", "-z", "--untracked-files=all", "--no-renames"]) != s { return .skipped("Its files changed since you looked, so nothing was done") }
        if warned, t.place.work == nil { return .skipped("Its changes could not be counted") }
        if let c = t.caution, !(evenWithChanges || warned) || (t.place.work?.changes ?? 0) > (old.place.work?.changes ?? 0) || t.loose > old.loose { return .skipped(c) }
        guard t.id != t.main, FileManager.default.fileExists(atPath: t.id + "/.git") else { return .skipped("It is not a worktree") }
        do { try FileManager.default.trashItem(at: URL(fileURLWithPath: t.id), resultingItemURL: nil) } catch { return .skipped("macOS would not move it to the Trash") }
        _ = GitPlaces.run(t.main, ["worktree", "remove", t.id])        // the folder is gone, so this only clears the entry
        return .deleted
    }
}
