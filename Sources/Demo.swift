import SwiftUI
import AppKit

/// Draws the pictures for the README and the website from made-up sessions: "Tab Watch" --demo-pictures <folder>
@MainActor enum Demo {
    static func item(_ kind: Kind, _ title: String, _ detail: String, _ mb: UInt64, _ cpu: Double, _ gpu: Double = 0, link: String? = nil, watch: Bool = false, minutes: Double = 12, guess: Bool = false) -> Item {
        var i = Item(kind: kind, pid: 1, start: Date().addingTimeInterval(-minutes * 60 - Double(mb) / 1000), title: title, detail: detail, memory: mb << 20, cpu: cpu, parts: [])
        i.average = cpu; i.gpu = gpu; i.guess = guess; i.link = link.flatMap(URL.init(string:)); i.watch = watch ? 1 : nil; i.script = detail; return i
    }
    static func group(_ id: String, _ title: String, _ state: Group.State, _ step: String?, _ mb: UInt64, _ cpu: Double, _ items: [Item]) -> Group {
        var g = Group(id: "local_" + id, title: title, state: state); g.step = step; g.items = items; g.otherMemory = mb << 20; g.otherAverage = cpu
        if state != .working { g.idleSince = Date().addingTimeInterval(-7200); g.engine = [Item.Part(pid: 1, start: Date())] }
        return g
    }
    static func codex(_ title: String, _ state: Group.State, _ step: String, _ mb: UInt64, _ cpu: Double, _ items: [Item]) -> Group {
        var g = Group(id: CodexRecords.prefix + "e", title: title, state: state); g.step = step; g.items = items; g.otherMemory = mb << 20; g.otherAverage = cpu; g.shared = true; g.engine = [Item.Part(pid: 1, start: Date()), Item.Part(pid: 2, start: Date())]
        return g
    }
    static func outside(_ name: String, _ detail: String, _ kind: Outside.Kind, _ mb: UInt64, _ cpu: Double, _ gpu: Double = 0) -> Outside {
        var o = Outside(id: name, name: name, detail: detail, kind: kind); o.memory = mb << 20; o.average = cpu; o.gpu = gpu
        if kind == .app { o.main = Item.Part(pid: 1, start: Date()) }
        return o
    }
    static var snapshot: Snapshot {
        var s = Snapshot(); s.claudeRunning = true
        s.groups = [
            group("a", "Checkout page redesign", .working, "Took a screenshot just now", 260, 9, [
                item(.chrome, "Background browser taking pictures", "Run by screenshots.cjs, on localhost:3000/checkout/", 2350, 96, 31, link: "http://localhost:3000/checkout/", watch: true),
                item(.tab, "localhost:3000/checkout/", "Opened by this session", 640, 4, 6, link: "http://localhost:3000/checkout/"),
                item(.server, "Server localhost:3000", "vite.js, 2 connections", 310, 7, link: "http://localhost:3000/")]),
            group("b", "Product 3D viewer", .idle, "Read the page 2 h ago", 240, 0, [
                item(.tab, "localhost:5173/viewer/", "Opened by this session", 1900, 2, 1, link: "http://localhost:5173/viewer/", minutes: 190),
                item(.server, "Server localhost:5173", "vite.js, no page connected", 280, 1, link: "http://localhost:5173/", minutes: 200)]),
            group("c", "Fix flaky login tests", .working, "Checked the page for errors 3 min ago", 230, 34, [
                item(.chrome, "Background browser running checks", "Run by login.test.mjs, on localhost:4100/login/", 720, 41, 8, link: "http://localhost:4100/login/", watch: true, minutes: 2)]),
            group("d", "Release notes", .idle, nil, 140, 0, []),
            codex("Search page speed", .working, "Opened a page 1 min ago", 90, 12, [
                item(.chrome, "Background browser running checks", "Run by speed.test.cjs, on localhost:8080/search", 1150, 38, 10, link: "http://localhost:8080/search", watch: true, minutes: 4),
                item(.server, "Server localhost:8080", "server.py, 1 connection", 120, 6, link: "http://localhost:8080/")])]
        s.codex = CodexApp(memory: 880 << 20, average: 6, gpu: 0, graphicsMemory: 210 << 20, graphicsAverage: 2, graphicsGPU: 1, main: Item.Part(pid: 1, start: Date())); s.load.codex = 8; s.load.codexGPU = 11; s.squeezedCodex = 0
        let trees: [(String, String, String?)] = [("checkout-redesign", "webshop", "~/webshop/.claude/worktrees/checkout-redesign"), ("main", "viewer", nil), ("fix-login-tests", "webshop", "~/webshop/.claude/worktrees/fix-login-tests"), ("main", "webshop", nil), ("codex/search-speed", "webshop", "~/.codex/worktrees/search-speed/webshop")]
        for (i, t) in trees.enumerated() { s.groups[i].places = [Place(root: t.2.map { NSHomeDirectory() + $0.dropFirst() } ?? NSHomeDirectory() + "/" + t.1, project: t.1, branch: t.0, commit: nil, isWorktree: t.2 != nil)] }
        s.appMemory = 1250 << 20; s.appAverage = 14; s.graphicsMemory = 1600 << 20; s.graphicsAverage = 12; s.graphicsGPU = 9
        s.outside = [outside("Safari", "App, with 6 helpers", .app, 760, 11, 7), outside("Other parts of macOS", "402 small programs", .system, 940, 21), outside("Company security agent", "Security or management software on this Mac. Only whoever manages this Mac can change it", .managed, 420, 17),
                     outside("Notes", "App, with 3 helpers", .app, 130, 0), outside("macOS screen drawing", "Part of macOS, so it has no off button", .system, 90, 18, 6)]
        s.mac = Sys.Memory(used: 15 << 30, onDisk: 600 << 20, stored: 2 << 30); s.squeezed = 1500 << 20; s.fan = Fan.Reading(rpm: 4310, top: 7200)
        s.load.whole = 47; s.load.claude = 27; s.load.gpu = 79; s.load.claudeGPU = 55; s.load.seconds = 60; s.load.gpuPerPid = [1: 79]
        func b(_ n: String, _ d: String, _ c: Double, _ g: Double, _ item: String? = nil) -> Busy { Busy(name: n, detail: d, percent: c, gpu: g, itemID: item) }
        s.load.all = [b("Background browser taking pictures", "Checkout page redesign", 96, 31, s.groups[0].items[0].id), b("Background browser running checks", "Fix flaky login tests", 41, 8, s.groups[2].items[0].id), b("Background browser running checks", "Search page speed", 38, 10, s.groups[4].items[0].id), b("The session itself", "Fix flaky login tests", 34, 0), b("macOS screen drawing", "Draws every window", 18, 6), b("Company security agent", "Security or management software on this Mac", 17, 0)]
        s.load.top = Array(s.load.all.prefix(5))
        return s
    }
    static var history: [Minute] {
        let end = (Date().timeIntervalSince1970 / 60).rounded(.down) * 60
        return stride(from: 3 * 1440, to: 0, by: -1).compactMap { i in
            let t = end - Double(i) * 60, hour = Calendar.current.component(.hour, from: Date(timeIntervalSince1970: t)); guard (9..<21).contains(hour) else { return nil }
            var s = snapshot; let work = [10, 11, 14, 15, 16, 19].contains(hour) ? 1.0 : 0.25, wave = 1 + 0.3 * sin(Double(i) / 41)
            for g in s.groups.indices { for k in s.groups[g].items.indices { let f = g == 1 ? 0.6 + 0.4 * wave : work * wave; s.groups[g].items[k].average *= f; s.groups[g].items[k].gpu *= f; s.groups[g].items[k].memory = UInt64(Double(s.groups[g].items[k].memory) * (0.35 + 0.6 * f)) } }
            s.codex.average *= work * wave
            s.load.whole = 13 + 36 * work * wave; s.load.gpu = 8 + 70 * work * wave; s.load.claudeGPU = 5 + 47 * work * wave; s.load.codexGPU = 10 * work * wave; s.fan = Fan.Reading(rpm: 1500 + 3400 * work * wave, top: 7200)
            s.load.security = [("Company security agent", 9 + 14 * work * wave, 420 << 20)]; s.load.outside = [("macOS screen drawing", 18 * wave), ("Safari", 11), ("Spotlight", 5 * wave), ("macOS logging", 4)]
            return Minute(s, at: Date(timeIntervalSince1970: t))
        }
    }

