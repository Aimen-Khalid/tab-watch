import Foundation

enum Kind: String { case tab = "Browser tab", chrome = "Background browser", server = "Server" }

struct Item: Identifiable {
    let kind: Kind
    let pid: pid_t
    let start: Date
    var title: String
    var detail: String
    var memory: UInt64
    var cpu: Double
    var guess = false
    var connected = 0
    var parts: [Part]                // everything that must close with it
    var ports: Set<Int> = []
    var needed = false               // a page or a working session uses this server
    var leftover = false             // a helper whose own server has gone
    var average = 0.0                // CPU over the last minute, as a share of one core
    var gpu = 0.0                    // share of the graphics chip over the last minute
    var watch: Int?                  // the port a live picture comes from
    var script = ""
    var link: URL?                   // opened when its name is clicked
    struct Part { let pid: pid_t; let start: Date }
    var name: String { title }
    var id: String { "\(pid)-\(start.timeIntervalSince1970)" }
}

struct Group: Identifiable {
    let id: String
    var title: String
    var state: State
    var step: String?
    var idleSince: Date?
    var engine: [Item.Part] = []     // the session's Claude program first, then what it started. In the Codex app: only the commands it runs
    var shared = false               // it runs inside the Codex app, in one program with all the others
    var places: [Place] = []         // where it works, the surest first
    /// Nil for what could not be linked to a session of either.
    var tool: Tool? { state == .unknown ? nil : CodexRecords.isSession(id) ? .codex : .claude }
    var runsCommand = false          // it still has a command going in the background
    /// Only a quiet session with nothing open: then closing its program loses nothing but the memory it holds.
    /// A real session with anything of its own running.
    var canEnd: Bool { state != .unknown && !(engine.isEmpty && items.isEmpty) }
    var canFree: Bool { tool == .claude && state == .idle && items.isEmpty && !runsCommand && !engine.isEmpty }
    var items: [Item] = []
    var otherMemory: UInt64 = 0      // the session's own engine and helpers
    var otherCPU: Double = 0
    var otherGPU = 0.0
    var gpu: Double { items.reduce(otherGPU) { $0 + $1.gpu } }
    var finished = 0.0               // CPU of programs it ran that came and went within the last minute
    var otherAverage = 0.0           // the same over the last minute
    var average: Double { items.reduce(otherAverage + finished) { $0 + $1.average } }
    var memory: UInt64 { items.reduce(otherMemory) { $0 + $1.memory } }
    enum State: String { case working = "Working", idle = "Idle", asleep = "Not running", unknown = "" }
}

struct Snapshot {
    var groups: [Group] = []
    var appMemory: UInt64 = 0
    var graphicsMemory: UInt64 = 0
    var appCPU: Double = 0
    var appAverage = 0.0, graphicsAverage = 0.0
    var claudeRunning = false
    var codex = CodexApp()
    var squeezedCodex: UInt64 = 0
    var codexTotal: UInt64 { groups.filter { $0.tool == .codex }.reduce(codex.memory + codex.graphicsMemory) { $0 + $1.memory } }
    var codexInMemory: UInt64 { min(codexTotal - min(squeezedCodex, codexTotal), mac.used - claudeInMemory) }
    /// Without Codex the app looks as it did before.
    var hasCodex: Bool { codex.running || groups.contains { $0.tool == .codex } }
    var outside: [Outside] = []
    var mac = Sys.Memory()
    var pressure = Sys.Pressure.normal
    var fan: Fan.Reading?
    var graphicsGPU = 0.0            // drawing Claude's own tabs
    var squeezed: UInt64 = 0         // of Claude's memory, what is compressed or on the disk, at least
    /// What Claude really fills in the memory chips now.
    var claudeInMemory: UInt64 { min(total - min(squeezed, total), mac.used) }
    var load = Load()
    var heat = ProcessInfo.ThermalState.nominal
    var total: UInt64 { groups.filter { $0.tool != .codex }.reduce(appMemory + graphicsMemory) { $0 + $1.memory } }
    func groups(_ who: Who) -> [Group] { groups.filter { who.includes($0.tool) } }
    func sum(_ k: Kind, _ who: Who = .both) -> UInt64 { groups(who).flatMap(\.items).filter { $0.kind == k }.reduce(0) { $0 + $1.memory } }
    func count(_ k: Kind, _ who: Who = .both) -> Int { groups(who).flatMap(\.items).filter { $0.kind == k }.count }
    func sessionMemory(_ t: Tool) -> UInt64 { groups.filter { ($0.tool ?? .claude) == t }.reduce(0) { $0 + $1.otherMemory } }
}

