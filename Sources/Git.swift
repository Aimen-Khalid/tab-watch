import Foundation

/// Where a session works: the project, its branch, and the folder when that is a worktree of its own.
struct Place: Equatable {
    let root: String             // the top folder of the checkout
    let project: String
    let branch: String?          // nil when no branch is checked out
    let commit: String?          // then, the start of the commit
    let isWorktree: Bool
    var work: Work? = nil        // nil until it has been counted
    struct Work: Equatable { var changes: Int; var main: String?; var commits: Int?; var unpushed: Int? }
    /// How far the work is, in words: commits first, then what is not committed yet.
    var progress: [String] {
        guard let w = work else { return [] }
        func n(_ c: Int, _ one: String, _ many: String) -> String { c == 1 ? "1 " + one : "\(c.formatted()) " + many }
        var out: [String] = []
        if let c = w.commits, let m = w.main { out.append(c == 0 ? "No commits beyond \(m)" : n(c, "commit", "commits") + " beyond \(m)") }
        else if let u = w.unpushed { out.append(u == 0 ? "All commits pushed" : n(u, "commit", "commits") + " not pushed") }
        out.append(w.changes == 0 ? "No uncommitted changes" : n(w.changes, "uncommitted change", "uncommitted changes"))
        return out
    }
    var name: String { branch ?? commit.map { "No branch, at \($0)" } ?? "No branch" }
    var shortRoot: String { let h = NSHomeDirectory(); return root.hasPrefix(h + "/") ? "~" + root.dropFirst(h.count) : root }
}

/// The branch comes from two small files git keeps, without running git. The counts need git itself, so they are only made while somebody looks. It works beside the scan and never holds it up, because macOS may
/// first ask the person whether this app may look into Documents or on the Desktop, and waits for the answer.
final class GitPlaces {
    private var known: [String: (place: Place?, at: Date)] = [:], asked = Set<String>()
    private var counted: [String: (work: Place.Work?, at: Date, head: String)] = [:], counting = Set<String>()
    var watched = false          // the window is open
    private let lock = NSLock(), counter = DispatchQueue(label: "git-count", qos: .utility), queue = DispatchQueue(label: "git", qos: .utility)

    /// The last known answer. A new look is started when that is older than ten seconds.
    func place(_ folder: String) -> Place? {
        lock.lock(); defer { lock.unlock() }
        let k = known[folder]
        if asked.isEmpty || !asked.contains(folder), k.map({ Date().timeIntervalSince($0.at) > 10 }) ?? true {
            asked.insert(folder)
            queue.async { [self] in
                let p = Self.look(folder)
                lock.lock(); known[folder] = (p, Date()); asked.remove(folder)
                if known.count > 400 { known = known.filter { Date().timeIntervalSince($0.value.at) < 60 } }
                lock.unlock()
            }
        }
        return k?.place
    }

    /// Every 20 seconds while the window is open, and at once when the branch changes.
    private func work(_ p: Place) -> Place.Work? {
        let head = p.name
        lock.lock(); defer { lock.unlock() }
        let k = counted[p.root]
        if watched, !counting.contains(p.root), k == nil || k!.head != head || Date().timeIntervalSince(k!.at) > 20 {
            counting.insert(p.root)
            counter.async { [self] in
                let w = Self.count(p)
                lock.lock(); counted[p.root] = (w, Date(), head); counting.remove(p.root); lock.unlock()
            }
        }
        return k?.head == head ? k!.work : nil
    }

    /// The real git. The one in /usr/bin would offer to install Apple's tools on a Mac that has none.
    static let program = ["/Library/Developer/CommandLineTools/usr/bin/git", "/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"].first { FileManager.default.isExecutableFile(atPath: $0) }
    /// It takes no locks and starts no helper of the project.
    static func run(_ root: String, _ args: [String]) -> String? {
        guard let program else { return nil }
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: program); p.arguments = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-C", root] + args
        p.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15, execute: stop)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit(); stop.cancel()
        return p.terminationStatus == 0 ? text : nil
    }
    static func count(_ p: Place) -> Place.Work? {
        guard let status = run(p.root, ["status", "--porcelain"]) else { return nil }
        func number(_ a: [String]) -> Int? { run(p.root, a).flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        func exists(_ r: String) -> Bool { run(p.root, ["rev-parse", "-q", "--verify", r]) != nil }
        var w = Place.Work(changes: status.split(separator: "\n").count)
        let said = run(p.root, ["symbolic-ref", "-q", "refs/remotes/origin/HEAD"]).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst("refs/remotes/origin/".count)) }
        w.main = said ?? ["main", "master"].first { exists("refs/heads/" + $0) }
        if let m = w.main, let b = p.branch, b != m {
            // What is on main here or on the server is not this branch's own.
            let known = ["refs/heads/" + m, "refs/remotes/origin/" + m].filter(exists)
            if !known.isEmpty { w.commits = number(["rev-list", "--count", "HEAD", "--not"] + known) }
        } else if p.branch != nil { w.unpushed = number(["rev-list", "--count", "@{upstream}..HEAD"]) }
        return w
    }

    static func look(_ folder: String) -> Place? {
        func text(_ p: String) -> String? { FileManager.default.contents(atPath: p).map { String(decoding: $0.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } }
        var root = (folder as NSString).standardizingPath
        for _ in 0..<40 {
            let dot = root + "/.git"; var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: dot, isDirectory: &isFolder) {
                var store = dot
                if !isFolder.boolValue {
                    guard let t = text(dot), t.hasPrefix("gitdir: ") else { return nil }
                    let to = String(t.dropFirst(8)); store = to.hasPrefix("/") ? to : ((root + "/" + to) as NSString).standardizingPath
                }
                guard let head = text(store + "/HEAD") else { return nil }
                let split = store.range(of: "/.git/worktrees/"), project = split.map { String(store[..<$0.lowerBound]) } ?? root
                let ref = "ref: refs/heads/"
                return Place(root: root, project: (project as NSString).lastPathComponent, branch: head.hasPrefix(ref) ? String(head.dropFirst(ref.count)) : nil,
                             commit: head.hasPrefix("ref:") ? nil : String(head.prefix(7)), isWorktree: split != nil)
            }
            if root == "/" || root.isEmpty { return nil }
            root = (root as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// The folders in order of what they prove: where its programs run now, where it has worked, where it was opened. The first is only
    /// joined by others that are also evidence of work, and the folder it was opened in counts when there is nothing better.
    func places(running: [String], worked: [String], opened: String?) -> [Place] {
        var out: [Place] = []
        for f in running + worked { if let p = place(f), !out.contains(where: { $0.root == p.root }) { out.append(p) } }
        // Looking something up in the main checkout is common while the work is in a worktree.
        if out.contains(where: \.isWorktree) { out = out.filter(\.isWorktree) + out.filter { !$0.isWorktree } }
        if out.isEmpty, let o = opened, let p = place(o) { out = [p] }
        return out.enumerated().map { i, p in var p = p; if i < 3 { p.work = work(p) }; return p }
    }
}
