import Foundation
import Darwin

/// Which tool a session belongs to.
enum Tool: String { case claude = "Claude", codex = "Codex" }

/// What the Codex app itself uses: its windows, and the one program that runs all of its sessions.
struct CodexApp {
    var memory: UInt64 = 0, average = 0.0, gpu = 0.0
    var graphicsMemory: UInt64 = 0, graphicsAverage = 0.0, graphicsGPU = 0.0
    var main: Item.Part?
    var running: Bool { main != nil }
    /// For quitting it like any other app.
    var asApp: Outside? { main.map { Outside(id: "codex-app", name: "Codex", detail: "App", kind: .app, memory: memory + graphicsMemory, main: $0) } }
}

/// What Codex writes down on this Mac: session names, whether one is working, and its browser tabs. Conversations are not kept.
final class CodexRecords {
    static let prefix = "codex_"
    static func isSession(_ id: String) -> Bool { id.hasPrefix(prefix) }
    /// The link that opens a session in the Codex app.
    static func link(_ id: String) -> URL? { isSession(id) ? URL(string: "codex://threads/\(id.dropFirst(prefix.count))") : nil }

    private let home: String, logs: String
    init(home: String = NSHomeDirectory() + "/.codex", logs: String = NSHomeDirectory() + "/Library/Logs/com.openai.codex") { self.home = home; self.logs = logs }

    struct Tab { let id: String; let opened: Date; let talk: String; var url: String?; var times: [Date] }
    private final class Rollout { let path: String; let tail: LineTail; var busy: Bool?, since: Date?; init(_ p: String, _ t: LineTail) { path = p; tail = t } }

    private var names: [String: String] = [:], namesAt: Date?
    private var roots: [String: String] = [:]            // a helper of a session counts as that session
    private var paths: [String: String] = [:], pathsAt = Date.distantPast
    private var rollouts: [String: Rollout] = [:]
    private var logTails: [String: LineTail] = [:], logsAt = Date.distantPast, logOwner: pid_t = 0
    private var talks: [String: String] = [:]            // a new session's first name for itself -> its final one
    private var tabs: [String: Tab] = [:]
    private(set) var opens: [PageOpen] = []
    private(set) var lastStep: [String: (time: Date, text: String)] = [:]
    private(set) var worked: [String: [String]] = [:]    // folders its commands went to, the latest first
    private var openedIn: [String: String] = [:]
    private let iso: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()

    // MARK: sessions

    private static func sessionID(_ path: String) -> String? {
        let n = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard n.hasPrefix("rollout-"), path.hasSuffix(".jsonl"), n.count > 36 else { return nil }
        let id = String(n.suffix(36)); return UUID(uuidString: id) == nil ? nil : id
    }

    /// Codex holds the file of every session it has loaded open.
    func loaded(by pid: pid_t) -> [String: String] {
        var out: [String: String] = [:]
        for p in Sys.openFiles(pid) where p.hasSuffix(".jsonl") { if let id = Self.sessionID(p) { out[id] = p; paths[id] = p } }
        return out
    }

    private func path(_ id: String) -> String? {
        if let p = paths[id] { return p }
        guard Date().timeIntervalSince(pathsAt) > 60 else { return nil }
        pathsAt = Date()
        for dir in ["sessions", "archived_sessions"] {
            guard let walk = FileManager.default.enumerator(atPath: home + "/" + dir) else { continue }
            for case let f as String in walk { if let i = Self.sessionID(f) { paths[i] = home + "/" + dir + "/" + f } }
        }
        return paths[id]
    }