final class Scanner {
    private let records = Records()
    private let codex = CodexRecords()
    private let git = GitPlaces()
    /// Whether somebody is looking. Set before a scan, on the same queue.
    var watched = false { didSet { git.watched = watched } }
    private var commands: [pid_t: (start: Date, id: String)] = [:]      // whose a command of Codex is, once known
    private let meter = LoadMeter()
    private let fan = Fan()
    private var known: [pid_t: Proc] = [:]
    private var bosses: [pid_t: (start: Date, boss: pid_t)] = [:], looks = 0
    /// Whom macOS says a program works for. That never changes while it runs, so it is asked once.
    private func boss(_ pid: pid_t, _ start: Date?) -> pid_t? {
        guard let start else { return nil }
        if let b = bosses[pid], b.start == start { return b.boss }
        guard let b = Others.responsible?(pid) else { return nil }
        bosses[pid] = (start, b); return b
    }
    private var lastOwner: [pid_t: String] = [:], endedTotal: [String: Double] = [:]
    private var lastCPU: [pid_t: (cpu: Double, at: Date)] = [:]
    static let unlinked = "unlinked"

    func scan() -> Snapshot {
        var procs: [pid_t: Proc] = [:], rate: [pid_t: Double] = [:]
        let now = Date()
        for pid in Sys.pids() {
            guard let who = Sys.identity(pid), let use = Sys.usage(pid) else { continue }
            var p: Proc
            if let old = known[pid], old.start == who.start, old.ppid == who.ppid, !old.args.isEmpty { p = old }
            else {
                let a = Sys.arguments(pid)
                p = Proc(pid: pid, ppid: who.ppid, start: who.start, args: a.args, envSession: a.session)
            }
            p.memory = use.memory; p.cpuSeconds = use.cpu; p.endedSeconds = use.ended
            p.squeezed = use.memory > use.resident ? use.memory - use.resident : 0
            if let l = lastCPU[pid], known[pid]?.start == who.start, now > l.at {
                rate[pid] = max(0, (use.cpu - l.cpu) / now.timeIntervalSince(l.at) * 100)
            }
            lastCPU[pid] = (use.cpu, now); procs[pid] = p
        }
        let earlier = known
        known = procs
        lastCPU = lastCPU.filter { procs[$0.key] != nil }; bosses = bosses.filter { procs[$0.key] != nil }; looks += 1
        let children = Dictionary(grouping: procs.values, by: \.ppid)
        func tree(_ pid: pid_t) -> [pid_t] { [pid] + (children[pid] ?? []).flatMap { tree($0.pid) } }
        func parts(_ l: [pid_t]) -> [Item.Part] { l.compactMap { p in procs[p].map { Item.Part(pid: p, start: $0.start) } } }
        func mem(_ l: [pid_t]) -> UInt64 { l.reduce(0) { $0 + (procs[$1]?.memory ?? 0) } }
        func cpu(_ l: [pid_t]) -> Double { l.reduce(0) { $0 + (rate[$1] ?? 0) } }

        var snap = Snapshot(), used = Set<pid_t>()
        var live = records.liveSessions()

        // Codex. One program runs all sessions of the app; started in a terminal, each has a program of its own.
        var codexShared = Set<pid_t>(), codexApp: Proc?
        var loaded: [String: (paths: [String: String], pid: pid_t?)] = [:]
        for p in procs.values where (p.command as NSString).lastPathComponent == "codex" {
            let isShared = p.args.contains("app-server") || p.args.contains("exec-server")
            if isShared { codexShared.insert(p.pid) }
            if codexApp == nil, isShared {
                var up = p.ppid
                while up > 1, let x = procs[up] { if x.ppid == 1, x.command.contains(".app/Contents/MacOS/") { codexApp = x }; up = x.ppid }
            }
            if !isShared, let s = p.envSession, !CodexRecords.isSession(s) { continue }       // it works for a Claude session
            for (id, path) in codex.loaded(by: p.pid) { let r = codex.root(id); loaded[r, default: ([:], nil)].paths[id] = path; if !isShared { loaded[r]!.pid = p.pid } }
        }
        for (id, l) in loaded.sorted(by: { $0.key < $1.key }) {
            let all = l.paths.map { codex.state($0.key, path: $0.value) }, working = all.filter(\.busy)
            live.append(SessionInfo(id: CodexRecords.prefix + id, title: codex.title(id), pid: l.pid, busy: !working.isEmpty,
                                    since: (working.isEmpty ? all : working).compactMap(\.since).max()))
        }
        // macOS hides whose its own programs are, such as the shell around a command. What the shell started tells.
        commands = commands.filter { procs[$0.key]?.start == $0.value.start }
        let codexBusy = live.filter { $0.busy && CodexRecords.isSession($0.id) && $0.pid == nil }
        for top in codexShared.flatMap({ children[$0] ?? [] }) where !codexShared.contains(top.pid) && commands[top.pid] == nil && top.envSession == nil {
            let system = ["/bin/", "/usr/bin/", "/sbin/", "/usr/sbin/"].contains { top.command.hasPrefix($0) } || Sys.isShell(top.command)
            if let s = tree(top.pid).lazy.compactMap({ procs[$0]?.envSession }).first(where: CodexRecords.isSession) { commands[top.pid] = (top.start, CodexRecords.prefix + codex.root(String(s.dropFirst(CodexRecords.prefix.count)))) }
            else if system, codexBusy.count == 1 { commands[top.pid] = (top.start, codexBusy[0].id) }       // only one session is working
        }
        let byPid = Dictionary(live.compactMap { s in s.pid.map { ($0, s.id) } }, uniquingKeysWith: { a, _ in a })
        func mark(_ x: Proc) -> String? {
            if let c = commands[x.pid] { return c.id }
            guard let s = x.envSession else { return nil }
            return CodexRecords.isSession(s) ? CodexRecords.prefix + codex.root(String(s.dropFirst(CodexRecords.prefix.count))) : s
        }
        var owners: [pid_t: String?] = [:]       // each program is asked about many times in one look
        func owner(_ pid: pid_t) -> String? {
            if let known = owners[pid] { return known }
            let o = findOwner(pid); owners[pid] = .some(o); return o
        }
        func findOwner(_ pid: pid_t) -> String? {
            var p = pid, hops = 0
            while p > 1, hops < 40, let x = procs[p] {
                if let s = byPid[p] ?? mark(x) { return s }
                p = x.ppid; hops += 1
            }
            // macOS starts some helpers itself, such as the pages of a Safari-type browser, but knows whom they work for.
            if let boss = boss(pid, procs[pid]?.start), boss != pid, let x = procs[boss] { return byPid[boss] ?? mark(x) }
            return nil
        }

        var found: [(String, Item)] = []

        // Hidden Chromes: driven by a script, with a throwaway profile. The person's own Chrome never matches.
        for p in procs.values where p.command.hasSuffix("/MacOS/Google Chrome") || p.command.contains("chrome-headless-shell") || p.command.hasSuffix("/MacOS/Chromium") || p.command.hasSuffix("Google Chrome for Testing") {
            guard !p.has("--type="), p.has("--remote-debugging-") || p.has("--headless") else { continue }
            let dir = p.value("--user-data-dir") ?? ""
            let own = owner(p.pid)
            guard dir.contains("/var/folders/") || dir.hasPrefix("/tmp") || dir.hasPrefix("/private/tmp") else { continue }
            let all = tree(p.pid)
            used.formUnion(all)
            let ports = all.reduce(into: Set<Int>()) { $0.formUnion(Sys.sockets($1).remoteLoopback) }
            let by = script(procs[p.ppid])
            var item = Item(kind: .chrome, pid: p.pid, start: p.start, title: purpose(procs[p.ppid]), detail: by, memory: mem(all), cpu: cpu(all), parts: parts(all), ports: ports)
            item.script = by
            if p.has("--remote-debugging-port="), let port = Watch.port(profile: dir) {
                item.watch = port
                let pages = Watch.pagesNow(port)
                if let first = pages.first {
                    item.detail = "\(by), on \(Self.label(first))\(pages.count > 1 ? " and \(pages.count - 1) more" : "")"
                    item.link = Self.web(first.url)
                    item.ports.formUnion(pages.compactMap { Self.localPort($0.url) })
                }
            }
            found.append((own ?? Self.unlinked, item))
        }

        // A hidden browser of the Safari kind has no process of its own here, only its pages and helpers.
        var webkit: [String: [Proc]] = [:]
        for p in procs.values where !used.contains(p.pid) && p.command.contains("com.apple.WebKit") { if let id = owner(p.pid) { webkit[id, default: []].append(p) } }
        for (id, list) in webkit {
            let all = list.map(\.pid), first = list.min { $0.start < $1.start }!
            used.formUnion(all)
            found.append((id, Item(kind: .chrome, pid: first.pid, start: first.start, title: "Background browser, Safari type", detail: "Run by this session", memory: mem(all), cpu: cpu(all), parts: parts(all))))
        }

        // Servers: anything a session started that listens for pages.
        var servers: [pid_t: (proc: Proc, own: String, sockets: Sys.Sockets)] = [:]
        for p in procs.values where !used.contains(p.pid) && byPid[p.pid] == nil {
            guard let own = owner(p.pid), !p.command.contains("/Claude.app/"), !codexShared.contains(p.pid) else { continue }
            let s = Sys.sockets(p.pid)
            if !s.listening.isEmpty { servers[p.pid] = (p, own, s) }
        }
        for (p, own, s) in servers.values {
            // A server started by another server is part of it, and is counted and closed with it.
            var up = p.ppid, inside = false
            while up > 1, let x = procs[up] { if servers[up] != nil { inside = true; break }; up = x.ppid }
            guard !inside, let port = s.listening.min() else { continue }
            let all = tree(p.pid).filter { !used.contains($0) }
            used.formUnion(all)
            let n = s.listening.reduce(0) { $0 + (s.connectedLocal[$1] ?? 0) }
            let name = scriptName(p) ?? (p.command as NSString).lastPathComponent
            let leftover = p.ppid == 1 && Self.helpers.contains(name)
            found.append((own, Item(kind: .server, pid: p.pid, start: p.start, title: leftover ? "Leftover helper" : "Server localhost:\(port)",
                detail: name + (n == 0 ? ", no page connected" : n == 1 ? ", 1 connection" : ", \(n) connections"),
                memory: mem(all), cpu: cpu(all), connected: n, parts: parts(all), ports: s.listening, leftover: leftover,
                link: leftover ? nil : URL(string: "http://localhost:\(port)/"))))
        }
        let serverPorts = found.reduce(into: Set<Int>()) { if $1.1.kind == .server { $0.formUnion($1.1.ports) } }
        for i in found.indices where found[i].1.kind == .chrome && found[i].1.link == nil {
            if let port = found[i].1.ports.first(where: serverPorts.contains) {
                found[i].1.detail += " on localhost:\(port)"; found[i].1.link = URL(string: "http://localhost:\(port)/")
            }
        }

        // The Claude app and the pages in its browser pane.
        let main = procs.values.first { $0.command.hasSuffix("/Claude.app/Contents/MacOS/Claude") }
        var pages: [Proc] = []
        if let main {
            snap.claudeRunning = true
            snap.appMemory += main.memory; snap.appCPU += rate[main.pid] ?? 0; used.insert(main.pid)
            for p in children[main.pid] ?? [] where p.command.contains("/Claude.app/Contents/Frameworks/") {
                used.insert(p.pid)
                if p.has("--type=gpu-process") { snap.graphicsMemory += p.memory; snap.appCPU += rate[p.pid] ?? 0 }
                else if p.has("--type=renderer"), p.has("--app-path="), !p.has("--desktop-features") { pages.append(p) }
                else { snap.appMemory += p.memory; snap.appCPU += rate[p.pid] ?? 0 }
            }
        }
        records.readAppLog()
        let since = main?.start ?? Date()
        let recentWarm = Set(records.warm.filter { $0.time >= since }.map(\.session))
        if looks < 3 || looks % 3 == 0 { records.refresh(sessions: Set(live.map(\.id)).union(found.map(\.0)).union(recentWarm).subtracting([Self.unlinked]), since: since) }
        var claimed = Set<String>()
        for p in pages.sorted(by: { $0.start < $1.start }) {
            var item = Item(kind: .tab, pid: p.pid, start: p.start, title: "Page in Claude's browser", detail: "",
                            memory: p.memory, cpu: rate[p.pid] ?? 0, parts: parts([p.pid]))
            var own = Self.unlinked
            // A page's process starts within moments of the step that opened it.
            let near = records.opens.filter { (-3.0...10.0).contains(p.start.timeIntervalSince($0.time)) }
                .min { abs($0.time.timeIntervalSince(p.start)) < abs($1.time.timeIntervalSince(p.start)) }
            if let near {
                own = near.session
                let key = "\(near.session)\(near.time)"
                item.title = Self.short(near.url); item.link = Self.web(near.url); item.ports = Set([Self.localPort(near.url)].compactMap { $0 })
                if claimed.insert(key).inserted { item.detail = "Opened by this session" }
                else { item.detail = "Extra content for the same page"; item.guess = true }
            } else if let w = records.warm.last(where: { $0.time <= p.start.addingTimeInterval(1) }),
                      p.start.timeIntervalSince(w.time) < 900 {
                own = w.session; item.guess = true
                item.detail = "You or this session likely opened it"
                if let u = records.opens.filter({ $0.session == w.session && $0.time < p.start }).max(by: { $0.time < $1.time }) {
                    // Its address is only a fair guess while that tab has not been closed since.
                    let closed = records.closes.contains { $0.session == w.session && $0.time > u.time && $0.time <= p.start }
                    if !closed { item.title = Self.short(u.url); item.link = Self.web(u.url) }
                    else if let s = found.first(where: { $0.0 == w.session && $0.1.kind == .server && $0.1.connected > 0 }), let port = s.1.ports.min() {
                        item.title = "Page in Claude's browser, probably localhost:\(port)"
                        item.link = URL(string: "http://localhost:\(port)/")
                    }
                    item.ports = Set([Self.localPort(u.url)].compactMap { $0 })
                }
            } else { item.detail = "Could not be matched to a session"; item.guess = true }
            found.append((own, item))
        }

        // The Codex app: its browser tabs, then everything else it runs for itself.
        var codexPids = Set<pid_t>(), helpers = Set<pid_t>()
        if let app = codexApp {
            let part = Item.Part(pid: app.pid, start: app.start), bundle = String(app.command.prefix(upTo: app.command.range(of: ".app/")!.upperBound))
            snap.codex.main = part
            let pages = tree(app.pid).compactMap { procs[$0] }.filter { $0.has("--type=renderer") }.map { (pid: $0.pid, start: $0.start, memory: $0.memory) }
            let open = codex.openTabs(app: part), match = CodexRecords.match(open, pages: pages, appStart: app.start)
            for t in open {
                guard let m = match[t.id], let p = procs[m.pid] else { continue }
                var item = Item(kind: .tab, pid: p.pid, start: p.start, title: t.url.map(Self.short) ?? "Page in Codex's browser", detail: "Open in Codex's browser", memory: p.memory, cpu: rate[p.pid] ?? 0, parts: parts([p.pid]))
                item.guess = !m.sure; item.link = t.url.flatMap(Self.web); item.ports = Set([t.url.flatMap(Self.localPort)].compactMap { $0 })
                used.insert(p.pid); found.append((codex.session(of: t) ?? Self.unlinked, item))
            }
            let inside = Set(tree(app.pid))
            for p in procs.values where !used.contains(p.pid) && (inside.contains(p.pid) || p.command.hasPrefix(bundle) || p.command.contains("/.codex/") || p.command.contains("/Application Support/Codex/")) && owner(p.pid) == nil {
                used.insert(p.pid); codexPids.insert(p.pid)
                if p.has("--type=gpu-process") { snap.codex.graphicsMemory += p.memory } else { snap.codex.memory += p.memory }
            }
            // Small helpers that macOS runs for it, such as its open and save window.
            for p in procs.values where !used.contains(p.pid) && owner(p.pid) == nil { if let b = boss(p.pid, p.start), b != p.pid, codexPids.contains(b) { used.insert(p.pid); snap.codex.memory += p.memory; helpers.insert(p.pid) } }
            codexPids.formUnion(helpers)
        }

        // Group by session.
        var groups: [String: Group] = [:]
        for s in live {
            var g = Group(id: s.id, title: s.title, state: s.busy ? .working : .idle)
            if !s.busy { g.idleSince = [s.since, records.lastStep[s.id]?.time].compactMap { $0 }.max() }
            if let l = records.lastStep[s.id] ?? codex.lastStep[s.id] { g.step = "\(l.text) \(Self.ago(l.time))" }
            if let pid = s.pid {
                let all = tree(pid)
                g.engine = parts(all)
                g.runsCommand = all.dropFirst().contains { Sys.isShell(procs[$0]?.command ?? "") }
            }
            else if CodexRecords.isSession(s.id) { g.shared = true }
            groups[s.id] = g
        }
        func ensure(_ id: String) {
            guard groups[id] == nil else { return }
            groups[id] = id == Self.unlinked ? Group(id: id, title: "Not linked to a session", state: .unknown)
                : CodexRecords.isSession(id) ? { let c = String(id.dropFirst(CodexRecords.prefix.count)); return Group(id: id, title: codex.title(c), state: .asleep, idleSince: codex.lastActivity(c), shared: true) }()
                : Group(id: id, title: records.title(id) ?? "Unknown session", state: .asleep, idleSince: records.lastActivity(id))
        }
        // A server is needed while a background browser is on it, a page a working session or the person may be using is on it,
        // or a working session opened it in the last hour.
        let working = Set(live.filter(\.busy).map(\.id))
        var inUse = Set<Int>()
        for (id, i) in found where i.kind == .chrome || (i.kind == .tab && (i.guess || working.contains(id))) { inUse.formUnion(i.ports) }
        for o in records.opens + codex.opens where working.contains(o.session) && now.timeIntervalSince(o.time) < 3600 {
            if let p = Self.localPort(o.url) { inUse.insert(p) }
        }
        for i in found.indices where found[i].1.kind == .server && !found[i].1.leftover {
            found[i].1.needed = !found[i].1.ports.isDisjoint(with: inUse)
        }
        for (id, item) in found { ensure(id); groups[id]!.items.append(item) }
        for p in procs.values where !used.contains(p.pid) && p.pid != getpid() && !p.command.hasSuffix("/MacOS/Tabs & Trees") {
            guard let id = owner(p.pid), !p.command.isEmpty else { continue }
            ensure(id); groups[id]!.otherMemory += p.memory; groups[id]!.otherCPU += rate[p.pid] ?? 0
            if groups[id]!.shared { groups[id]!.engine.append(Item.Part(pid: p.pid, start: p.start)); groups[id]!.runsCommand = true }
        }
        // Work of programs that finished since the last look. A program leaves its time with the one that started it. What it had
        // itself received from others was counted when it came, so that is taken off again.
        if !earlier.isEmpty {
            var gone: [String: Double] = [:]
            for p in procs.values { if let id = owner(p.pid) { gone[id, default: 0] += max(0, p.endedSeconds - (earlier[p.pid].flatMap { $0.start == p.start ? $0.endedSeconds : nil } ?? 0)) } }
            for p in earlier.values where p.ppid > 1 && procs[p.pid]?.start != p.start { if let id = lastOwner[p.pid] { gone[id, default: 0] -= p.endedSeconds } }
            for (id, v) in gone where v > 0 { endedTotal[id, default: 0] += v }
        }
        lastOwner = procs.keys.reduce(into: [:]) { $0[$1] = owner($1) }
        snap.load = meter.sample(ended: endedTotal, mine: procs.values.reduce(into: [:]) { if $1.ppid > 1, let id = lastOwner[$1.pid] { $0[$1.pid] = (id, $1.cpuSeconds) } }); snap.heat = ProcessInfo.processInfo.thermalState
        var owned: [pid_t: (name: String, detail: String, item: String?)] = [:]
        for g in Array(groups.values) {
            for (k, i) in g.items.enumerated() {
                groups[g.id]!.items[k].average = i.parts.reduce(0) { $0 + (snap.load.perPid[$1.pid] ?? 0) }
                groups[g.id]!.items[k].gpu = i.parts.reduce(0) { $0 + (snap.load.gpuPerPid[$1.pid] ?? 0) }
                for part in i.parts { owned[part.pid] = (i.title, g.title, i.id) }
            }
        }
        for p in procs.values where owned[p.pid] == nil {
            if p.pid == getpid() { owned[p.pid] = ("Tabs & Trees", "This app", nil) }
            else if let id = owner(p.pid), let g = groups[id] {
                owned[p.pid] = (g.shared ? "Commands it runs" : "The session itself", g.title, nil); groups[id]!.otherAverage += snap.load.perPid[p.pid] ?? 0; groups[id]!.otherGPU += snap.load.gpuPerPid[p.pid] ?? 0
            }
            else if codexPids.contains(p.pid) {
                let work = snap.load.perPid[p.pid] ?? 0, gpu = snap.load.gpuPerPid[p.pid] ?? 0
                if p.has("--type=gpu-process") { snap.codex.graphicsAverage += work; snap.codex.graphicsGPU += gpu; owned[p.pid] = ("Codex graphics", "Drawing Codex's windows and tabs", nil) }
                else { snap.codex.average += work; snap.codex.gpu += gpu; owned[p.pid] = ("Codex app", "Its windows and the program its sessions share", nil) }
            }
            else if used.contains(p.pid) {
                if p.has("--type=gpu-process") { snap.graphicsAverage += snap.load.perPid[p.pid] ?? 0; snap.graphicsGPU += snap.load.gpuPerPid[p.pid] ?? 0 } else { snap.appAverage += snap.load.perPid[p.pid] ?? 0 }
                owned[p.pid] = p.has("--type=gpu-process") ? ("Tab graphics", "Drawing all of Claude's tabs", nil) : ("Claude app", "Claude's own windows", nil) }
        }
        (snap.load.top, snap.load.all, snap.load.claude) = LoadMeter.top(snap.load, names: meter.names, parents: meter.parents, owned: owned)
        for (id, v) in snap.load.finished where groups[id] != nil { groups[id]!.finished = v; snap.load.claude += v / LoadMeter.cores }
        snap.load.claudeGPU = min(snap.load.gpu ?? 100, owned.keys.reduce(0) { $0 + (snap.load.gpuPerPid[$1] ?? 0) }); snap.fan = fan.read()
        // Codex's part is taken out of the sum, so that each has its own.
        let ofCodex = codexPids.union(groups.values.filter { $0.tool == .codex }.flatMap { g in g.items.flatMap { $0.parts.map(\.pid) } }).union(owned.keys.filter { !used.contains($0) && owner($0).map(CodexRecords.isSession) ?? false })
        snap.load.codex = ofCodex.reduce(0) { $0 + (snap.load.perPid[$1] ?? 0) } / LoadMeter.cores + groups.values.filter { $0.tool == .codex }.reduce(0) { $0 + $1.finished } / LoadMeter.cores
        snap.load.claude = max(0, snap.load.claude - snap.load.codex)
        snap.load.codexGPU = min(snap.load.claudeGPU, ofCodex.reduce(0) { $0 + (snap.load.gpuPerPid[$1] ?? 0) }); snap.load.claudeGPU -= snap.load.codexGPU
        snap.mac = Sys.memory(); snap.pressure = Sys.pressure()
        // Memory for drawing is not resident either, so programs that draw are left out: better too little than a wrong claim.
        func squeezed(_ l: [pid_t]) -> UInt64 { min(l.reduce(0) { n, pid in guard let p = procs[pid], pid != getpid(), !p.has("--type=gpu-process") else { return n }; return n + p.squeezed }, snap.mac.stored) }
        snap.squeezed = squeezed(owned.keys.filter { !ofCodex.contains($0) }); snap.squeezedCodex = squeezed(Array(ofCodex))
        snap.outside = Others.list(names: meter.names, parents: meter.parents, rss: meter.rss, load: snap.load, procs: procs, owned: Set(owned.keys), boss: { self.boss($0, procs[$0]?.start) })
        (snap.load.security, snap.load.outside) = meter.outside(snap.load, owned: Set(owned.keys))
        // Where each session works. The folder of what it started says more than the folder it was opened in.
        for g in Array(groups.values) where g.tool != nil {
            var pids = g.items.filter { $0.kind != .tab }.map(\.pid)
            if g.shared { pids += g.engine.map(\.pid) }
            else if let main = g.engine.first?.pid { pids += (children[main] ?? []).filter { Sys.isShell($0.command) }.map(\.pid) }
            let c = String(g.id.dropFirst(CodexRecords.prefix.count)), said = g.tool == .codex ? (opened: codex.opened(c), worked: codex.worked[g.id] ?? []) : records.folders(g.id)
            groups[g.id]!.places = git.places(running: pids.compactMap(Sys.folder), worked: said.worked, opened: said.opened)
        }
        snap.groups = groups.values.map { g in var g = g; g.items.sort { $0.memory > $1.memory }; return g }
            .sorted { $0.memory > $1.memory }
        return snap
    }

