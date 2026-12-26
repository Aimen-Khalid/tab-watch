import Foundation

/// Reads only the new part of a growing file, and only the lines that contain a marker.
final class LineTail {
    let path: String
    private var offset: UInt64 = 0
    var position: UInt64 { offset }
    init(_ path: String, from: UInt64 = 0) { self.path = path; offset = from }

    func newLines(containing marker: String, _ body: (Data) -> Void) {
        let size = ((try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber)?.uint64Value ?? 0
        if size < offset { offset = 0 }          // the file was rotated
        guard size > offset, let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        let needle = Array(marker.utf8)
        while offset < size {
            var more = false
            autoreleasepool {
                try? h.seek(toOffset: offset)
                guard let chunk = try? h.read(upToCount: 8 << 20), let last = chunk.lastIndex(of: 10) else { return }
                chunk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    let base = raw.baseAddress!, end = last + 1
                    var pos = 0
                    while pos < end, let hit = memmem(base + pos, end - pos, needle, needle.count) {
                        let at = base.distance(to: UnsafeRawPointer(hit))
                        var s = at; while s > 0, raw[s - 1] != 10 { s -= 1 }
                        var e = at; while raw[e] != 10 { e += 1 }
                        body(Data(raw[s..<e]))
                        pos = e + 1
                    }
                }
                offset += UInt64(last + 1); more = true
            }
            if !more { break }
        }
    }
}

struct SessionInfo {
    var id: String
    var title: String
    var pid: pid_t?          // nil when Claude has put the session to sleep
    var busy = false
    var since: Date?         // when it last changed between working and idle
}

struct PageOpen { let time: Date; let session: String; let url: String }

