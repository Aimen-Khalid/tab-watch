import Foundation

/// One minute of the Mac's work, as it is written to disk. CPU is a share of one core, memory is in MB.
struct Minute: Codable {
    struct Part: Codable { var n: String; var c: Double; var m: Double }
    struct Session: Codable { var id: String; var title: String; var own: Part; var items: [Part] }
    var t: Double                 // when, in seconds since 1970
    var mac: Double               // the whole Mac, 0 to 100
    var cores: Int
    var heat: Int
    var sessions: [Session]
    var app: Part, graphics: Part
    var security: [Part]
    var gpu: Double?, claudeGPU: Double?, fan: Double?      // graphics chip 0 to 100, fan in turns a minute; missing in early recordings
    var codex: Part?, codexGPU: Double?                     // the Codex app; its sessions are among the others
    var other: [Part]             // the busiest programs outside Claude, Codex and security software

    var date: Date { Date(timeIntervalSince1970: t) }
    private static func cpu(_ s: Session) -> Double { s.own.c + s.items.reduce(0) { $0 + $1.c } }
    var codexCPU: Double { sessions.reduce(codex?.c ?? 0) { $0 + (CodexRecords.isSession($1.id) ? Self.cpu($1) : 0) } }
    var claudeCPU: Double { sessions.filter { !CodexRecords.isSession($0.id) }.reduce(app.c + graphics.c) { $0 + $1.own.c + $1.items.reduce(0) { $0 + $1.c } } }
    var claudeMemory: Double { sessions.filter { !CodexRecords.isSession($0.id) }.reduce(app.m + graphics.m) { $0 + $1.own.m + $1.items.reduce(0) { $0 + $1.m } } }
    var securityCPU: Double { security.reduce(0) { $0 + $1.c } }
    /// Everything that is not Claude, Codex or security software, so they always add up to the whole.
    var restCPU: Double { max(0, mac * Double(cores) - claudeCPU - codexCPU - securityCPU) }

    /// The rest by name. What stays unnamed is macOS's core, and programs outside Claude that came and went.
    static let unnamed = "macOS core and programs that came and went"
    var restParts: [Part] { let n = other.reduce(0) { $0 + $1.c }; return other + (restCPU - n >= 1 ? [Part(n: Self.unnamed, c: restCPU - n, m: 0)] : []) }

    init(_ s: Snapshot, at: Date) {
        func part(_ n: String, _ c: Double, _ m: UInt64) -> Part { Part(n: n, c: (c * 10).rounded() / 10, m: (Double(m) / 1_048_576).rounded()) }
        t = at.timeIntervalSince1970.rounded(); mac = (s.load.whole * 10).rounded() / 10; cores = Int(LoadMeter.cores); heat = s.heat.rawValue
        gpu = s.load.gpu.map { ($0 * 10).rounded() / 10 }; claudeGPU = s.load.gpu == nil ? nil : (s.load.claudeGPU * 10).rounded() / 10; fan = s.fan?.rpm.rounded()
        sessions = s.groups.map { g in
            Session(id: g.id, title: g.title, own: part(g.shared ? "Commands it runs" : "The session itself", g.otherAverage, g.otherMemory),
                    items: g.items.map { part($0.leftover ? "Leftover helper" : $0.script.isEmpty ? $0.title : "\($0.title) (\($0.script.replacingOccurrences(of: "Run by ", with: "")))", $0.average, $0.memory) } + (g.finished >= 1 ? [part("Commands that finished", g.finished, 0)] : []))
        }
        app = part("Claude app", s.appAverage, s.appMemory); graphics = part("Tab graphics", s.graphicsAverage, s.graphicsMemory)
        if s.codex.running { codex = part("Codex app", s.codex.average + s.codex.graphicsAverage, s.codex.memory + s.codex.graphicsMemory) }
        if s.hasCodex, s.load.gpu != nil { codexGPU = (s.load.codexGPU * 10).rounded() / 10 }
        security = s.load.security.map { part($0.name, $0.percent, $0.memory) }
        other = s.load.outside.prefix(15).map { part($0.name, $0.percent, 0) }
    }
}