    /// The session a helper works for, from the first line of its file. A session itself answers with its own id.
    func root(_ id: String) -> String {
        if let r = roots[id] { return r }
        guard let p = path(id), let h = FileHandle(forReadingAtPath: p) else { return id }
        defer { try? h.close() }
        let head = String(decoding: (try? h.read(upToCount: 6000)) ?? Data(), as: UTF8.self)
        func field(_ k: String) -> String? {
            guard let r = head.range(of: "\"\(k)\":\"") else { return nil }
            let v = String(head[r.upperBound...].prefix(36)); return UUID(uuidString: v) == nil ? nil : v
        }
        if let c = head.range(of: "\"cwd\":\"") { openedIn[id] = String(head[c.upperBound...].prefix { $0 != "\"" }) }
        let r = field("session_id") ?? field("parent_thread_id") ?? id
        roots[id] = r; return r
    }

    func title(_ id: String) -> String {
        let file = home + "/session_index.jsonl", at = (try? FileManager.default.attributesOfItem(atPath: file)[.modificationDate]) as? Date
        if at != namesAt {
            namesAt = at; names = [:]
            for line in (FileManager.default.contents(atPath: file) ?? Data()).split(separator: 10) {
                if let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let i = d["id"] as? String, let n = d["thread_name"] as? String, !n.isEmpty { names[i] = n }
            }
        }
        return names[id] ?? "New Codex session"
    }
    func lastActivity(_ id: String) -> Date? { path(id).flatMap { (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate]) as? Date } }

    /// Whether it is working, and since when. Reads only what is new, and at first only the end of the file.
    func state(_ id: String, path: String) -> (busy: Bool, since: Date?) {
        if rollouts[id]?.path != path {
            let size = ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.uint64Value ?? 0
            for part in [1, 8, 64] as [UInt64] {
                let from = size > part << 20 ? size - part << 20 : 0
                let r = Rollout(path, LineTail(path, from: from)); rollouts[id] = r; read(r, id)
                if r.busy != nil || from == 0 { break }
            }
        } else if let r = rollouts[id] { read(r, id) }
        guard let r = rollouts[id] else { return (false, nil) }
        // A task so long that its start is out of reach: it is working if it wrote something in the last minute.
        return (r.busy ?? (lastActivity(id).map { Date().timeIntervalSince($0) < 60 } ?? false), r.since)
    }

    private func read(_ r: Rollout, _ id: String) {
        let me = Self.prefix + root(id)
        r.tail.newLines(containing: "\"timestamp\":\"") { line in
            let head = String(decoding: line.prefix(260), as: UTF8.self)
            func time() -> Date? { head.range(of: "\"timestamp\":\"").flatMap { a in head[a.upperBound...].firstIndex(of: "\"").flatMap { iso.date(from: String(head[a.upperBound..<$0])) } } }
            if head.contains("\"type\":\"event_msg\"") {
                if head.contains("\"type\":\"task_started\"") { r.busy = true; r.since = time() }
                else if head.contains("\"type\":\"task_complete\"") || head.contains("\"type\":\"turn_aborted\"") { r.busy = false; r.since = time() }
            } else if head.contains("tool_call\"") || head.contains("function_call\"") {
                guard line.count < 400_000, let t = time() else { return }
                let text = String(decoding: line, as: UTF8.self)
                went(text, me)
                guard text.contains("cua.") || text.contains("tab.") else { return }
                step(text, t, me)
            }
        }
    }

    func opened(_ id: String) -> String? { _ = root(id); return openedIn[id] }
    private static let goes = try! NSRegularExpression(pattern: #"(?:\bcd |-C |workdir\\?"?: ?\\?["'`])((?:~|/)[^\s;&|`"'\\)}]{2,300})"#)
    private func went(_ s: String, _ session: String) {
        for m in Self.goes.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            guard let r = Range(m.range(at: 1), in: s) else { continue }
            let f = (String(s[r]) as NSString).expandingTildeInPath
            worked[session] = Array(([f] + (worked[session] ?? []).filter { $0 != f }).prefix(6))
        }
    }

    private func step(_ s: String, _ time: Date, _ session: String) {
        var text: String?
        for call in ["createBrowserTab(", ".goto("] {
            guard let r = s.range(of: call) else { continue }
            text = "Opened a page"
            if let u = s[r.upperBound...].prefix(400).range(of: #"(https?|file)://[^'"`\\\s)]+"#, options: .regularExpression) { opens.append(PageOpen(time: time, session: session, url: String(s[u]))) }
            break
        }
        if text == nil {
            text = s.contains(".screenshot(") ? "Took a screenshot" : s.contains(".typeText(") || s.contains(".pressKey(") ? "Typed on the page"
                : s.contains(".click(") ? "Clicked on the page" : s.contains(".scroll") ? "Scrolled the page" : s.contains(".getAXState(") || s.contains(".getTab(") ? "Read the page" : nil
        }
        if opens.count > 500 { opens.removeFirst(250) }
        if let text, time >= (lastStep[session]?.time ?? .distantPast) { lastStep[session] = (time, text) }
    }

    // MARK: worktrees

    private var visits: [String: (tail: LineTail, roots: Set<String>)] = [:], visitRoots: Set<String> = []
    /// Which sessions sent commands to these folders. Archived ones are not looked at. After the first time only new lines are read.
    func users(of roots: [String]) -> [String: Set<String>] {
        if !Set(roots).isSubset(of: visitRoots) { visits = [:]; visitRoots = Set(roots) }
        guard !visitRoots.isEmpty else { return [:] }
        // A command may name the folder in full, from home, or from the project: .claude/worktrees/name
        let home = NSHomeDirectory()
        let names: [(root: String, says: [String])] = visitRoots.map { r in (r, [r] + (r.hasPrefix(home + "/") ? ["~" + r.dropFirst(home.count)] : []) + (r.range(of: "worktrees/", options: .backwards).map { [String(r[$0.lowerBound...])] } ?? [])) }
        let markers = Set(names.map { $0.says.last!.hasPrefix("worktrees/") ? "worktrees/" : ($0.root as NSString).lastPathComponent })
        func says(_ s: String, _ what: String) -> Bool {
            var from = s.startIndex
            while let r = s.range(of: what, range: from..<s.endIndex) {       // search is not search-2
                if r.upperBound == s.endIndex || !(s[r.upperBound].isLetter || s[r.upperBound].isNumber || "-_.".contains(s[r.upperBound])) { return true }
                from = r.upperBound
            }
            return false
        }
        var files: [String] = []
        if let walk = FileManager.default.enumerator(atPath: sessionsFolder) { for case let f as String in walk where f.hasSuffix(".jsonl") { files.append(sessionsFolder + "/" + f) } }
        for f in files { if let i = Self.sessionID(f) { paths[i] = f } }
        let old = visits, lock = NSLock(); var new: [String: (tail: LineTail, roots: Set<String>)] = [:], next = 0
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            while true {
                lock.lock(); let i = next; next += 1; lock.unlock()
                guard i < files.count else { return }
                var hit = old[files[i]]?.roots ?? [], tails = old[files[i]].map { [$0.tail] } ?? []
                let all = markers.sorted()
                // The first marker keeps the place in the file; others read the same new part on their own.
                let size = ((try? FileManager.default.attributesOfItem(atPath: files[i])[.size]) as? NSNumber)?.uint64Value ?? 0
                let main = tails.first ?? LineTail(files[i]), from = main.position
                if size != from { tails = all.indices.map { $0 == 0 ? main : LineTail(files[i], from: from) } } else { tails = [] }
                for (t, m) in zip(tails, all) {
                    t.newLines(containing: m) { line in
                        guard hit.count < names.count, line.count < 2_000_000 else { return }
                        let head = String(decoding: line.prefix(260), as: UTF8.self)
                        guard head.contains("tool_call\"") || head.contains("function_call\"") || head.contains("\"session_meta\"") || head.contains("\"turn_context\"") else { return }
                        let s = String(decoding: line, as: UTF8.self)
                        for n in names where !hit.contains(n.root) && n.says.contains(where: { says(s, $0) }) { hit.insert(n.root) }
                    }
                }
                lock.lock(); new[files[i]] = (main, hit); lock.unlock()
            }
        }
        visits = new
        var out: [String: Set<String>] = [:]
        for (f, v) in new { guard let id = Self.sessionID(f) else { continue }; for r in v.roots where roots.contains(r) { out[r, default: []].insert(root(id)) } }
        return out
    }
    private var sessionsFolder: String { home + "/sessions" }

    // MARK: browser tabs

    /// The tabs open in the app's own browser now, from the app's log.
    func openTabs(app: Item.Part) -> [Tab] {
        if logOwner != app.pid { logOwner = app.pid; logTails = [:]; tabs = [:]; logsAt = .distantPast }
        if Date().timeIntervalSince(logsAt) > 30 {
            logsAt = Date()
            var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
            var day = max(app.start.addingTimeInterval(-86400), Date().addingTimeInterval(-14 * 86400))
            while day < Date().addingTimeInterval(86400) {
                let c = cal.dateComponents([.year, .month, .day], from: day), dir = String(format: "%@/%04d/%02d/%02d", logs, c.year!, c.month!, c.day!)
                for f in ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted() where f.contains("-\(app.pid)-t") && logTails[dir + "/" + f] == nil { logTails[dir + "/" + f] = LineTail(dir + "/" + f) }
                day += 86400
            }
        }
        for path in logTails.keys.sorted() {
            logTails[path]!.newLines(containing: "conversationId=") { line in
                guard line.count < 8000 else { return }
                let s = String(decoding: line, as: UTF8.self)
                func field(_ k: String) -> String? { s.range(of: " \(k)=").map { String(s[$0.upperBound...].prefix { $0 != " " }) } }
                guard let talk = field("conversationId") else { return }
                if let route = field("ownerRoutePath"), route.hasPrefix("/local/") { talks[talk] = String(route.dropFirst(7).prefix(36)) }
                guard s.contains("[browser-sidebar-manager]"), let t = iso.date(from: String(s.prefix { $0 != " " })), t >= app.start else { return }
                if s.contains("browser tab lifecycle action=opened"), let id = field("browserTabId") { tabs[id] = Tab(id: id, opened: t, talk: talk, url: nil, times: [t]) }
                else if s.contains("browser tab lifecycle action=closed"), let id = field("browserTabId") { tabs[id] = nil }
                else if s.contains("browser sidebar dom-ready"), let id = tabs.values.filter({ $0.talk == talk }).max(by: { $0.opened < $1.opened })?.id { tabs[id]!.times.append(t); tabs[id]!.url = field("url") }
            }
        }
        return tabs.values.sorted { ($0.opened, $0.id) < ($1.opened, $1.id) }
    }
    func session(of t: Tab) -> String? {
        let id = talks[t.talk] ?? t.talk
        return UUID(uuidString: id) == nil ? nil : Self.prefix + root(id)
    }

    /// The page process of each tab. Codex's own windows look the same from outside, so a page counts only when it started at the very
    /// moment the log says that tab opened or loaded. Anything less certain stays with the app and gets no off button.
    static func match(_ tabs: [Tab], pages: [(pid: pid_t, start: Date, memory: UInt64)], appStart: Date) -> [String: (pid: pid_t, sure: Bool)] {
        var taken = Set<pid_t>(), out: [String: (pid: pid_t, sure: Bool)] = [:]
        for t in tabs {
            let near = pages.filter { p in !taken.contains(p.pid) && p.start.timeIntervalSince(appStart) > 20 && t.times.contains { (-3.0...1.5).contains(p.start.timeIntervalSince($0)) } }
            guard let best = near.max(by: { ($0.memory, $0.pid) < ($1.memory, $1.pid) }) else { continue }
            taken.insert(best.pid); out[t.id] = (best.pid, near.count == 1)
        }
        return out
    }
}
