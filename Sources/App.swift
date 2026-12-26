import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications

@MainActor final class Model: ObservableObject {
    @Published var snap: Snapshot?
    @Published var closing: Set<String> = []
    @Published var note: String?
    @Published var pins = Set(UserDefaults.standard.stringArray(forKey: "pins") ?? []) {
        didSet { UserDefaults.standard.set(Array(pins), forKey: "pins") }
    }
    @Published var cleanup = UserDefaults.standard.bool(forKey: "cleanup") { didSet { UserDefaults.standard.set(cleanup, forKey: "cleanup") } }
    @Published var waitMinutes = UserDefaults.standard.object(forKey: "waitMinutes") as? Int ?? 60 { didSet { UserDefaults.standard.set(waitMinutes, forKey: "waitMinutes") } }
    @Published var alerts = UserDefaults.standard.object(forKey: "alerts") as? Bool ?? true {
        didSet { UserDefaults.standard.set(alerts, forKey: "alerts"); if alerts { askForAlerts() } }
    }
    @Published var alertsBlocked = false
    @Published var showOutside = UserDefaults.standard.object(forKey: "showOutside") as? Bool ?? true { didSet { if saves { UserDefaults.standard.set(showOutside, forKey: "showOutside") } } }
    @Published var viewBy = ViewBy(rawValue: UserDefaults.standard.string(forKey: "viewBy") ?? "") ?? .session { didSet { if saves { UserDefaults.standard.set(viewBy.rawValue, forKey: "viewBy") } } }
    @Published var sortBy = SortBy(rawValue: UserDefaults.standard.string(forKey: "sortBy") ?? "") ?? .memory { didSet { if saves { UserDefaults.standard.set(sortBy.rawValue, forKey: "sortBy") } } }
    @Published var openParts = UserDefaults.standard.bool(forKey: "openParts") { didSet { if saves { UserDefaults.standard.set(openParts, forKey: "openParts") } } }
    @Published var openBusy = UserDefaults.standard.bool(forKey: "openBusy") { didSet { if saves { UserDefaults.standard.set(openBusy, forKey: "openBusy") } } }
    @Published var who = Who(rawValue: UserDefaults.standard.string(forKey: "who") ?? "") ?? .both { didSet { if saves { UserDefaults.standard.set(who.rawValue, forKey: "who") } } }
    /// The choice only counts while there is something of Codex to choose.
    var shownWho: Who { snap?.hasCodex == true ? who : .both }
    private(set) var colors = UserDefaults.standard.dictionary(forKey: "colors") as? [String: Int] ?? [:]
    func color(_ g: Group) -> Color { g.id == Scanner.unlinked ? .gray : SessionColor.all[(colors[g.id] ?? 0) % SessionColor.all.count] }
    func recolor(_ s: Snapshot) {
        let new = SessionColor.assign(s.groups.map(\.id).filter { $0 != Scanner.unlinked }, keeping: colors)
        if new != colors { colors = new; if saves { UserDefaults.standard.set(new, forKey: "colors") } }
    }
    private var active: [String: Date] = [:]        // when each item was last seen busy, or first seen
    private var watch = Policy.PressureWatch()
    private var stuckSince: [String: Date] = [:], stuckTold: Set<String> = []
    var windowOpen = false { didSet { if windowOpen { Task { await refresh() } } } }
    var watching = false            // a live window is open, so its status must stay current
    var onChange: (() -> Void)?
    private let saves: Bool
    init(saves: Bool = true) { self.saves = saves }
    private let scanner = Scanner()
    private let queue = DispatchQueue(label: "scan", qos: .utility)
    private var scanning = false

    var pressure: Sys.Pressure { snap?.pressure ?? .normal }

    func start() {
        Task {
            await refresh()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            while true {
                await refresh()
                for _ in 0..<(windowOpen || watching ? 4 : 30) {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    if windowOpen || watching, Date().timeIntervalSince(last) > 4 { break }
                }
            }
        }
    }
    private var last = Date.distantPast

    func refresh() async {
        guard !scanning else { return }
        scanning = true
        let s = await withCheckedContinuation { [windowOpen] c in queue.async { [scanner] in scanner.watched = windowOpen; c.resume(returning: scanner.scan()) } }
        recolor(s)
        snap = s; last = Date(); scanning = false; onChange?()
        afterScan(s)
    }

    private var recorded = Date.distantPast
    private func afterScan(_ s: Snapshot) {
        if s.load.seconds >= 45, Date().timeIntervalSince(recorded) >= 58 { recorded = Date(); HistoryStore.standard.add(Minute(s, at: recorded)) }
        let now = Date(), all = s.groups.flatMap(\.items)
        var seen: [String: Date] = [:]
        for i in all { seen[i.id] = Policy.isActive(i) ? now : active[i.id] ?? now }
        active = seen
        if cleanup {
            let due = Policy.due(in: s, pins: pins, active: active, wait: Double(waitMinutes) * 60, now: now).filter { !closing.contains($0.id) }
            if !due.isEmpty { turnOff(due, automatic: true) }
        }
        for (i, g) in Policy.stuck(in: s, pins: pins, since: &stuckSince, told: &stuckTold, now: now) where alerts {
            notify(id: "stuck-\(i.id)", title: "\(i.name) has been busy for 10 minutes",
                   body: "It is using \(Int(i.average.rounded()))% of a core, but \(g.title) is idle. If you aren't using it, turn it off in Tabs & Trees.") {}
        }
        if alerts, watch.alert(s.pressure, now: now) { sendAlert(s) }
    }