    /// Helpers that only their own server can reach, so one whose server has gone is of no use to anyone.
    /// Name yours with: defaults write io.github.aimen-khalid.tab-watch orphanHelpers -array my-helper.mjs
    static let helpers = Set(UserDefaults.standard.stringArray(forKey: "orphanHelpers") ?? [])
    static func localPort(_ url: String) -> Int? {
        guard let u = URLComponents(string: url), let h = u.host, h == "localhost" || h == "127.0.0.1" || h.hasSuffix(".localhost") else { return nil }
        return u.port ?? 80
    }
    private func purpose(_ parent: Proc?) -> String {
        let n = (parent.flatMap(scriptName) ?? "").lowercased()
        if ["camera", "shot", "picture", "photo", "snap", "view"].contains(where: n.contains) { return "Background browser taking pictures" }
        if ["check", "test", "verify", "cmp", "compare"].contains(where: n.contains) { return "Background browser running checks" }
        return "Background browser"
    }

    private func scriptName(_ p: Proc) -> String? {
        p.args.dropFirst().first { a in !a.hasPrefix("-") && [".js", ".cjs", ".mjs", ".py", ".ts", ".sh"].contains { a.hasSuffix($0) } }
            .map { ($0 as NSString).lastPathComponent }
    }
    private func script(_ parent: Proc?) -> String {
        guard let parent, parent.pid > 1 else { return "The script that opened it has ended" }
        return scriptName(parent).map { "Run by \($0)" } ?? "Run by a one-off script"
    }
    static func label(_ p: WatchedPage) -> String { web(p.url) != nil ? short(p.url) : p.title.isEmpty ? "a blank page" : p.title }
    /// Only ordinary web addresses become links.
    static func web(_ url: String) -> URL? {
        guard let u = URL(string: url.contains(":") ? url : "https://" + url), let s = u.scheme?.lowercased(), s == "http" || s == "https", u.host != nil else { return nil }
        return u
    }
    static func short(_ url: String) -> String {
        if url.hasPrefix("file:") || url.hasPrefix("/") { return ((url.removingPercentEncoding ?? url) as NSString).lastPathComponent }
        guard let u = URLComponents(string: url), let h = u.host else { return url }
        let port = u.port.map { ":\($0)" } ?? "", path = u.path == "/" ? "" : u.path
        return h.replacingOccurrences(of: "www.", with: "") + port + path
    }
    static func ago(_ d: Date) -> String {
        let s = max(0, Date().timeIntervalSince(d))
        return s < 60 ? "just now" : span(s) + " ago"
    }
    static func span(_ s: TimeInterval) -> String {
        if s < 3600 { return "\(max(1, Int(s / 60))) min" }
        if s < 86400 { return "\(Int(s / 3600)) h" }
        return "\(Int(s / 86400)) d"
    }

