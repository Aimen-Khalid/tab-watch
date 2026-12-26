import SwiftUI
import AppKit

/// Something running that does not belong to Claude: an app with all its helpers, a single program, or a part of macOS.
struct Outside: Identifiable {
    enum Kind { case app, program, system, managed }
    let id: String
    let name: String
    var detail: String
    let kind: Kind
    var memory: UInt64 = 0
    var average = 0.0
    var gpu = 0.0
    var count = 0
    var main: Item.Part?            // who is asked to quit; nil where nothing may be turned off
    var canQuit: Bool { main != nil }
}

enum Others {
    /// macOS knows which app a helper works for, for example which web pages are Safari's.
    static let responsible: (@convention(c) (pid_t) -> pid_t)? = {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: (@convention(c) (pid_t) -> pid_t).self) }
    }()

    static func managed(_ path: String) -> Bool { Managed.name(path) != nil }
    static let folders = ["/Applications/", "/Users/", "/opt/", "/usr/local/", "/private/tmp/", "/tmp/"]

    /// An app the person opened themselves, that can be asked to quit like with Command-Q.
    static func quittable(_ a: NSRunningApplication) -> Bool {
        guard let path = a.bundleURL?.path, let id = a.bundleIdentifier, !a.isTerminated, a.processIdentifier != getpid(), !managed(path) else { return false }
        if id == "com.apple.finder" || id == "io.github.aimen-khalid.tab-watch" || id.hasPrefix("com.anthropic.") || path.hasSuffix("/Claude.app") || path.contains("/CoreServices/") { return false }
        return a.activationPolicy == .regular || (a.activationPolicy == .accessory && folders.contains { path.hasPrefix($0) } && !path.contains(".app/"))
    }

    static func list(names: [pid_t: String], parents: [pid_t: pid_t], rss: [pid_t: UInt64], load: Load, procs: [pid_t: Proc], owned: Set<pid_t>, boss of: (pid_t) -> pid_t?) -> [Outside] {
        let running = NSWorkspace.shared.runningApplications
        let apps = Dictionary(running.filter(quittable).map { ($0.processIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        let runningPids = Set(running.map(\.processIdentifier))
        var out: [String: Outside] = [:]
        for (pid, path) in names where pid != getpid() && !path.hasSuffix("/MacOS/Tabs & Trees") && !owned.contains(pid) {
            let memory = procs[pid]?.memory ?? rss[pid] ?? 0, average = load.perPid[pid] ?? 0
            var fresh: Outside
            let boss = of(pid) ?? pid
            if managed(path) || managed(names[parents[pid] ?? 0] ?? "") {
                let d = LoadMeter.describe(path, parent: parents[pid].flatMap { names[$0] })
                fresh = Outside(id: "managed-\(d.name)", name: d.name, detail: "\(d.detail). Only whoever manages this Mac can change it", kind: .managed)
            } else if let app = apps[boss] ?? apps[pid] {
                let who = app.processIdentifier
                fresh = Outside(id: "app-\(who)", name: app.localizedName ?? "App", detail: "App", kind: .app, main: procs[who].map { Item.Part(pid: who, start: $0.start) })
            } else if let p = procs[pid], folders.contains(where: path.hasPrefix), !path.contains("/Claude.app/"), !path.lowercased().contains("claude"), !(boss != pid && runningPids.contains(boss)) {
                let script = p.args.dropFirst().first { a in !a.hasPrefix("-") && [".js", ".cjs", ".mjs", ".py", ".sh", ".rb"].contains { a.hasSuffix($0) } }.map { ($0 as NSString).lastPathComponent }
                fresh = Outside(id: "program-\(pid)-\(p.start.timeIntervalSince1970)", name: (path as NSString).lastPathComponent, detail: script.map { "Program running \($0)" } ?? "Program", kind: .program, main: Item.Part(pid: pid, start: p.start))
            } else {
                let d = LoadMeter.describe(path, parent: parents[pid].flatMap { names[$0] })
                fresh = Outside(id: "system-\(d.name)", name: d.name, detail: path.contains("/Claude.app/") || path.lowercased().contains("claude") ? "Belongs to the Claude app" : "Part of macOS, so it has no off button", kind: .system)
            }
            var o = out[fresh.id] ?? { fresh.count = 0; return fresh }()
            o.memory += memory; o.average += average; o.gpu += load.gpuPerPid[pid] ?? 0; o.count += 1; out[o.id] = o
        }
        // Hundreds of small parts of macOS would hide the rest, so they share one line.
        var shown: [Outside] = [], small = Outside(id: "system-small", name: "Other parts of macOS", detail: "", kind: .system)
        for o in out.values {
            if o.kind == .system || o.kind == .program, o.memory < 150 << 20, o.average < 5, o.gpu < 5 { small.memory += o.memory; small.average += o.average; small.gpu += o.gpu; small.count += o.count } else { shown.append(o) }
        }
        if small.count > 0 { small.detail = "\(small.count) small programs"; shown.append(small) }
        return shown.map { o in var o = o; if o.kind == .app, o.count > 1 { o.detail = "App, with \(o.count - 1) helper\(o.count == 2 ? "" : "s")" }; return o }
    }

    /// Asks once and never forces, so an app can still offer to save. Returns false while it is still open.
    static func quit(_ o: Outside) async -> Bool {
        guard let m = o.main, Sys.identity(m.pid)?.start == m.start else { return true }
        if o.kind == .app {
            guard let a = NSRunningApplication(processIdentifier: m.pid), quittable(a) else { return false }
            a.terminate()
        } else { kill(m.pid, SIGTERM) }
        for _ in 0..<40 { if Sys.identity(m.pid)?.start != m.start { return true }; try? await Task.sleep(nanoseconds: 200_000_000) }
        return false
    }
}