    func askForAlerts() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in
            Task { @MainActor in self.alertsBlocked = !ok }
        }
    }

    private func sendAlert(_ s: Snapshot) {
        var body = ""
        if let g = s.groups.first {
            body = "Claude holds \(size(s.total))\(s.hasCodex ? " and Codex \(size(s.codexTotal))" : ""). \(g.title) uses the most, \(size(g.memory))." + (Policy.suggestion(in: s, pins: pins, now: Date()).map { " \($0.text)" } ?? "")
        }
        notify(id: "limit", title: s.pressure == .short ? "Your Mac has too little memory" : "Memory is getting tight", body: body) { self.watch.sent() }
    }

    private func notify(id: String, title: String, body: String, sent: @escaping @MainActor () -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { set in
            let status = set.authorizationStatus
            Task { @MainActor in
                self.alertsBlocked = status == .denied
                guard status == .authorized || status == .provisional else { return }
                sent()
                let c = UNMutableNotificationContent(); c.title = title; c.body = body
                try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
            }
        }
    }

    func free(_ g: Group) {
        note = nil; closing.insert(g.id)
        Task {
            // Look again first: the session may have started working since the window was drawn.
            await refresh()
            let now = snap?.groups.first { $0.id == g.id }
            let ok = if let now, now.canFree { await Scanner.free(now) } else { false }
            await refresh()
            closing.remove(g.id)
            note = ok ? "Freed about \(size(g.otherMemory)) from \(g.title). Send it a message to carry on."
                : "\(g.title) was not closed. It may have started working again."
        }
    }

    /// Turns off everything a session runs, then looks again and once more takes what came back.
    func end(_ g: Group) {
        let key = "end-" + g.id
        note = nil; closing.insert(key)
        Task {
            await refresh()
            let first = snap?.groups.first { $0.id == g.id }, before = first?.memory ?? g.memory
            var now = first
            for _ in 0..<2 { guard let n = now, n.canEnd else { break }; _ = await Scanner.end(n); await refresh(); now = snap?.groups.first { $0.id == g.id } }
            closing.remove(key)
            let left = now.map { $0.canEnd ? $0.items.count + ($0.engine.isEmpty ? 0 : 1) : 0 } ?? 0
            let n0 = g.shared && now?.state == .working ? " Codex is still working in it and may start something new." : ""
            note = left == 0 ? "Everything in \(g.title) is off. It was using about \(size(before)). The conversation is kept, so you can archive it now.\(n0)"
                : "\(left) of \(g.title)'s programs would not close, or came back. Try again, or quit \((g.tool ?? .claude).rawValue) to close them."
        }
    }

    func quit(_ o: Outside) {
        note = nil; closing.insert(o.id)
        Task {
            let ok = await Others.quit(o)
            await refresh(); closing.remove(o.id)
            note = ok ? "\(o.name) has closed. It was using about \(size(o.memory))." : "\(o.name) is still open. It may be asking whether to save something."
        }
    }

    func isPinned(_ i: Item, _ g: Group) -> Bool { pins.contains(Policy.pinKey(i, g)) }
    func togglePin(_ i: Item, _ g: Group) { let k = Policy.pinKey(i, g); if pins.remove(k) == nil { pins.insert(k) } }

    func turnOff(_ items: [Item], automatic: Bool = false) {
        note = nil
        closing.formUnion(items.map(\.id))
        Task {
            var failed = 0
            await withTaskGroup(of: Bool.self) { g in
                for i in items { g.addTask { await Scanner.turnOff(i) } }
                for await ok in g where !ok { failed += 1 }
            }
            await refresh()
            closing.subtract(items.map(\.id))
            note = failed == 0 ? "\(automatic ? "Automatic cleanup at \(Date().formatted(date: .omitted, time: .shortened)) turned" : "Turned") off \(items.count == 1 ? items[0].title : "\(items.count) things"), about \(size(items.reduce(0) { $0 + $1.memory })) in use before."
                : "\(failed) could not be turned off."
        }
    }

    var idleItems: [Item] { snap.map { Policy.closable(in: $0, pins: pins) } ?? [] }
    var suggestion: Policy.Suggestion? { snap.flatMap { Policy.suggestion(in: $0, pins: pins, now: Date()) } }
}

struct Pending: Identifiable { let id = UUID(); let title: String; let message: String; let items: [Item]; var session: Group? = nil; var outside: Outside? = nil; var ending = false }

struct ContentView: View {
    @ObservedObject var model: Model
    @ObservedObject var viewers: Viewers
    @State private var pending: Pending?
    @State private var idle: Idle?
    @State private var allBusy = false
    @State private var hold = OrderHold()
    var forPicture = false