/// What Claude itself writes down on this Mac: session names, browser steps, and which session was in use.
final class Records {
    private let home = NSHomeDirectory()
    private let appData: String
    init(appData: String = NSHomeDirectory() + "/Library/Application Support/Claude/claude-code-sessions") { self.appData = appData }
    private var tails: [String: LineTail] = [:]
    private var titles: [String: (title: String, cli: String?, last: Date?, opened: String?, worked: [String])] = [:]
    private var lastGood: [String: (title: String, cli: String?, last: Date?, opened: String?, worked: [String])] = [:]    // for the moment in which Claude writes the file anew
    private var files: [String: String] = [:]        // session id -> its record file
    private var filesReadAt = Date.distantPast
    private(set) var opens: [PageOpen] = []
    private(set) var closes: [(time: Date, session: String)] = []
    private(set) var lastStep: [String: (time: Date, text: String)] = [:]
    private(set) var warm: [(time: Date, session: String)] = []
    private let logTime: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"; return f
    }()

    private func json(_ path: String) -> [String: Any]? {
        guard let d = FileManager.default.contents(atPath: path) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    func liveSessions() -> [SessionInfo] {
        let dir = home + "/.claude/sessions"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { name in
            guard let d = json(dir + "/" + name), let pid = d["pid"] as? Int, kill(pid_t(pid), 0) == 0,
                  let id = d["hostSessionId"] as? String else { return nil }
            return SessionInfo(id: id, title: title(id) ?? (d["name"] as? String) ?? "Untitled session",
                               pid: pid_t(pid), busy: (d["status"] as? String) != "idle",
                               since: (d["statusUpdatedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) })
        }
    }

    private func indexFiles() {
        guard Date().timeIntervalSince(filesReadAt) > 60 else { return }
        filesReadAt = Date()
        titles = [:]                                   // titles can be renamed
        guard let walk = FileManager.default.enumerator(atPath: appData) else { return }
        for case let p as String in walk where p.hasSuffix(".json") {
            let name = ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            if name.hasPrefix("local_") { files[name] = appData + "/" + p }
        }
    }

    private func record(_ id: String) -> (title: String, cli: String?, last: Date?, opened: String?, worked: [String])? {
        indexFiles()
        if let t = titles[id] { return t }
        guard let f = files[id], let d = json(f), let t = d["title"] as? String else { return lastGood[id] }
        titles[id] = (t, d["cliSessionId"] as? String, (d["lastActivityAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }, d["cwd"] as? String, d["shellFolders"] as? [String] ?? [])
        lastGood[id] = titles[id]
        return titles[id]
    }

    /// Every session Claude knows, with all folders it worked in.
    func everySession() -> [(id: String, title: String, archived: Bool, last: Date?, folders: [String])] {
        filesReadAt = .distantPast; indexFiles()
        return files.compactMap { id, path in
            guard let d = json(path) else { return nil }
            let written = (d["writtenBranches"] as? [String] ?? []).compactMap { $0.split(separator: "\0").first.map(String.init) }
            let folders = [d["cwd"], d["worktreePath"]].compactMap { $0 as? String } + (d["shellFolders"] as? [String] ?? []) + written
            return (id, d["title"] as? String ?? "Untitled session", d["isArchived"] as? Bool ?? false, (d["lastActivityAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }, folders)
        }
    }

    func title(_ id: String) -> String? { record(id)?.title }
    func lastActivity(_ id: String) -> Date? { record(id)?.last }
    func folders(_ id: String) -> (opened: String?, worked: [String]) { record(id).map { ($0.opened, $0.worked) } ?? (nil, []) }

    /// Reads new browser steps. Files untouched since `since` (when Claude opened) cannot explain a page that is open now.
    func refresh(sessions: Set<String>, since: Date) {
        let projects = home + "/.claude/projects"
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(atPath: projects)) ?? []
        var jobs: [(tail: LineTail, session: String)] = []
        func add(_ path: String, _ id: String) {
            guard let m = (try? fm.attributesOfItem(atPath: path)[.modificationDate]) as? Date, m >= since else { return }
            jobs.append((tail(path), id))
        }
        for id in sessions {
            guard let cli = record(id)?.cli else { continue }
            for dir in dirs {
                let base = projects + "/" + dir + "/" + cli
                add(base + ".jsonl", id)
                for sub in (try? fm.contentsOfDirectory(atPath: base + "/subagents")) ?? [] where sub.hasSuffix(".jsonl") {
                    add(base + "/subagents/" + sub, id)
                }
            }
        }
        // Up to four files at once, so the first read is quick without loading every core.
        var results = [[(String, [String: Any], Date)]](repeating: [], count: jobs.count)
        let lock = NSLock(); var next = 0
        DispatchQueue.concurrentPerform(iterations: min(4, jobs.count)) { _ in
            while true {
                lock.lock(); let i = next; next += 1; lock.unlock()
                guard i < jobs.count else { return }
                let r = Self.readSteps(jobs[i].tail)
                lock.lock(); results[i] = r; lock.unlock()
            }
        }
        for (i, r) in results.enumerated() { for s in r { step(s.0, s.1, s.2, jobs[i].session) } }
    }

    private func tail(_ path: String) -> LineTail {
        if let t = tails[path] { return t }
        let t = LineTail(path); tails[path] = t; return t
    }

    func readAppLog() {
        tail(home + "/Library/Logs/Claude/main.log").newLines(containing: "[WarmLifecycle:preview] Warming up session ") { line in
            guard let s = String(data: line, encoding: .utf8), let t = logTime.date(from: String(s.prefix(19))),
                  let id = s.components(separatedBy: "Warming up session ").last?.trimmingCharacters(in: .whitespaces) else { return }
            warm.append((t, id))
        }
    }

    private static func readSteps(_ tail: LineTail) -> [(String, [String: Any], Date)] {
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [(String, [String: Any], Date)] = []
        tail.newLines(containing: "\"mcp__Claude_Browser__") { line in
            guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let ts = o["timestamp"] as? String, let time = iso.date(from: ts),
                  let content = (o["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return }
            for b in content where b["type"] as? String == "tool_use" {
                guard let name = b["name"] as? String, name.hasPrefix("mcp__Claude_Browser__") else { continue }
                out.append((String(name.dropFirst(21)), b["input"] as? [String: Any] ?? [:], time))
            }
        }
        return out
    }

    private func step(_ tool: String, _ input: [String: Any], _ time: Date, _ session: String) {
        if tool == "browser_batch" {
            for a in input["actions"] as? [[String: Any]] ?? [] {
                step(a["name"] as? String ?? "", a["input"] as? [String: Any] ?? [:], time, session)
            }
            return
        }
        if tool == "preview_start" || tool == "navigate", let url = input["url"] as? String, url != "back", url != "forward" {
            opens.append(PageOpen(time: time, session: session, url: url))
        }
        if tool == "tabs_close" { closes.append((time, session)) }
        let text: String
        switch tool {
        case "preview_start", "navigate": text = "Opened a page"
        case "computer":
            switch input["action"] as? String ?? "" {
            case "screenshot", "zoom": text = "Took a screenshot"
            case "type", "key": text = "Typed on the page"
            case "scroll", "scroll_to": text = "Scrolled the page"
            case "wait": text = "Waited for the page"
            default: text = "Clicked on the page"
            }
        case "read_page", "get_page_text", "find": text = "Read the page"
        case "javascript_tool": text = "Ran a check on the page"
        case "read_console_messages", "read_network_requests", "preview_logs": text = "Checked the page for errors"
        case "form_input", "file_upload": text = "Filled in the page"
        case "resize_window": text = "Resized the page"
        case "tabs_close", "preview_stop": text = "Closed a tab"
        default: return
        }
        if time >= (lastStep[session]?.time ?? .distantPast) { lastStep[session] = (time, text) }
    }
}
