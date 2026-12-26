import Foundation

enum SortBy: String, CaseIterable { case memory = "Memory", cpu = "CPU", gpu = "GPU" }
/// Whose sessions are shown.
enum Who: String, CaseIterable { case both = "Both", claude = "Claude", codex = "Codex"
    func includes(_ t: Tool?) -> Bool { self == .both || t == nil || t == (self == .claude ? .claude : .codex) }
}
enum ViewBy: String, CaseIterable { case session = "By session", single = "Individually" }

/// One line of the individual view: something that can be turned off, or a part of Claude or Codex that is only shown.
struct Row: Identifiable {
    enum What { case item(Item), helpers([Item]), session, app(name: String, detail: String, quit: Outside?), outside(Outside) }
    let id: String
    let what: What
    let group: Group?
    let memory: UInt64
    let average: Double
    var gpu = 0.0
}

/// One section of the session view.
struct Card: Identifiable {
    enum What { case session(Group), codexApp(CodexApp), outside([Outside]) }
    let id: String
    let what: What
    let memory: UInt64
    let average: Double
    var gpu = 0.0
}

/// Keeps the order still while the pointer is moving over the list, so a button never slips away as it is about to be clicked.
/// It lets go five seconds after the last movement, so a resting pointer does not leave the order out of date.
final class OrderHold {
    static let rest = 5.0
    private var order: [String]?, key = "", moved = Date.distantPast
    func current(_ key: String, now: Date = Date()) -> [String]? {
        if key != self.key || now.timeIntervalSince(moved) > Self.rest { order = nil }
        return order
    }
    func touch(_ key: String, _ ids: [String], now: Date = Date()) { if current(key, now: now) == nil { order = ids; self.key = key }; moved = now }
    func release() { order = nil }
}

enum Rows {
    /// Every section in the chosen order, what is outside Claude included.
    static func cards(_ s: Snapshot, by: SortBy, outside: Bool, who: Who = .both) -> [Card] {
        var out = groups(s, by: by).filter { who.includes($0.tool) }.map { Card(id: $0.id, what: .session($0), memory: $0.memory, average: $0.average, gpu: $0.gpu) }
        if s.codex.running, who != .claude { let c = s.codex; out.append(Card(id: "codex-app", what: .codexApp(c), memory: c.memory + c.graphicsMemory, average: c.average + c.graphicsAverage, gpu: c.gpu + c.graphicsGPU)) }
        let others = outside ? Self.outside(s, by: by) : []
        if !others.isEmpty { out.append(Card(id: "outside", what: .outside(others), memory: others.reduce(0) { $0 + $1.memory }, average: others.reduce(0) { $0 + $1.average }, gpu: others.reduce(0) { $0 + $1.gpu })) }
        return out.sorted { before(($0.memory, $0.average, $0.gpu, $0.id), ($1.memory, $1.average, $1.gpu, $1.id), by) }
    }

    typealias Weight = (memory: UInt64, cpu: Double, gpu: Double, id: String)
    static func before(_ a: Weight, _ b: Weight, _ by: SortBy) -> Bool {
        // The other figures, then the name, decide a tie, so equal rows never swap places. GPU below 1% is as good as none.
        let m = (Double(a.memory), Double(b.memory)), g = (a.gpu.rounded(), b.gpu.rounded())
        let order: [(Double, Double)] = by == .memory ? [m, (a.cpu, b.cpu)] : by == .cpu ? [(a.cpu, b.cpu), m] : [g, (a.cpu, b.cpu), m]
        for (x, y) in order where x != y { return x > y }
        return a.id < b.id
    }

    static func groups(_ s: Snapshot, by: SortBy) -> [Group] {
        s.groups.map { g in var g = g; g.items.sort { before(($0.memory, $0.average, $0.gpu, $0.id), ($1.memory, $1.average, $1.gpu, $1.id), by) }; return g }
            .sorted { before(($0.memory, $0.average, $0.gpu, $0.id), ($1.memory, $1.average, $1.gpu, $1.id), by) }
    }

    static func outside(_ s: Snapshot, by: SortBy) -> [Outside] { s.outside.sorted { before(($0.memory, $0.average, $0.gpu, $0.id), ($1.memory, $1.average, $1.gpu, $1.id), by) } }

    static func single(_ s: Snapshot, by: SortBy, outside: Bool = false, who: Who = .both) -> [Row] {
        var out: [Row] = outside ? s.outside.map { Row(id: $0.id, what: .outside($0), group: nil, memory: $0.memory, average: $0.average, gpu: $0.gpu) } : []
        for g in s.groups(who) {
            let left = g.items.filter(\.leftover), folded = left.count >= 2
            for i in g.items where !(folded && i.leftover) { out.append(Row(id: i.id, what: .item(i), group: g, memory: i.memory, average: i.average, gpu: i.gpu)) }
            if folded { out.append(Row(id: "helpers-\(g.id)", what: .helpers(left), group: g, memory: left.reduce(0) { $0 + $1.memory }, average: left.reduce(0) { $0 + $1.average })) }
            if g.otherMemory > 0 { out.append(Row(id: "session-\(g.id)", what: .session, group: g, memory: g.otherMemory, average: g.otherAverage + g.finished, gpu: g.otherGPU)) }
        }
        if s.codex.running, who != .claude {
            let c = s.codex
            out.append(Row(id: "codex-app", what: .app(name: "Codex app", detail: "Its windows and the program its sessions share", quit: c.asApp), group: nil, memory: c.memory, average: c.average, gpu: c.gpu))
            if c.graphicsMemory > 0 { out.append(Row(id: "codex-graphics", what: .app(name: "Codex graphics", detail: "Drawing Codex's windows and tabs", quit: nil), group: nil, memory: c.graphicsMemory, average: c.graphicsAverage, gpu: c.graphicsGPU)) }
        }
        if s.graphicsMemory > 0, who != .codex { out.append(Row(id: "graphics", what: .app(name: "Tab graphics", detail: "Drawing all of Claude's tabs, shared", quit: nil), group: nil, memory: s.graphicsMemory, average: s.graphicsAverage, gpu: s.graphicsGPU)) }
        if s.appMemory > 0, who != .codex { out.append(Row(id: "app", what: .app(name: "Claude app", detail: "Claude's own windows", quit: nil), group: nil, memory: s.appMemory, average: s.appAverage)) }
        return out.sorted { before(($0.memory, $0.average, $0.gpu, $0.id), ($1.memory, $1.average, $1.gpu, $1.id), by) }
    }

    /// Keeps the order the person is looking at, with anything new at the end, so a button never moves from under the pointer.
    static func hold<T: Identifiable>(_ list: [T], _ order: [String]?) -> [T] where T.ID == String {
        guard let order else { return list }
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return list.enumerated().sorted { (place[$0.element.id] ?? order.count + $0.offset) < (place[$1.element.id] ?? order.count + $1.offset) }.map(\.element)
    }
}
