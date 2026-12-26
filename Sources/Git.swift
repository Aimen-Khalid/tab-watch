import Foundation

/// Where a session works: the project, its branch, and the folder when that is a worktree of its own.
struct Place: Equatable {
    let root: String             // the top folder of the checkout
    let project: String
    let branch: String?          // nil when no branch is checked out
    let commit: String?          // then, the start of the commit
    let isWorktree: Bool
    var name: String { branch ?? commit.map { "No branch, at \($0)" } ?? "No branch" }
    var shortRoot: String { let h = NSHomeDirectory(); return root.hasPrefix(h + "/") ? "~" + root.dropFirst(h.count) : root }
}

/// Reads the two small files git keeps for this, without running git. It works beside the scan and never holds it up, because macOS may
/// first ask the person whether this app may look into Documents or on the Desktop, and waits for the answer.
final class GitPlaces {
    private var known: [String: (place: Place?, at: Date)] = [:], asked = Set<String>()
    private let lock = NSLock(), queue = DispatchQueue(label: "git", qos: .utility)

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
        return out
    }
}
