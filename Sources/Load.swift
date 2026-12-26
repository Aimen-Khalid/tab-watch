import Foundation
import Darwin

/// A program and how much of one core it has used, averaged over about a minute.
struct Busy: Identifiable {
    let name: String
    var detail: String
    var percent: Double
    var gpu = 0.0               // share of the graphics chip
    var itemID: String?         // set when it is something in a session that can be turned off
    /// For the order only: the whole graphics chip warms the Mac about as much as two busy cores.
    var warmth: Double { percent + gpu * 2 }
    var id: String { itemID ?? "\(name)|\(detail)" }
}

struct Load {
    var whole = 0.0             // the whole Mac, 0 to 100
    var claude = 0.0            // Claude's part of that
    var seconds = 0.0           // how long the averages cover
    var top: [Busy] = []
    var perPid: [pid_t: Double] = [:]
    var gpu: Double?            // the whole graphics chip, 0 to 100; nil where the Mac does not tell
    var claudeGPU = 0.0
    var codex = 0.0, codexGPU = 0.0         // Codex's part, the same way
    var gpuPerPid: [pid_t: Double] = [:]
    var finished: [String: Double] = [:]    // by session: programs that came and went
    var all: [Busy] = []                    // everything of at least 1%, busiest first
    var security: [(name: String, percent: Double, memory: UInt64)] = []      // by program, for the history
    var outside: [(name: String, percent: Double)] = []                     // other programs, busiest first
}

/// Averages over a minute, so something busy for a second is not blamed.
final class LoadMeter {
    struct Sample { let at: Date; let used: [pid_t: (name: String, cpu: Double, rss: UInt64, parent: pid_t)]; let busy: Double; let all: Double; var graphics = Graphics.Reading(); var ended: [String: Double] = [:]; var mine: [pid_t: (session: String, cpu: Double)] = [:] }
    private var samples: [Sample] = []
    static let window = 60.0
    static let cores = Double(ProcessInfo.processInfo.activeProcessorCount)