/// A file for each day, kept for 30 days, on this Mac only.
final class HistoryStore {
    let folder: URL
    private let queue = DispatchQueue(label: "history", qos: .utility)
    static let days = 30
    static let standard: HistoryStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0], old = base.appendingPathComponent("Tab Watch"), new = base.appendingPathComponent("Tabs & Trees")
        // The app was called Tab Watch until version 1.1. What it recorded moves along.
        if FileManager.default.fileExists(atPath: old.path), !FileManager.default.fileExists(atPath: new.path) { try? FileManager.default.moveItem(at: old, to: new) }
        return HistoryStore(new.appendingPathComponent("history"))
    }()
    init(_ folder: URL) { self.folder = folder }

    private static let day: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f }()

    func add(_ m: Minute) {
        queue.async { [self] in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = folder.appendingPathComponent(Self.day.string(from: m.date) + ".jsonl")
            guard var line = try? JSONEncoder().encode(m) else { return }
            line.append(10)
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
                prune(now: m.date)
            }
            guard let h = try? FileHandle(forWritingTo: file) else { return }
            _ = try? h.seekToEnd(); try? h.write(contentsOf: line); try? h.close()
        }
    }

    private func files() -> [(Date, URL)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "jsonl" }
            .compactMap { u in Self.day.date(from: u.deletingPathExtension().lastPathComponent).map { ($0, u) } }.sorted { $0.0 < $1.0 }
    }
    private func prune(now: Date) {     // only this app's own day files
        for (d, u) in files() where now.timeIntervalSince(d) > Double(Self.days + 1) * 86400 { try? FileManager.default.removeItem(at: u) }
    }

    func load(since: Date) async -> [Minute] {
        await withCheckedContinuation { c in queue.async { [self] in
            let decoder = JSONDecoder(); var out: [Minute] = []
            for (d, u) in files() where d.addingTimeInterval(86400 + 3600) > since {
                guard let data = try? Data(contentsOf: u) else { continue }
                for line in data.split(separator: 10) { if let m = try? decoder.decode(Minute.self, from: line), m.date >= since { out.append(m) } }
            }
            c.resume(returning: out.sorted { $0.t < $1.t })
        } }
    }
}

struct Bucket: Identifiable { let start: Date, end: Date; let minutes: [Minute]; var id: Date { start }
    func mean(_ f: (Minute) -> Double) -> Double { minutes.isEmpty ? 0 : minutes.reduce(0) { $0 + f($1) } / Double(minutes.count) }
}

/// The figures behind the graphs, the table and the report.
struct Figures {
    let minutes: [Minute], buckets: [Bucket]
    struct Line: Identifiable { let id: String; let name: String; let session: String?; var minutes = 0; var cpu = 0.0, peakCPU = 0.0, memory = 0.0, peakMemory = 0.0
        /// Hours of one core kept fully busy.
        var coreHours: Double { cpu / 100 / 60 }
        var averageCPU: Double { cpu / Double(max(minutes, 1)) }
        var averageMemory: Double { memory / Double(max(minutes, 1)) }
        mutating func add(_ c: Double, _ m: Double) { minutes += 1; cpu += c; peakCPU = max(peakCPU, c); memory += m; peakMemory = max(peakMemory, m) }
    }

    init(_ list: [Minute], from: Date, to: Date, count: Int = 96) {
        minutes = list
        // Whole minutes, so a bar never falls between two recordings and shows a gap that is not there.
        let step = max(60, (to.timeIntervalSince(from) / Double(count) / 60).rounded(.up) * 60)
        let grouped = Dictionary(grouping: list) { Int($0.date.timeIntervalSince(from) / step) }
        buckets = grouped.keys.sorted().map { k in Bucket(start: from.addingTimeInterval(Double(k) * step), end: max(min(from.addingTimeInterval(Double(k + 1) * step), to), from.addingTimeInterval(Double(k) * step + 1)), minutes: grouped[k]!) }
    }

    private func mean(_ f: (Minute) -> Double) -> Double { minutes.isEmpty ? 0 : minutes.reduce(0) { $0 + f($1) } / Double(minutes.count) }
    var securityAverage: Double { mean(\.securityCPU) }
    var securityPeak: Minute? { minutes.max { $0.securityCPU < $1.securityCPU } }
    var securityHours: Double { minutes.reduce(0) { $0 + $1.securityCPU } / 100 / 60 }
    var hasCodex: Bool { minutes.contains { $0.codex != nil || $0.codexCPU > 0 } }
    var claudeAverage: Double { mean(\.claudeCPU) }
    /// Of all the CPU work this Mac did.
    var securityShare: Double { let all = minutes.reduce(0) { $0 + max($1.mac * Double($1.cores), $1.claudeCPU + $1.codexCPU + $1.securityCPU) }; return all > 0 ? minutes.reduce(0) { $0 + $1.securityCPU } / all * 100 : 0 }
    var securityBusyMinutes: Int { minutes.filter { $0.securityCPU >= 50 }.count }