    /// Closes a quiet session's program. It is only ever asked to close, never forced, so it can finish saving.
    static func free(_ g: Group) async -> Bool {
        func alive(_ p: Item.Part) -> Bool { Sys.identity(p.pid)?.start == p.start }
        guard g.canFree, let main = g.engine.first else { return false }
        if alive(main) { kill(main.pid, SIGTERM) }
        for _ in 0..<40 { if !alive(main) { break }; try? await Task.sleep(nanoseconds: 200_000_000) }
        guard !alive(main) else { return false }
        for p in g.engine.dropFirst() where alive(p) { kill(p.pid, SIGTERM) }
        return true
    }

    /// Everything a session runs, for somebody who is done with it. Its own program goes first, so that it cannot open anything again.
    static func end(_ g: Group) async -> Bool {
        func left(_ parts: [Item.Part]) -> [Item.Part] { parts.filter { Sys.identity($0.pid)?.start == $0.start } }
        if g.shared { for p in left(g.engine) { kill(p.pid, SIGTERM) } }        // commands only: the program behind them runs every session
        else if let main = g.engine.first {
            kill(main.pid, SIGTERM)                                             // it gets eight seconds to finish saving
            for _ in 0..<40 { if left([main]).isEmpty { break }; try? await Task.sleep(nanoseconds: 200_000_000) }
            for p in left(g.engine) { kill(p.pid, p.pid == main.pid ? SIGKILL : SIGTERM) }
        }
        await withTaskGroup(of: Void.self) { t in for i in g.items { t.addTask { _ = await turnOff(i) } } }
        for _ in 0..<10 { if left(g.engine).isEmpty { break }; try? await Task.sleep(nanoseconds: 200_000_000) }
        for p in left(g.engine) { kill(p.pid, SIGKILL) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        return left(g.engine + g.items.flatMap(\.parts)).isEmpty
    }

    /// Asks it and everything under it to close, then forces what is left after two seconds. Checks start times every time.
    static func turnOff(_ item: Item) async -> Bool {
        func left() -> [Item.Part] { item.parts.filter { Sys.identity($0.pid)?.start == $0.start } }
        for p in left() { kill(p.pid, SIGTERM) }
        for _ in 0..<10 { try? await Task.sleep(nanoseconds: 200_000_000); if left().isEmpty { return true } }
        for p in left() { kill(p.pid, SIGKILL) }
        try? await Task.sleep(nanoseconds: 500_000_000)
        return left().isEmpty
    }
}