    /// `ps` can read every program, including the system's own, which this app cannot do by itself.
    static func read() -> [pid_t: (name: String, cpu: Double, rss: UInt64, parent: pid_t)] {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-Axo", "pid=,time=,rss=,ppid=,comm="]
        p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [:] }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return parse(text)
    }

    static func parse(_ text: String) -> [pid_t: (name: String, cpu: Double, rss: UInt64, parent: pid_t)] {
        var out: [pid_t: (name: String, cpu: Double, rss: UInt64, parent: pid_t)] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = pid_t(f[0]) else { continue }
            out[pid] = (f[4].trimmingCharacters(in: .whitespaces), f[1].split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }, (UInt64(f[2]) ?? 0) * 1024, pid_t(f[3]) ?? 0)
        }
        return out
    }

    static func ticks() -> (busy: Double, all: Double) {
        var info = host_cpu_load_info(), n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &n) } }
        guard ok == KERN_SUCCESS else { return (0, 0) }
        let t = info.cpu_ticks, busy = Double(t.0) + Double(t.1) + Double(t.3)      // user, system, nice
        return (busy, busy + Double(t.2))
    }

    /// `ended` is what finished programs have used in each session, counted up since the app opened.
    func sample(ended: [String: Double], mine: [pid_t: (session: String, cpu: Double)]) -> Load { let t = Self.ticks(); return add(Sample(at: Date(), used: Self.read(), busy: t.busy, all: t.all, graphics: Graphics.read(), ended: ended, mine: mine)) }

    func add(_ now: Sample) -> Load {
        // After sleep the time in between says nothing about the last minute.
        if let l = samples.last, now.at.timeIntervalSince(l.at) > 90 { samples.removeAll() }
        samples.append(now)
        // Keep one sample at or beyond the window, so the average always covers about a minute.
        while samples.count > 2, now.at.timeIntervalSince(samples[1].at) >= Self.window { samples.removeFirst() }
        var load = Load()
        let busy = samples.compactMap(\.graphics.busy); if !busy.isEmpty { load.gpu = busy.reduce(0, +) / Double(busy.count) }
        guard let old = samples.first, samples.count > 1 else { return load }
        load.seconds = now.at.timeIntervalSince(old.at)
        guard load.seconds > 0.5 else { return load }
        if now.all > old.all { load.whole = (now.busy - old.busy) / (now.all - old.all) * 100 }
        for (pid, s) in now.graphics.seconds {
            let was = old.graphics.seconds[pid] ?? 0      // a page that closed takes its time away, so it can go down
            load.gpuPerPid[pid] = min(100, max(0, s - was) / load.seconds * 100)
        }
        // A finished program's whole time arrives when it ends. What it used before this window began does not belong here.
        var before: [String: Double] = [:]
        for (pid, p) in old.mine where now.mine[pid].map({ $0.cpu < p.cpu }) ?? true { before[p.session, default: 0] += p.cpu }
        for (id, v) in now.ended { load.finished[id] = max(0, v - (old.ended[id] ?? 0) - (before[id] ?? 0)) / load.seconds * 100 }
        for (pid, u) in now.used {
            let before = old.used[pid].flatMap { $0.name == u.name && $0.cpu <= u.cpu ? $0.cpu : nil } ?? 0
            // A program that was already running but is seen for the first time cannot have used more than the time that passed on all cores.
            load.perPid[pid] = min((u.cpu - before) / load.seconds * 100, Self.cores * 100)
        }
        return load
    }

    /// Puts the parts of one program together and says what it is in ordinary words.
    private static var described: [String: (name: String, detail: String)] = [:]
    private static let lock = NSLock()
    static func describe(_ path: String, parent: String?) -> (name: String, detail: String) {
        let key = path.hasSuffix("/log") ? path + "|" + (parent ?? "") : path
        lock.lock(); let known = described[key]; lock.unlock()
        if let known { return known }
        let d = work(out: path, parent: parent)
        lock.lock(); if described.count > 4000 { described.removeAll() }; described[key] = d; lock.unlock()
        return d
    }
    private static func work(out path: String, parent: String?) -> (name: String, detail: String) {
        // macOS's own `log` reader is part of whoever keeps it running.
        if path.hasSuffix("/log"), let parent, parent != "/sbin/launchd" { return describe(parent, parent: nil) }
        let base = (path as NSString).lastPathComponent, low = path.lowercased()
        if let name = Managed.name(path) { return (name, "Security or management software on this Mac") }
        if base.hasPrefix("com.apple.WebKit") { return ("Web pages in Safari and other apps", "Another app") }
        switch base {
        case "kernel_task": return ("macOS core", "Rises when the Mac is hot, to cool it down")
        case "WindowServer": return ("macOS screen drawing", "Draws every window")
        case "coreaudiod": return ("macOS sound", "Plays sound")
        case "siriactionsd", "assistantd", "duetexpertd", "suggestd", "siriknowledged": return ("Siri and suggestions", "Part of macOS")
        case "diagnosticd", "logd", "log": return ("macOS logging", "Collects messages from every program")
        case "mediaanalysisd", "photoanalysisd", "photolibraryd": return ("Photos and media analysis", "Part of macOS")
        case "ANECompilerService", "aned", "modelcatalogd", "intelligenceplatformd": return ("macOS AI features", "Part of macOS")
        case "PerfPowerServices", "powerd", "thermalmonitord": return ("macOS power and heat", "Part of macOS")
        case "fseventsd": return ("macOS file tracking", "Notes every file that changes")
        case "opendirectoryd", "trustd", "securityd", "syspolicyd", "amfid", "tccd": return ("macOS security", "Checks programs and permissions")
        case "backupd": return ("Time Machine", "Backing up")
        default: break
        }
        if base.hasPrefix("mds") || base.hasPrefix("mdworker") || base == "mdbulkimport" { return ("Spotlight", "Indexing files for search") }
        if low.contains("xprotect") { return ("macOS security check", "Scanning files") }
        if let r = path.range(of: ".app/") {
            return (((String(path[..<r.lowerBound]) as NSString).lastPathComponent), "Another app")
        }
        return (base, path.hasPrefix("/usr/") || path.hasPrefix("/System/") ? "Part of macOS" : "Another program")
    }

    /// `owned` names everything that belongs to Claude or Codex. The rest is grouped by app.
    static func top(_ load: Load, names: [pid_t: String], parents: [pid_t: pid_t], owned: [pid_t: (name: String, detail: String, item: String?)]) -> (list: [Busy], all: [Busy], claude: Double) {
        var all: [String: Busy] = [:], claude = 0.0
        for (pid, percent) in load.perPid where percent > 0 || load.gpuPerPid[pid] ?? 0 > 0 {
            let b: Busy
            if let o = owned[pid] { b = Busy(name: o.name, detail: o.detail, percent: 0, itemID: o.item); claude += percent }
            else { let d = describe(names[pid] ?? "?", parent: parents[pid].flatMap { names[$0] }); b = Busy(name: d.name, detail: d.detail, percent: 0) }
            all[b.id, default: b].percent += percent
            all[b.id]!.gpu += load.gpuPerPid[pid] ?? 0
        }
        let list = all.values.filter { $0.percent >= 1 || $0.gpu >= 1 }.sorted { ($0.warmth, $0.id) > ($1.warmth, $1.id) }
        return (list.filter { $0.warmth >= 10 }.prefix(5).map { $0 }, list, claude / cores)
    }
    var parents: [pid_t: pid_t] { samples.last?.used.mapValues(\.parent) ?? [:] }
    var rss: [pid_t: UInt64] { samples.last?.used.mapValues(\.rss) ?? [:] }
    var names: [pid_t: String] { samples.last?.used.mapValues(\.name) ?? [:] }

    /// Everything outside Claude, for the history.
    func outside(_ load: Load, owned: Set<pid_t>) -> (security: [(name: String, percent: Double, memory: UInt64)], other: [(name: String, percent: Double)]) {
        var m: [String: (Double, UInt64)] = [:], o: [String: Double] = [:]
        for (pid, percent) in load.perPid where !owned.contains(pid) {
            guard let u = samples.last?.used[pid] else { continue }
            if let product = Managed.name(u.name) { let n = "\(product): \((u.name as NSString).lastPathComponent)", was = m[n] ?? (0, 0); m[n] = (was.0 + percent, was.1 + u.rss) }
            else if percent > 0 { o[Self.describe(u.name, parent: samples.last?.used[u.parent]?.name).name, default: 0] += percent }
        }
        return (m.map { ($0.key, $0.value.0, $0.value.1) }.sorted { $0.0 < $1.0 }, o.filter { $0.value >= 1 }.sorted { $0.value > $1.value }.map { ($0.key, $0.value) })
    }
}

enum Heat {
    static func text(_ s: ProcessInfo.ThermalState) -> String {
        switch s { case .nominal: return "Normal"; case .fair: return "Warm"; case .serious: return "Hot"; case .critical: return "Very hot"; @unknown default: return "Unknown" }
    }
}