    static func draw(_ folder: String) {
        _ = NSApplication.shared
        func save<V: View>(_ v: V, _ name: String, _ w: CGFloat, _ h: CGFloat, dark: Bool) {
            let host = NSHostingView(rootView: v.background(Color(nsColor: .windowBackgroundColor))); host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); host.frame = NSRect(x: 0, y: 0, width: w, height: h)
            let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false); win.appearance = host.appearance; win.contentView = host
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            guard let r = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        }
        let s = snapshot
        for dark in [false, true] {
            let end = dark ? "-dark" : ""
            func main(_ v: ViewBy, _ by: SortBy, outside: Bool = true) -> ContentView { let m = Model(saves: false); m.who = .both; m.showOutside = outside; m.recolor(s); m.snap = s; m.viewBy = v; m.sortBy = by; return ContentView(model: m, viewers: Viewers(), forPicture: true) }
            save(main(.session, .memory), "sessions" + end, 780, 2300, dark: dark)
            save(main(.session, .cpu, outside: false), "cards" + end, 780, 1960, dark: dark)
            save(main(.single, .gpu), "individually" + end, 780, 1980, dark: dark)
            save(HistoryView(store: .standard, span: .three, minutes: history, now: Date(), forPicture: true), "history" + end, 920, 2050, dark: dark)
        }
    }
}