    /// Security software in the third of the time when Claude did least and the third when it did most. Nil while there is under half an hour,
    /// or while Claude was about as busy all along, since that would say nothing.
    var quietAndBusy: (quiet: Double, busy: Double)? {
        let s = minutes.sorted { $0.claudeCPU < $1.claudeCPU }, n = s.count / 3
        guard s.count >= 30, s.suffix(n).reduce(0, { $0 + $1.claudeCPU }) / Double(n) >= s.prefix(n).reduce(0, { $0 + $1.claudeCPU }) / Double(n) + 40 else { return nil }
        return (s.prefix(n).reduce(0) { $0 + $1.securityCPU } / Double(n), s.suffix(n).reduce(0) { $0 + $1.securityCPU } / Double(n))
    }

    var securityParts: [Line] {
        var d: [String: Line] = [:]
        for m in minutes { for p in m.security { d[p.n, default: Line(id: p.n, name: p.n, session: nil)].add(p.c, p.m) } }
        return d.values.sorted { $0.cpu > $1.cpu }
    }

    /// What "macOS and other apps" was made of. Averages are over the whole time, so they add up to that part.
    var restTable: [(name: String, average: Double, peak: Double)] {
        var d: [String: (Double, Double)] = [:]
        for m in minutes { for p in m.restParts { let o = d[p.n] ?? (0, 0); d[p.n] = (o.0 + p.c, max(o.1, p.c)) } }
        return d.map { ($0.key, $0.value.0 / Double(max(minutes.count, 1)), $0.value.1) }.sorted { ($0.1, $0.0) > ($1.1, $1.0) }
    }

    func table(by: ViewBy, sort: SortBy) -> [Line] {
        var d: [String: Line] = [:]
        for m in minutes {
            var now: [String: (String, String?, Double, Double)] = [:]      // the same thing twice in one minute counts as one line
            func put(_ id: String, _ name: String, _ session: String?, _ c: Double, _ mem: Double) { let o = now[id]; now[id] = (name, session, c + (o?.2 ?? 0), mem + (o?.3 ?? 0)) }
            for s in m.sessions {
                if by == .session { put(s.id, s.title, nil, s.own.c + s.items.reduce(0) { $0 + $1.c }, s.own.m + s.items.reduce(0) { $0 + $1.m }) }
                else { for p in s.items + [s.own] { put(s.id + p.n, p.n, s.title, p.c, p.m) } }
            }
            if let c = m.codex { put("codex-app", "Codex app", nil, c.c, c.m) }
            put("app", "Claude app", nil, m.app.c, m.app.m); put("graphics", "Tab graphics, shared", nil, m.graphics.c, m.graphics.m)
            if by == .session { put("security", "Security software", nil, m.securityCPU, m.security.reduce(0) { $0 + $1.m }) } else { for p in m.security { put("m" + p.n, p.n, nil, p.c, p.m) } }
            for (id, v) in now { var l = d[id] ?? Line(id: id, name: v.0, session: v.1); l.add(v.2, v.3); d[id] = l }
        }
        return d.values.sorted { sort == .cpu ? ($0.cpu, $0.id) > ($1.cpu, $1.id) : ($0.peakMemory, $0.id) > ($1.peakMemory, $1.id) }
    }

    /// The sessions that held the most memory, by name; the rest are drawn together.
    func topSessions(_ n: Int) -> [(id: String, title: String)] {
        var d: [String: (String, Double)] = [:]
        for m in minutes { for s in m.sessions { d[s.id] = (s.title, (d[s.id]?.1 ?? 0) + s.own.m + s.items.reduce(0) { $0 + $1.m }) } }
        return d.sorted { ($0.value.1, $0.key) > ($1.value.1, $1.key) }.prefix(n).map { ($0.key, $0.value.0) }
    }

    /// For a spreadsheet. It names no session or project.
    var csv: String {
        let f = ISO8601DateFormatter(); f.timeZone = .current
        let parts = securityParts.map(\.name)
        var out = "Time,Whole Mac CPU (%),Heat,Claude CPU (% of one core),Security software CPU (% of one core)," + parts.map { "\"\($0) (% of one core)\"" }.joined(separator: ",") + (parts.isEmpty ? "" : ",") + "\(hasCodex ? "Codex CPU (% of one core)," : "")Everything else CPU (% of one core),Claude memory (MB)\n"
        for m in minutes {
            let p = parts.map { n in String(format: "%.1f", m.security.filter { $0.n == n }.reduce(0) { $0 + $1.c }) }
            out += ([f.string(from: m.date), String(format: "%.1f", m.mac), Heat.text(ProcessInfo.ThermalState(rawValue: m.heat) ?? .nominal), String(format: "%.1f", m.claudeCPU), String(format: "%.1f", m.securityCPU)] + p + (hasCodex ? [String(format: "%.1f", m.codexCPU)] : []) + [String(format: "%.1f", m.restCPU), String(format: "%.0f", m.claudeMemory)]).joined(separator: ",") + "\n"
        }
        return out
    }
}