    var body: some View {
        VStack(spacing: 0) {
            if let s = model.snap {
                header(s)
                Divider()
                if forPicture { list(s).frame(maxHeight: .infinity, alignment: .top) } else { ScrollView { list(s) } }
            } else {
                ProgressView("Looking at what Claude has open").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .sheet(item: $idle) { i in
            IdleSheet(parts: i.parts, color: model.color, turnOff: { list in
                // A session may have started working while the question was open. What is no longer idle stays.
                let still = Set(model.idleItems.map(\.id)), now = list.filter { still.contains($0.id) }
                idle = nil; if now.isEmpty { model.note = "Nothing was turned off, because none of it is idle any more." } else { model.turnOff(now) }
            }, cancel: { idle = nil })
        }
        .alert(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { p in
            if let g = p.session, p.ending { Button("Turn off everything", role: .destructive) { model.end(g) } }
            else if let g = p.session { Button("Free memory") { model.free(g) } }
            else if let o = p.outside { Button(o.kind == .app ? "Quit \(o.name)" : "Turn off") { model.quit(o) } }
            else { Button("Turn off", role: .destructive) { model.turnOff(p.items) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }

    private func header(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text("This Mac").font(.title3.weight(.semibold))
                Spacer()
                Button("Turn off everything idle") { confirmIdle() }.disabled(model.idleItems.isEmpty)
            }
            if let f = s.fan { fanSign(f, Policy.fanReason(s)) }
            HStack(spacing: 20) {
                if s.heat != .nominal {
                    Label(s.heat == .fair ? "The Mac is getting hot" : "Heat is slowing this Mac down", systemImage: "thermometer.high").foregroundStyle(s.heat == .fair ? Color.orange : Color.red)
                }
                HStack(spacing: 6) {
                    Text("Memory pressure").foregroundStyle(.secondary)
                    Circle().fill(s.pressure == .normal ? Color.green : s.pressure == .tight ? .orange : .red).frame(width: 8, height: 8)
                    Text(s.pressure.text)
                }.help("Whether macOS has enough memory to work with, the same as the graph in Activity Monitor. This decides the warnings, not how much Claude uses.")
                Spacer()
            }.lineLimit(1)
            HStack(alignment: .top, spacing: 24) {
                let all = Double(Sys.physicalMemory), used = Double(s.mac.used), mine = Double(s.claudeInMemory), theirs = Double(s.codexInMemory)
                let squeezed = [s.squeezed > 256 << 20 ? "Claude \(size(s.squeezed))" : nil, s.squeezedCodex > 256 << 20 ? "Codex \(size(s.squeezedCodex))" : nil].compactMap { $0 }
                gauge("Memory", used: size(s.mac.used), of: "of \(size(Sys.physicalMemory)) used", claude: size(s.claudeInMemory), codex: s.hasCodex ? size(s.codexInMemory) : nil, other: size(s.mac.used - s.claudeInMemory - s.codexInMemory), free: size(s.mac.free),
                      parts: (mine / all, theirs / all, (used - mine - theirs) / all), hot: s.pressure == .short,
                      note: squeezed.isEmpty ? nil : s.hasCodex ? "Squeezed or on the disk, at least: \(squeezed.joined(separator: ", "))" : "Claude has at least \(size(s.squeezed)) more that is squeezed or on the disk")
                let whole = min(s.load.whole, 100), part = min(s.load.claude, whole), part2 = min(s.load.codex, whole - part)
                gauge("CPU", used: "\(Int(whole.rounded()))%", of: "used", claude: "\(Int(part.rounded()))%", codex: s.hasCodex ? "\(Int(part2.rounded()))%" : nil, other: "\(max(0, Int(whole.rounded()) - Int(part.rounded()) - Int(part2.rounded())))%", free: "\(100 - Int(whole.rounded()))%",
                      parts: (part / 100, part2 / 100, (whole - part - part2) / 100), hot: false, note: nil)
                if let g = s.load.gpu {
                    let mineGPU = min(s.load.claudeGPU, g), codexGPU = min(s.load.codexGPU, g - mineGPU), untraced = max(0, g - s.load.gpuPerPid.values.reduce(0, +))
                    gauge("GPU, graphics chip", used: "\(Int(g.rounded()))%", of: "used", claude: "\(Int(mineGPU.rounded()))%", codex: s.hasCodex ? "\(Int(codexGPU.rounded()))%" : nil, other: "\(max(0, Int(g.rounded()) - Int(mineGPU.rounded()) - Int(codexGPU.rounded())))%", free: "\(100 - Int(g.rounded()))%",
                          parts: (mineGPU / 100, codexGPU / 100, (g - mineGPU - codexGPU) / 100), hot: false, note: untraced >= 10 ? "\(Int(untraced.rounded()))% of it can't be traced to a program" : nil)
                }
            }
            let who = model.shownWho, whole = (who == .codex ? 0 : s.total) + (who == .claude ? 0 : s.codexTotal), squeezedPart = (who == .codex ? 0 : s.squeezed) + (who == .claude ? 0 : s.squeezedCodex)
            fold("What \(who == .codex ? "Codex's" : who == .both && s.hasCodex ? "Claude's and Codex's" : "Claude's") \(size(whole)) is\(squeezedPart > 256 << 20 ? ", with the squeezed part" : "")", $model.openParts)
            if model.openParts {
            let parts: [(String, UInt64, Color)] = [
                ("Browser tabs (\(s.count(.tab, who)))", s.sum(.tab, who), .blue),
                ("Tab graphics, shared", (who == .codex ? 0 : s.graphicsMemory) + (who == .claude ? 0 : s.codex.graphicsMemory), .cyan),
                ("Background browsers (\(s.count(.chrome, who)))", s.sum(.chrome, who), .orange),
                ("Servers (\(s.count(.server, who)))", s.sum(.server, who), .green),
                ("Claude and sessions", who == .codex ? 0 : s.appMemory + s.sessionMemory(.claude), .gray),
                ("Codex and sessions", who == .claude ? 0 : s.codex.memory + s.sessionMemory(.codex), .chartCodex)].filter { $0.0 != (who == .codex ? "Claude and sessions" : who == .claude || !s.hasCodex ? "Codex and sessions" : "") }
            GeometryReader { g in
                HStack(spacing: 2) {
                    ForEach(parts.filter { $0.1 > 0 }, id: \.0) { p in
                        Rectangle().fill(p.2).frame(width: max(2, (g.size.width - 8) * Double(p.1) / Double(max(whole, 1))))
                    }
                }
            }.frame(height: 10).clipShape(RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(parts, id: \.0) { p in
                    HStack(spacing: 6) {
                        Circle().fill(p.2).frame(width: 8, height: 8)
                        Text(p.0).foregroundStyle(.secondary)
                        Text(size(p.1)).monospacedDigit()
                    }.font(.callout)
                }
            }
            }
            if s.pressure != .normal {
                Label(s.pressure == .short ? "Your Mac has too little memory now. Turning something off will help." : "Memory is getting tight. Turning off something large will keep the Mac quick.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(s.pressure == .short ? Color.red : Color.orange).font(.callout)
            }
            if !s.load.top.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        fold("Working hard now", $model.openBusy, strong: true)
                        if !model.openBusy, let t = s.load.top.first { Text("\(t.name)\(t.itemID != nil ? ", \(t.detail)" : "")").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
                        if model.openBusy {
                        Text(s.load.seconds >= 50 ? "average of the last minute" : "average of the last \(Int(s.load.seconds)) seconds").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.openBusy { Button(allBusy ? "Show less" : "Show all \(s.load.all.count)") { allBusy.toggle() }.buttonStyle(.link).font(.callout) }
                    }.help("What is most likely warming the Mac. 100% is one full core of the \(Int(LoadMeter.cores)) in this Mac.")
                    if model.openBusy { if allBusy { ScrollView { VStack(spacing: 6) { ForEach(s.load.all) { b in busy(b, s) } } }.frame(height: 260) }
                    else { ForEach(s.load.top) { b in busy(b, s) } } }
                }
                .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            }
            if let g = model.suggestion {
                HStack(spacing: 10) {
                    Image(systemName: "lightbulb").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(g.text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let k = g.pin { Button("Keep") { model.pins.insert(k) }.help("Leave this open and stop suggesting it") }
                    Button("Turn off") { model.turnOff(g.items) }.disabled(g.items.contains { model.closing.contains($0.id) })
                }
                .padding(10).background(RoundedRectangle(cornerRadius: 8).fill(Color.accentColor.opacity(0.1)))
            }
            if let n = model.note { Text(n).font(.callout).foregroundStyle(.secondary) }
        }.padding(16)
    }

    /// A line that opens and closes what is under it.
    private func fold(_ title: String, _ open: Binding<Bool>, strong: Bool = false) -> some View {
        Button { open.wrappedValue.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(open.wrappedValue ? 90 : 0)).foregroundStyle(.secondary)
                Text(title).font(strong ? .headline : .callout).foregroundStyle(strong ? Color.primary : .secondary)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize().accessibilityValue(open.wrappedValue ? "Open" : "Closed")
    }

    /// How much is used, whose it is, and how much is free, the same way for memory and CPU.
    private func gauge(_ name: String, used: String, of: String, claude: String, codex: String?, other: String, free: String, parts: (Double, Double, Double), hot: Bool, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(name).font(.headline)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(used).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                Text(of).foregroundStyle(.secondary).lineLimit(1)
            }
            GeometryReader { g in
                HStack(spacing: 2) {
                    if parts.0 > 0 { Rectangle().fill(Color.chartClaude).frame(width: max(2, g.size.width * parts.0 - 2)) }
                    if parts.1 > 0 { Rectangle().fill(Color.chartCodex).frame(width: max(2, g.size.width * parts.1 - 2)) }
                    if parts.2 > 0 { Rectangle().fill(Color.chartGray).frame(width: max(2, g.size.width * parts.2 - 2)) }
                    Rectangle().fill(Color.secondary.opacity(0.15))
                }
            }.frame(height: 10).clipShape(RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
            HStack(spacing: 12) {
                share("Claude", claude, .chartClaude, hot: hot); if let codex { share("Codex", codex, .chartCodex, hot: hot) }; share("Other", other, .chartGray, hot: false); share(name == "Memory" ? "Free" : "Idle", free, .secondary.opacity(0.3), hot: false)
            }.font(.callout)
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .topLeading)
    }
    private func share(_ v: Double, _ of: String) -> String { "\(Int(v.rounded()))% \(of)" }
    private func work(_ cpu: Double, _ gpu: Double) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            if model.sortBy == .gpu {
                Text(share(gpu, "GPU")).font(.callout); Text("\(Int(cpu.rounded()))% CPU").font(.caption)
            } else {
                Text("\(Int(cpu.rounded()))% CPU").font(.callout)
                if gpu >= 1 { Text(share(gpu, "GPU")).font(.caption) }
            }
        }.foregroundStyle(.secondary).monospacedDigit().frame(width: 76, alignment: .trailing)
    }
    /// The first thing to see when the fan can be heard: that the app has noticed, how fast it is, and why.
    private func fanSign(_ f: Fan.Reading, _ why: String?) -> some View {
        let state = Policy.fanState(f), color: Color = state == .fast ? .red : state == .running ? .orange : .secondary
        let speed = f.rpm < 1 ? "" : "\(Int(f.rpm.rounded()).formatted()) rpm" + (f.top > 0 ? ", \(min(100, Int((f.rpm / f.top * 100).rounded())))% of full speed" : "")
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "fanblades.fill").font(.system(size: state == .quiet ? 15 : 26)).foregroundStyle(color).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(f.rpm < 1 ? "The fan is off" : state == .fast ? "The fan is running fast" : state == .running ? "The fan is running" : "The fan is quiet").font(state == .quiet ? .body : .headline)
                    Text(speed).foregroundStyle(.secondary).monospacedDigit()
                }
                if let why { Text(why).font(.callout).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 0)
        }
        .padding(state == .quiet ? 0 : 12)
        .background(RoundedRectangle(cornerRadius: 9).fill(state == .quiet ? Color.clear : color.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(state == .quiet ? Color.clear : color.opacity(0.45)))
        .accessibilityElement(children: .combine)
    }
    private func share(_ label: String, _ value: String, _ color: Color, hot: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) { Circle().fill(color).frame(width: 8, height: 8); Text(label).foregroundStyle(.secondary) }
            Text(value).fontWeight(.semibold).monospacedDigit().foregroundStyle(hot ? Color.red : Color.primary)
        }.fixedSize()
    }

    private func busy(_ b: Busy, _ s: Snapshot) -> some View {
        HStack(spacing: 8) {
            Text(b.name).lineLimit(1).truncationMode(.middle)
            Text(b.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 8)
            if b.gpu >= 1 { Text("\(Int(b.gpu.rounded()))% of GPU").font(.callout).monospacedDigit() }
            Text("\(Int(b.percent.rounded()))% of a core").font(.callout).monospacedDigit().frame(width: 104, alignment: .trailing)
            ZStack {
                if let id = b.itemID, let g = s.groups.first(where: { $0.items.contains { $0.id == id } }), let i = g.items.first(where: { $0.id == id }) {
                    Button(model.closing.contains(id) ? "Closing" : "Turn off") { confirm([i], g) }
                        .controlSize(.small).disabled(model.closing.contains(id)).accessibilityLabel("Turn off \(b.name)")
                }
            }.frame(width: 66, height: 18, alignment: .trailing)
        }
    }

    private func list(_ s: Snapshot) -> some View {
        VStack(spacing: 12) {
            if !s.claudeRunning, model.shownWho != .codex { Text("Claude is not open.").foregroundStyle(.secondary) }
            if s.hasCodex {
                HStack { Picker("Sessions of", selection: $model.who) { ForEach(Who.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).fixedSize().help("Whose sessions to show below"); Spacer() }
            }
            HStack(spacing: 14) {
                Picker("Show", selection: $model.viewBy) { ForEach(ViewBy.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).fixedSize()
                Picker("Highest first", selection: $model.sortBy) { ForEach(SortBy.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).fixedSize()
                Toggle(s.hasCodex ? "Outside both" : "Outside Claude", isOn: $model.showOutside).toggleStyle(.checkbox).help("Also list apps and programs that do not belong to \(s.hasCodex ? "Claude or Codex" : "Claude")")
                Spacer()
            }
            let who = model.shownWho, key = model.viewBy.rawValue + model.sortBy.rawValue + who.rawValue
            if model.viewBy == .session {
                let cards = Rows.hold(Rows.cards(s, by: model.sortBy, outside: model.showOutside, who: who), hold.current(key))
                LazyVStack(spacing: 12) {
                    ForEach(cards) { c in
                        switch c.what { case .session(let g): card(g); case .codexApp(let c): codexCard(c); case .outside(let l): outsideCard(l) }
                    }
                }.onContinuousHover { if case .active = $0 { hold.touch(key, cards.map(\.id)) } else { hold.release() } }
            } else {
                let list = Rows.hold(Rows.single(s, by: model.sortBy, outside: model.showOutside, who: who), hold.current(key))
                LazyVStack(alignment: .leading, spacing: 10) { ForEach(list) { r in single(r) } }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
                    .onContinuousHover { if case .active = $0 { hold.touch(key, list.map(\.id)) } else { hold.release() } }
            }
            Text("Memory for drawing tabs is shared by all of them, so it can't be shown per tab. Turning off a tab in a working session may interrupt it, and the session may open it again.")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(16)
    }

    @ViewBuilder private func single(_ r: Row) -> some View {
        switch r.what {
        case .item(let i): if let g = r.group { row(i, g, named: true) }
        case .helpers(let l): if let g = r.group { helpers(l, g, named: true) }
        case .session: if let g = r.group { engine(g, named: true) }
        case .outside(let o): outsideRow(o, chip: true).padding(.horizontal, 8).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 7).fill(Self.outsideTint)).padding(.horizontal, -8)
        case .app(let name, let detail, let quit):
            HStack(spacing: 10) {
                Image(systemName: "app").frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) { Text(name); Text(detail).font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                work(r.average, r.gpu)
                Text(size(r.memory)).monospacedDigit().frame(width: 66, alignment: .trailing)
                if let quit { quitCodex(quit).fixedSize().frame(width: 106, alignment: .trailing) } else { Color.clear.frame(width: 106, height: 1) }
            }
        }
    }

    static let outsideTint = Color(light: 0xf3effb, dark: 0x2a2536)

    private func quitCodex(_ o: Outside) -> some View {
        Button(model.closing.contains(o.id) ? "Closing" : "Quit Codex") {
            pending = Pending(title: "Quit Codex?", message: "Closes the app with all of its sessions, like Command-Q. Anything it is working on stops. Your conversations are kept.", items: [], outside: o)
        }.disabled(model.closing.contains(o.id))
    }

    /// The app behind all Codex sessions. Its memory cannot be divided between them.
    private func codexCard(_ c: CodexApp) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Codex app").font(.headline)
                Text("Its windows, and the one program that runs all Codex sessions").font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if c.gpu + c.graphicsGPU >= 1 || model.sortBy == .gpu { Text("\(Int((c.gpu + c.graphicsGPU).rounded()))% GPU").font(.callout).foregroundStyle(.secondary).monospacedDigit() }
            Text("\(Int((c.average + c.graphicsAverage).rounded()))% CPU").font(.callout).foregroundStyle(.secondary).monospacedDigit()
            Text(size(c.memory + c.graphicsMemory)).font(.headline).monospacedDigit()
            if let o = c.asApp { quitCodex(o).fixedSize() }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
    }

    private func outsideCard(_ list: [Outside]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(model.snap?.hasCodex == true ? "Outside Claude and Codex" : "Outside Claude").font(.headline)
                Text("Your other apps, macOS and security software").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if list.reduce(0) { $0 + $1.gpu } >= 1 || model.sortBy == .gpu { Text("\(Int((list.reduce(0) { $0 + $1.gpu }).rounded()))% GPU").font(.callout).foregroundStyle(.secondary).monospacedDigit() }
                Text("\(Int(list.reduce(0) { $0 + $1.average }.rounded()))% CPU").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Text(size(list.reduce(0) { $0 + $1.memory })).font(.headline).monospacedDigit()
            }
            ForEach(list) { o in outsideRow(o, chip: false) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Self.outsideTint))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(light: 0xd9cff0, dark: 0x453b5c)))
    }

    private func outsideRow(_ o: Outside, chip: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: o.kind == .app ? "app.dashed" : o.kind == .program ? "terminal" : o.kind == .managed ? "lock.shield" : "gearshape.2").frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(o.name).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    if chip { Text("Outside").font(.caption.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 2).background(Capsule().fill(Color(light: 0xe0d6f5, dark: 0x463b61))).fixedSize() }
                    Text(o.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.help(o.detail)
            Spacer(minLength: 8)
            work(o.average, o.gpu)
            Text(size(o.memory)).monospacedDigit().frame(width: 66, alignment: .trailing)
            ZStack(alignment: .trailing) {
                Color.clear
                if o.canQuit {
                    Button(model.closing.contains(o.id) ? "Closing" : "Turn off") {
                        pending = Pending(title: o.kind == .app ? "Quit \(o.name)?" : "Turn off \(o.name)?",
                            message: o.kind == .app ? "It closes the normal way, so it can ask you to save anything unsaved." : "This is not part of Claude. Whatever uses it will stop, and it may lose unsaved work.", items: [], outside: o)
                    }.disabled(model.closing.contains(o.id)).accessibilityLabel("Turn off \(o.name)")
                }
            }.frame(width: 106, height: 22)
        }
    }

    private func helpers(_ folded: [Item], _ g: Group, named: Bool) -> some View {
        line(icon: "server.rack", title: "\(folded.count) leftover helpers", detail: "Their servers have closed, so nothing can use them", help: Self.about(folded[0]), link: nil, chip: named ? g : nil, show: nil, pin: nil, guess: false,
             memory: folded.reduce(0) { $0 + $1.memory }, cpu: folded.reduce(0) { $0 + $1.average },
             busy: folded.contains { model.closing.contains($0.id) }) { confirm(folded, g) }
    }

    private func card(_ g: Group) -> some View {
        let small = g.items.filter(\.leftover)
        let folded = small.count >= 2 ? small : []
        let rows = g.items.filter { i in !folded.contains { $0.id == i.id } }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(model.color(g)).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(g.title).font(.headline).lineLimit(1)
                if model.snap?.hasCodex == true, let t = g.tool { Text(t.rawValue).font(.caption.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill((t == .codex ? Color.chartCodex : .chartClaude).opacity(0.18))).fixedSize() }
                if g.state != .unknown {
                    HStack(spacing: 4) {
                        Circle().fill(g.state == .working ? Color.green : Color.secondary.opacity(0.5)).frame(width: 7, height: 7)
                        Text(g.state.rawValue)
                    }.font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if g.gpu >= 1 || model.sortBy == .gpu { Text("\(Int((g.gpu).rounded()))% GPU").font(.callout).foregroundStyle(.secondary).monospacedDigit() }
                Text("\(Int(g.average.rounded()))% CPU").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Text(size(g.memory)).font(.headline).monospacedDigit()
                if g.canEnd {
                    let busy = model.closing.contains("end-" + g.id)
                    Button(busy ? "Closing" : "Turn off all") { confirmEnd(g) }.disabled(busy).fixedSize()
                        .help("For when you are done with this session. Turns off its browsers, tabs, servers and \(g.shared ? "commands" : "its own program"). The conversation is kept.")
                        .accessibilityLabel("Turn off everything in \(g.title)")
                }
                if let u = g.link {
                    Button { NSWorkspace.shared.open(u) } label: { Image(systemName: "arrow.up.forward.app") }
                        .buttonStyle(.borderless).help("Open this session in \((g.tool ?? .claude).rawValue)").accessibilityLabel("Open \(g.title) in \((g.tool ?? .claude).rawValue)")
                }
            }
            if let p = g.places.first { place(p, others: Array(g.places.dropFirst())) }
            if let st = g.step { Text("Last browser step: \(st)").font(.callout).foregroundStyle(.secondary) }
            ForEach(rows) { i in row(i, g) }
            if !folded.isEmpty {
                helpers(folded, g, named: false)
            }
            if g.otherMemory > 0 { engine(g, named: false) }
            else if g.shared, g.items.isEmpty { Text("Nothing of its own is open. The session runs inside the Codex app.").font(.callout).foregroundStyle(.secondary) }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: .separatorColor)))
    }

    private func row(_ i: Item, _ g: Group, named: Bool = false) -> some View {
        let icon = i.kind == .tab ? "macwindow" : i.kind == .chrome ? "eye.slash" : "server.rack"
        return line(icon: icon, title: i.title, detail: "\(i.needed && i.connected == 0 ? "\(i.detail), in use" : i.detail), started \(Scanner.ago(i.start))", help: Self.about(i), link: i.link, chip: named ? g : nil, show: i.kind != .chrome ? nil : (i.watch != nil, viewers.open.contains(i.id), { viewers.toggle(i, session: g.title) }),
                    pin: i.leftover ? nil : (model.isPinned(i, g), { model.togglePin(i, g) }), guess: i.guess, memory: i.memory,
                    cpu: i.average, gpu: i.gpu, busy: model.closing.contains(i.id)) { confirm([i], g) }
    }

    private func line(icon: String, title: String, detail: String, help: String, link: URL?, chip: Group? = nil, show: (can: Bool, open: Bool, toggle: () -> Void)?, pin: (on: Bool, toggle: () -> Void)?, guess: Bool, memory: UInt64, cpu: Double, gpu: Double = 0, busy: Bool, off: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let link {
                        Button { NSWorkspace.shared.open(link) } label: {
                            HStack(spacing: 4) {
                                Text(title).lineLimit(1).truncationMode(.middle)
                                Image(systemName: "arrow.up.right").font(.caption2)
                            }.foregroundStyle(Color(nsColor: .linkColor))
                        }.buttonStyle(.plain).onHover { $0 ? NSCursor.pointingHand.push() : NSCursor.pop() }
                        .help("Open \(link.absoluteString) in your browser").accessibilityLabel("Open \(title) in your browser")
                    } else { Text(title).lineLimit(1).truncationMode(.middle) }
                    if guess { Text("Best guess").font(.caption).padding(.horizontal, 5).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15))).fixedSize() }
                }
                HStack(spacing: 6) {
                    if let chip { SessionChip(group: chip, color: model.color(chip)) }
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.help(help)
            Spacer(minLength: 8)
            if let show {
                Button(show.open ? "Hide" : "Show", action: show.toggle).disabled(!show.can)
                    .help(show.can ? "See a live picture of what this browser is doing. You can only watch, so it can't be disturbed." : "This browser was started without a live picture. Start it with --remote-debugging-port=0 to be able to watch it.")
                    .accessibilityLabel("\(show.open ? "Hide" : "Show") \(title)")
            }
            work(cpu, gpu)
            Text(size(memory)).monospacedDigit().frame(width: 66, alignment: .trailing)
            ZStack {
                if let pin {
                    Button(action: pin.toggle) { Image(systemName: pin.on ? "pin.fill" : "pin").foregroundStyle(pin.on ? Color.accentColor : Color.secondary) }
                        .buttonStyle(.borderless).help(pin.on ? "Kept. Click to allow cleanup again" : "Keep this open during any cleanup")
                        .accessibilityLabel(pin.on ? "Stop keeping \(title)" : "Keep \(title)")
                }
            }.frame(width: 18, height: 18)
            Button(busy ? "Closing" : "Turn off", action: off).disabled(busy).frame(width: 78, alignment: .trailing)
                .accessibilityLabel("Turn off \(title)")
        }
    }

    /// The branch a session works on, and the folder when that is a worktree.
    private func place(_ p: Place, others: [Place]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(.secondary).accessibilityHidden(true)
            Text(p.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle).textSelection(.enabled).layoutPriority(1)
            Text("in \(p.project)").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            if p.isWorktree {
                Button { NSWorkspace.shared.open(URL(fileURLWithPath: p.root)) } label: { Text("Worktree \(p.shortRoot)").lineLimit(1).truncationMode(.middle) }
                    .buttonStyle(.link).help("Open \(p.shortRoot) in Finder")
                Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(p.root, forType: .string) } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).help("Copy the path").accessibilityLabel("Copy the worktree path")
            }
            if !others.isEmpty { Text("and \(others.count) more").foregroundStyle(.secondary).fixedSize().help(others.map { (["\($0.name), \($0.shortRoot)"] + $0.progress).joined(separator: ", ") }.joined(separator: "\n")) }
        }
            if !p.progress.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch").hidden().accessibilityHidden(true)
                    Text(p.progress.joined(separator: "  ·  ")).foregroundStyle(p.work?.changes ?? 0 > 0 ? Color.primary : .secondary).monospacedDigit()
                }.help("Counted in \(p.shortRoot). A new folder counts as one change.")
            }
        }.font(.callout)
    }

    private func engine(_ g: Group, named: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bubble.left").frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(g.shared ? "Commands it runs" : "The session itself")
                HStack(spacing: 6) {
                    if named { SessionChip(group: g, color: model.color(g)) }
                    Text(g.shared ? "\(g.engine.count) small program\(g.engine.count == 1 ? "" : "s"). The session itself runs inside the Codex app" : g.state == .working ? "\((g.tool ?? .claude).rawValue) working in this session" : "\((g.tool ?? .claude).rawValue) kept ready for your next message").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.help(g.tool == .codex ? "What this session has started and what is still running." : "The Claude program and small helpers behind this session. When the session is idle with nothing open, Free memory closes them and keeps the conversation.")
            Spacer(minLength: 8)
            work((g.otherAverage + g.finished), g.otherGPU)
            Text(size(g.otherMemory)).monospacedDigit().frame(width: 66, alignment: .trailing)
            if g.canFree {
                Button(model.closing.contains(g.id) ? "Closing" : "Free memory") {
                    pending = Pending(title: "Free the memory of \(g.title)?",
                        message: "The conversation stays in Claude and carries on when you send it a message. A timer or repeating task set inside this session will stop.",
                        items: [], session: g)
                }.disabled(model.closing.contains(g.id)).fixedSize().frame(width: 106, alignment: .trailing)
                .accessibilityLabel("Free memory of \(g.title)")
            } else { Color.clear.frame(width: 106, height: 1) }
        }
    }

    static func about(_ i: Item) -> String {
        if i.leftover { return "A small program that only its own server could reach. The server has closed, so this is safe to turn off." }
        switch i.kind {
        case .tab: return "A page in the browser inside the app. Full address: \(i.title)"
        case .chrome: return "A Google Chrome that a session runs out of sight to take pictures or test pages. It is separate from the Chrome you browse in."
        case .server: return "Makes a page available on this Mac. Pages from it stop loading when it is off."
        }
    }

    private func confirm(_ items: [Item], _ g: Group) {
        if items.allSatisfy(\.leftover) { model.turnOff(items); return }     // nothing can be using these
        let one = items.count == 1 ? items[0] : nil
        var m = ""
        if g.state == .working { m += "\(g.title) is working now. This may interrupt it, and it may open this again. " }
        if let one, model.isPinned(one, g) { m += "You chose to keep this. " }
        if let one, one.needed, one.connected == 0 { m += "Another page or session has been using this server. " }
        if let one, one.guess { m += "The link to this session is a best guess. " }
        if let one, one.connected > 0 { m += "A page is connected to this server and will stop loading. " }
        if one?.kind == .server || one == nil { m += "Anything using it will need it started again. " }
        if one?.kind == .tab { m += "Anything typed into the page is lost." }
        if g.state != .working, one == nil || (one!.kind != .tab && !one!.guess && one!.connected == 0 && !one!.needed && !model.isPinned(one!, g)) {
            model.turnOff(items); return            // nothing is using it, so no question is needed
        }
        pending = Pending(title: "Turn off \(one?.title ?? "\(items.count) small servers")?", message: m, items: items)
    }

    private func confirmEnd(_ g: Group) {
        var m = g.state == .working ? g.shared ? "Codex is working in this session now and may start these again. Stop it in Codex first if you are done with it.\n\n" : "This session is working now. It will stop in the middle of what it is doing.\n\n" : ""
        func count(_ k: Kind, _ one: String, _ many: String) -> String? { let n = g.items.filter { $0.kind == k }.count; return n == 0 ? nil : n == 1 ? "1 " + one : "\(n) " + many }
        let what = [count(.chrome, "background browser", "background browsers"), count(.tab, "tab", "tabs"), count(.server, "server", "servers"), g.engine.isEmpty ? nil : g.shared ? "the commands it runs" : "its own program"].compactMap { $0 }
        m += "Turns off " + what.formatted(.list(type: .and)) + ", about \(size(g.memory))."
        if g.items.contains(where: { $0.needed || $0.connected > 0 }) { m += " Another page or session may be using one of its servers." }
        if g.items.contains(where: { model.isPinned($0, g) }) { m += " This includes something you chose to keep." }
        if g.items.contains(where: \.guess) { m += " One link to this session is a best guess." }
        m += g.shared ? "\n\nThe conversation is kept. The Codex app stays open, because it runs all of its sessions together." : "\n\nThe conversation is kept. Timers and repeating tasks set inside this session will stop."
        pending = Pending(title: "Turn off everything in \(g.title)?", message: m, items: [], session: g, ending: true)
    }

    private func confirmIdle() { if let s = model.snap { let p = IdleSheet.parts(s, pins: model.pins); if !p.isEmpty { idle = Idle(parts: p) } } }
    struct Idle: Identifiable { let id = UUID(); let parts: [IdleSheet.Part] }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    @State private var login = SMAppService.mainApp.status == .enabled
    @State private var problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Open when I log in", isOn: Binding(get: { login }, set: { on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; problem = nil }
                catch { problem = "macOS did not allow this: \(error.localizedDescription)" }
                login = SMAppService.mainApp.status == .enabled
            }))
            Divider()
            Toggle("Alert me when memory is short or something is stuck", isOn: $model.alerts)
            if model.alerts && model.alertsBlocked { Text("macOS is blocking alerts. Allow Tabs & Trees in System Settings, Notifications.").font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Toggle("Clean up automatically", isOn: $model.cleanup)
            Picker("After being quiet for", selection: $model.waitMinutes) {
                Text("30 min").tag(30); Text("1 hour").tag(60); Text("2 hours").tag(120); Text("4 hours").tag(240)
            }.disabled(!model.cleanup)
            Text("Never closes working sessions, kept items, best guesses or servers in use.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            if let problem { Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Text("Closing the window keeps the number in the menu bar and the history recording.").font(.caption).foregroundStyle(.secondary)
            Button("Quit Tabs & Trees") { NSApp.terminate(nil) }
        }.padding(16).frame(width: 300, alignment: .leading)
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let model = Model()
    let viewers = Viewers()
    var item: NSStatusItem!
    var window: NSWindow!

    private var awake: NSObjectProtocol?
    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu(), app = NSMenuItem(), sub = NSMenu()
        sub.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        sub.addItem(withTitle: "Quit Tabs & Trees", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = sub; menu.addItem(app); NSApp.mainMenu = menu

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "Tabs & Trees")
        item.button?.imagePosition = .imageLeading
        item.button?.target = self; item.button?.action = #selector(toggle)
        model.onChange = { [weak self] in self?.title() }

        viewers.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 680),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Tabs & Trees"; window.isReleasedWhenClosed = false; window.delegate = self
        window.contentViewController = NSHostingController(rootView: MainView(model: model, viewers: viewers))
        window.setContentSize(NSSize(width: 760, height: 680))
        window.center(); window.setFrameAutosaveName("main")
        UNUserNotificationCenter.current().delegate = self
        if model.alerts { model.askForAlerts() }
        // macOS would otherwise slow an app without a window, and the recording would get holes. The Mac may still sleep.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Recording memory and CPU once a minute")
        model.start()
        if CommandLine.arguments.contains("--quiet") { NSApp.setActivationPolicy(.accessory) } else { show() }
    }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list] }
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async { await MainActor.run { self.show() } }
    private func title() {
        guard let s = model.snap else { return }
        let text = NSMutableAttributedString(string: " " + size(s.total + s.codexTotal), attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: model.pressure == .short ? NSColor.systemRed : model.pressure == .tight ? NSColor.systemOrange : NSColor.labelColor])
        // A fan beside the number while it can be heard, so it is noticed without opening the window.
        if let f = s.fan, case let state = Policy.fanState(f), state != .quiet,
           let fan = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: "The fan is running")?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [state == .fast ? .systemRed : .systemOrange]))) {
            let mark = NSTextAttachment(); mark.image = fan; mark.bounds = NSRect(x: 0, y: -2, width: fan.size.width, height: fan.size.height)
            text.append(NSAttributedString(string: " ")); text.append(NSAttributedString(attachment: mark))
        }
        item.button?.attributedTitle = text
        item.button?.toolTip = (s.fan.map { Policy.fanState($0) == .quiet ? "" : "The fan is running at \(Int($0.rpm.rounded()).formatted()) rpm. " } ?? "") + "Memory held by Claude\(s.hasCodex ? " and Codex" : ""). Memory pressure on this Mac: \(model.pressure.text.lowercased())"
    }
    @objc func toggle() { if window.isVisible && NSApp.isActive { window.performClose(nil) } else { show() } }
    func show() {
        NSApp.setActivationPolicy(.regular); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); model.windowOpen = true
    }
    /// Behind other windows, or on another desktop, nothing is drawn and the slow pace of a closed window is enough.
    func windowDidChangeOcclusionState(_ n: Notification) { let seen = window.isVisible && window.occlusionState.contains(.visible); if model.windowOpen != seen { model.windowOpen = seen } }
    func windowWillClose(_ n: Notification) { model.windowOpen = false; NSApp.setActivationPolicy(.accessory) }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows v: Bool) -> Bool { show(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

@main enum Main {
    @MainActor static func main() {
        let a = CommandLine.arguments
        if let i = a.firstIndex(of: "--demo-pictures"), a.count > i + 1 { Demo.draw(a[i + 1]); return }
        if let i = a.firstIndex(of: "--history-picture"), a.count > i + 2 { historyPicture(a[i + 1], a[i + 2]); return }
        if let i = a.firstIndex(of: "--live-picture"), a.count > i + 1 { livePicture(a[i + 1]); return }
        if let i = a.firstIndex(of: "--picture"), a.count > i + 1 { picture(a[i + 1]); return }   // draws the window to a file, for checking
        let app = NSApplication.shared, d = Delegate()
        app.delegate = d
        withExtendedLifetime(d) { app.run() }
    }
    @MainActor static func historyPicture(_ folder: String, _ path: String) {
        _ = NSApplication.shared
        let store = HistoryStore(URL(fileURLWithPath: folder)); var list: [Minute]?
        Task { list = await store.load(since: Date().addingTimeInterval(-7 * 86400)) }
        while list == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard let m = list, let last = m.last else { print("nothing to draw"); return }
        for dark in [false, true] {
            let v = NSHostingView(rootView: HistoryView(store: store, span: .week, minutes: m, now: last.date, forPicture: true).background(Color(light: 0xffffff, dark: 0x191919)))
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); v.frame = NSRect(x: 0, y: 0, width: 920, height: 1560)
            let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false); w.appearance = v.appearance; w.contentView = v
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + (dark ? "-dark.png" : "-light.png")))
        }
        print("report", Report.pdf(m, from: m[0].date, to: last.date, url: URL(fileURLWithPath: path + ".pdf")))
        try? Figures(m, from: m[0].date, to: last.date).csv.write(toFile: path + ".csv", atomically: true, encoding: .utf8)
    }
    @MainActor static func livePicture(_ path: String) {
        _ = NSApplication.shared
        let m = Model(), live = LiveView(port: 1)
        let item = Item(kind: .chrome, pid: 1, start: .now, title: "Background browser", detail: "", memory: 0, cpu: 0, parts: [])
        m.snap = Snapshot(groups: [Group(id: "x", title: "Checkout page redesign", state: .working, items: [item])])
        let v = NSHostingView(rootView: LiveWindow(live: live, model: m, itemID: item.id, session: "Checkout page redesign", detail: "Run by screenshots.cjs", hide: {}).background(Color(nsColor: .windowBackgroundColor)))
        v.appearance = NSAppearance(named: .aqua); v.frame = NSRect(x: 0, y: 0, width: 960, height: 420)
        let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false); w.contentView = v
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: r); try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    @MainActor static func picture(_ path: String) {
        _ = NSApplication.shared
        let scanner = Scanner(); scanner.watched = true; _ = scanner.scan(); Thread.sleep(forTimeInterval: 2)
        let views: [(ViewBy, SortBy, Bool)] = [(.session, .memory, false), (.session, .gpu, false), (.single, .memory, false), (.single, .gpu, true)]
        let snap = scanner.scan()
        for (n, (view, sort, dark)) in views.enumerated() {
            let m = Model(saves: false); m.recolor(snap); m.snap = snap; m.viewBy = view; m.sortBy = sort
            let v = NSHostingView(rootView: ContentView(model: m, viewers: Viewers(), forPicture: true).background(Color(nsColor: .windowBackgroundColor)))
            v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            v.frame = NSRect(x: 0, y: 0, width: 760, height: 2300)
            let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.appearance = v.appearance; w.contentView = v; v.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            guard let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "-\(n + 1).png"))
        }
    }
}
