import Foundation

/// Decides what may be suggested or closed without asking. Kept apart from the window so it can be tested.
enum Policy {
    static func pinKey(_ i: Item, _ g: Group) -> String { "\(g.id)|\(i.kind.rawValue)|\(i.name)" }

    /// Never a working session, a pinned item, a guess, or something a page or another session is using.
    static func closable(_ i: Item, _ g: Group, pins: Set<String>) -> Bool {
        (g.state == .idle || g.state == .asleep) && !i.guess && i.connected == 0 && !i.needed && !pins.contains(pinKey(i, g))
    }

    static func closable(in s: Snapshot, pins: Set<String>) -> [Item] {
        s.groups.flatMap { g in g.items.filter { closable($0, g, pins: pins) } }
    }

    /// For automatic cleanup: the session and the item itself must both have been quiet for the whole wait.
    /// `active` holds when the app last saw each item busy, or first saw it, so nothing closes before a full wait is watched.
    static func due(in s: Snapshot, pins: Set<String>, active: [String: Date], wait: TimeInterval, now: Date) -> [Item] {
        s.groups.flatMap { g in
            g.items.filter { i in
                guard closable(i, g, pins: pins), let quiet = g.idleSince, let seen = active[i.id] else { return false }
                return now.timeIntervalSince(quiet) >= wait && now.timeIntervalSince(seen) >= wait
            }
        }
    }

    static func isActive(_ i: Item) -> Bool { i.kind == .server ? i.connected > 0 || i.needed : i.cpu > 3 }

    /// Busy for a whole minute on average, in a session that is not working: probably stuck or forgotten.
    static func looksStuck(_ i: Item, _ g: Group, pins: Set<String>) -> Bool {
        (g.state == .idle || g.state == .asleep) && !i.guess && i.average >= 50 && !pins.contains(pinKey(i, g))
    }

    /// Keeps when each item started looking stuck, and returns those that have for ten minutes and were not reported yet.
    static func stuck(in s: Snapshot, pins: Set<String>, since: inout [String: Date], told: inout Set<String>, now: Date, wait: TimeInterval = 600) -> [(Item, Group)] {
        var next: [String: Date] = [:], out: [(Item, Group)] = []
        for g in s.groups { for i in g.items where looksStuck(i, g, pins: pins) {
            next[i.id] = since[i.id] ?? now
            if now.timeIntervalSince(next[i.id]!) >= wait, !told.contains(i.id) { out.append((i, g)); told.insert(i.id) }
        } }
        since = next; told.formIntersection(next.keys)
        return out
    }

    /// Alerts once when memory is really short: at once when there is too little, after two minutes when it is getting tight.
    /// Ready again only after five calm minutes, so going back and forth does not bring a row of alerts.
    struct PressureWatch {
        private var since: Date?, calm: Date?, told = false
        mutating func alert(_ p: Sys.Pressure, now: Date) -> Bool {
            if p == .normal {
                since = nil; calm = calm ?? now
                if now.timeIntervalSince(calm!) >= 300 { told = false }
                return false
            }
            calm = nil; since = since ?? now
            return !told && (p == .short || now.timeIntervalSince(since!) >= 120)
        }
        mutating func sent() { told = true }
    }

    enum FanState { case quiet, running, fast }
    /// Under about a third of full speed a Mac's fan can hardly be heard.
    static func fanState(_ f: Fan.Reading) -> FanState {
        let part = f.top > 0 ? f.rpm / f.top : f.rpm / 6000
        return part >= 0.7 ? .fast : part >= 0.3 ? .running : .quiet
    }
    /// Why the fan runs, in words. Nil while it is quiet.
    static func fanReason(_ s: Snapshot) -> String? {
        guard let f = s.fan, fanState(f) != .quiet else { return nil }
        let cpu = s.load.whole, gpu = s.load.gpu ?? 0
        let busy = [cpu >= 40 ? "the CPU is \(Int(cpu.rounded()))% busy" : nil, gpu >= 40 ? "the GPU is \(Int(gpu.rounded()))% busy" : nil].compactMap { $0 }
        guard !busy.isEmpty else { return "The heavy work has eased off. The fan goes on until the Mac has cooled down, usually a few minutes." }
        var t = "It is cooling the Mac because \(busy.joined(separator: " and "))."
        let top = s.load.all.prefix(2).filter { $0.warmth >= 40 }.map { "\($0.name) (\($0.detail))" }
        if !top.isEmpty { t += " Most of the work: \(top.joined(separator: ", then "))." }
        return t
    }

    struct Suggestion { let text: String; let items: [Item]; let pin: String? }

    static func suggestion(in s: Snapshot, pins: Set<String>, now: Date) -> Suggestion? {
        // Something busy for no reason comes first: it warms the Mac whatever memory it holds.
        var hot: (Item, Group)?
        if s.load.seconds >= 30 { for g in s.groups { for i in g.items where closable(i, g, pins: pins) && i.average >= 25 {
            if let q = g.idleSince, now.timeIntervalSince(q) < 600 { continue }
            if i.average > (hot?.0.average ?? 0) { hot = (i, g) }
        }
        } }
        if let (i, g) = hot {
            return Suggestion(text: "Turn off \(i.name) to cool the Mac. It is using \(Int(i.average.rounded()))% of a core, but \(g.title) is idle.", items: [i], pin: pinKey(i, g))
        }
        var best: (Item, Group)?
        for g in s.groups { for i in g.items where closable(i, g, pins: pins) && !isActive(i) && i.memory >= 150 << 20 {
            if let q = g.idleSince, now.timeIntervalSince(q) < 600 { continue }
            if i.memory > (best?.0.memory ?? 0) { best = (i, g) }
        } }
        if let (i, g) = best {
            let since = g.idleSince.map { ", quiet for \(Scanner.span(now.timeIntervalSince($0)))" } ?? ""
            return Suggestion(text: "Turn off \(i.name) to free about \(size(i.memory)). It belongs to \(g.title)\(since).", items: [i], pin: pinKey(i, g))
        }
        let left = s.groups.flatMap(\.items).filter(\.leftover)
        guard left.count >= 3 else { return nil }
        return Suggestion(text: "Turn off \(left.count) leftover helpers to free about \(size(left.reduce(0) { $0 + $1.memory })). Nothing can use them any more.", items: left, pin: nil)
    }
}

func size(_ b: UInt64) -> String {
    let mb = Double(b) / 1_048_576
    return mb >= 1000 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
}
