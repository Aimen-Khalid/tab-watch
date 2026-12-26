import SwiftUI
import Charts
import AppKit
import UniformTypeIdentifiers

extension Color {
    init(light: UInt32, dark: UInt32) {
        func c(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? c(dark) : c(light) })
    }
    static let chartCodex = SessionColor.all[3]
    static let chartClaude = SessionColor.all[0], chartSecurity = SessionColor.all[1], chartRest = SessionColor.all[2]
    static let chartGray = Color(light: 0x9a9a9a, dark: 0x7d7d7d)
}

enum Span: String, CaseIterable { case hour = "Last hour", today = "Today", three = "3 days", week = "7 days", all = "30 days"
    func start(_ now: Date) -> Date {
        switch self { case .hour: now.addingTimeInterval(-3600); case .today: Calendar.current.startOfDay(for: now); case .three: now.addingTimeInterval(-3 * 86400); case .week: now.addingTimeInterval(-7 * 86400); case .all: now.addingTimeInterval(-30 * 86400) }
    }
}

struct Series: Identifiable { let id: String; let name: String; let color: Color; let value: (Minute) -> Double }

/// Stacked bars over time. Time without a recording stays empty. Pointing at a bar shows its figures in the legend.
struct StackChart: View {
    let buckets: [Bucket], series: [Series], from: Date, to: Date, unit: (Double) -> String
    var top: Double? = nil
    @State private var at: Date?

    private struct Piece: Identifiable { let id: String; let start: Date, end: Date; let low: Double, high: Double; let color: Color }
    private var pieces: [Piece] {
        buckets.flatMap { b -> [Piece] in
            var y = 0.0; let inset = b.end.timeIntervalSince(b.start) * 0.08
            return series.map { s in let v = b.mean(s.value); defer { y += v }
                return Piece(id: "\(b.start.timeIntervalSince1970)\(s.id)", start: b.start.addingTimeInterval(inset), end: b.end.addingTimeInterval(-inset), low: y, high: y + v, color: s.color) }
        }
    }
    private var pointed: Bucket? { at.flatMap { d in buckets.first { $0.start <= d && d < $0.end } } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Flow {
                ForEach(series) { s in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(s.color).frame(width: 10, height: 10)
                        Text(s.name).foregroundStyle(.secondary)
                        Text(unit(pointed.map { $0.mean(s.value) } ?? average(s))).monospacedDigit()
                    }
                }
                Text(pointed.map { "at \($0.start.formatted(date: .abbreviated, time: .shortened))" } ?? "average").foregroundStyle(.secondary)
            }.font(.caption)
            Chart {
                ForEach(pieces) { p in RectangleMark(xStart: .value("From", p.start), xEnd: .value("To", p.end), yStart: .value("Low", p.low), yEnd: .value("High", p.high)).foregroundStyle(p.color) }
                if let b = pointed { RuleMark(x: .value("Time", b.start.addingTimeInterval(b.end.timeIntervalSince(b.start) / 2))).foregroundStyle(Color.primary.opacity(0.35)).lineStyle(.init(lineWidth: 1)) }
            }
            .modifier(TimeAxes(from: from, to: to, unit: unit, top: top, at: $at))
        }
    }
    private func average(_ s: Series) -> Double { let m = buckets.flatMap(\.minutes); return m.isEmpty ? 0 : m.reduce(0) { $0 + s.value($1) } / Double(m.count) }
}

struct TimeAxes: ViewModifier {
    let from: Date, to: Date, unit: (Double) -> String, top: Double?
    @Binding var at: Date?
    private var days: Bool { to.timeIntervalSince(from) > 1.6 * 86400 }
    func body(content: Content) -> some View {
        Group2 { if let top { content.chartYScale(domain: 0...top) } else { content } }
            .chartXScale(domain: from...to)
            .chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                AxisGridLine(stroke: .init(lineWidth: 1)).foregroundStyle(Color(light: 0xe7e7e7, dark: 0x303030))
                AxisValueLabel { if let d = v.as(Double.self) { Text(unit(d)) } }
            } }
            .chartXAxis { AxisMarks(values: days ? .stride(by: .day, count: max(1, Int(to.timeIntervalSince(from) / 86400 / 7))) : .automatic(desiredCount: 6)) { v in
                AxisValueLabel { if let d = v.as(Date.self) { Text(d, format: days ? .dateTime.day().month(.abbreviated) : .dateTime.hour().minute()) } }
            } }
            .chartOverlay { p in GeometryReader { g in
                Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { h in
                    if case .active(let l) = h, let f = p.plotFrame { at = p.value(atX: l.x - g[f].origin.x) } else { at = nil }
                }
            } }
    }
}
/// SwiftUI's own Group, which this app's session type hides.
struct Group2<C: View>: View { @ViewBuilder let content: () -> C; var body: some View { content() } }

/// Wraps the legend onto another line when it does not fit.
struct Flow: Layout {
    func place(_ width: CGFloat, _ subs: Subviews) -> ([CGPoint], CGSize) {
        var out: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, wide: CGFloat = 0
        for s in subs { let z = s.sizeThatFits(.unspecified); if x > 0, x + z.width > width { x = 0; y += row + 4; row = 0 }
            out.append(.init(x: x, y: y)); x += z.width + 14; row = max(row, z.height); wide = max(wide, x - 14) }
        return (out, .init(width: wide, height: y + row))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(proposal.width ?? 800, subviews).1 }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (s, p) in zip(subviews, place(b.width, subviews).0) { s.place(at: .init(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified) }
    }
}

struct SecurityChart: View {
    let figures: Figures, from: Date, to: Date
    @State private var at: Date?
    private var points: [(id: Int, run: Int, time: Date, value: Double)] {
        var run = 0, last: Date?
        return figures.buckets.enumerated().map { i, b in
            if let last, b.start.timeIntervalSince(last) > 1 { run += 1 }     // a line never crosses time without a recording
            last = b.end
            return (i, run, b.start.addingTimeInterval(b.end.timeIntervalSince(b.start) / 2), b.mean(\.securityCPU))
        }
    }
    var body: some View {
        let near = at.flatMap { d in figures.buckets.first { $0.start <= d && d < $0.end } }
        VStack(alignment: .leading, spacing: 8) {
            Text(near.map { "\(percent($0.mean(\.securityCPU))) of a core at \($0.start.formatted(date: .abbreviated, time: .shortened)), while Claude used \(percent($0.mean(\.claudeCPU)))" } ?? "Average \(percent(figures.securityAverage)) of a core (dashed line)").font(.caption).foregroundStyle(.secondary)
            Chart {
                ForEach(points, id: \.id) { p in
                    AreaMark(x: .value("Time", p.time), y: .value("CPU", p.value), series: .value("Run", p.run)).foregroundStyle(Color.chartSecurity.opacity(0.1))
                    LineMark(x: .value("Time", p.time), y: .value("CPU", p.value), series: .value("Run", p.run)).foregroundStyle(Color.chartSecurity).lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                RuleMark(y: .value("Average", figures.securityAverage)).foregroundStyle(Color(light: 0x666666, dark: 0x9c9c9c)).lineStyle(.init(lineWidth: 1.5, dash: [6, 4]))
                if let b = near { RuleMark(x: .value("Time", b.start.addingTimeInterval(b.end.timeIntervalSince(b.start) / 2))).foregroundStyle(Color.primary.opacity(0.35)).lineStyle(.init(lineWidth: 1)) }
            }
            .modifier(TimeAxes(from: from, to: to, unit: percent, top: nil, at: $at))
        }
    }
}

func percent(_ v: Double) -> String { v > 0 && v < 1 ? "<1%" : "\(Int(v.rounded()))%" }
func megabytes(_ v: Double) -> String { v >= 1000 ? String(format: "%.1f GB", v / 1024) : "\(Int(v.rounded())) MB" }
func gigabytes(_ v: Double) -> String { v == 0 ? "0" : v < 1 ? "\(Int((v * 1024).rounded())) MB" : v == v.rounded() ? "\(Int(v)) GB" : String(format: "%.1f GB", v) }
func hours(_ v: Double) -> String { v < 1 ? "\(Int((v * 60).rounded())) min" : String(format: "%.1f h", v) }

struct Tile: View { let label: String, value: String, note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) { Text(label).font(.callout).foregroundStyle(.secondary); Text(value).font(.title2.weight(.semibold)); Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// What Codex, Claude, security software and everything else did with the processor. The report and the window share it.
struct CPUParts { static func series(_ cores: Double, codex: Bool) -> [Series] { (codex ? [Series(id: "codex", name: "Codex", color: .chartCodex) { $0.codexCPU / cores }] : []) + [
    Series(id: "claude", name: "Claude", color: .chartClaude) { $0.claudeCPU / cores },
    Series(id: "security", name: "Security software", color: .chartSecurity) { $0.securityCPU / cores },
    Series(id: "rest", name: "macOS and other apps", color: .chartRest) { $0.restCPU / cores }] } }

struct SecurityTiles: View { let f: Figures
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Tile(label: "Average", value: percent(f.securityAverage), note: "of one core")
            Tile(label: "Busiest minute", value: percent(f.securityPeak?.securityCPU ?? 0), note: f.securityPeak.map { "of one core, \($0.date.formatted(date: .abbreviated, time: .shortened))" } ?? "")
            Tile(label: "Total work", value: hours(f.securityHours), note: "of one core kept fully busy")
            Tile(label: "Share of all CPU work", value: percent(f.securityShare), note: "of everything this Mac did")
        }
    }
    static func link(_ f: Figures) -> String {
        guard let q = f.quietAndBusy else { return "There isn't enough recorded yet to compare Security software while Claude is quiet and busy." }
        let a = "Security software used \(percent(q.quiet)) of a core while Claude was quiet and \(percent(q.busy)) while Claude was busy. "
        return a + (q.busy > q.quiet * 1.3 + 3 ? "It works harder when Claude does." : q.quiet > q.busy * 1.3 + 3 ? "It works harder when Claude is quiet, so Claude does not explain its load." : "It is about the same either way, so Claude does not explain its load.")
    }
}

struct HistoryView: View {
    let store: HistoryStore
    var colors: [String: Int] = [:]
    @State var span = Span.today
    @State var minutes: [Minute]?
    @State var now = Date()
    @State private var loaded = Date.distantPast
    @State private var by = ViewBy.session
    @State private var sort = SortBy.cpu
    var forPicture = false
    var active: () -> Bool = { true }        // nothing is read while the window is closed

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $span) { ForEach(Span.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button("Save report for IT") { Report.save(minutes ?? [], from: from, to: now) }.disabled((minutes ?? []).isEmpty).help("A PDF about security software and CPU use. It leaves out the names of your sessions and projects.")
                Button("Save data") { Report.saveCSV(minutes ?? [], from: from, to: now) }.disabled((minutes ?? []).isEmpty).help("Minute by minute, for a spreadsheet. It leaves out the names of your sessions and projects.")
            }.padding(14)
            Divider()
            if let m = minutes {
                if m.isEmpty { VStack(spacing: 6) { Text("Nothing recorded in this time yet").font(.headline); Text("Tabs & Trees records once a minute while it is open, also with its window closed.").foregroundStyle(.secondary) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
                else if forPicture { content(m) } else { ScrollView { content(m) } }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .task(id: span) {
            if forPicture { return }
            loaded = .distantPast
            while !Task.isCancelled {
                if active(), Date().timeIntervalSince(loaded) >= 60 { now = Date(); minutes = await store.load(since: span.start(now)); loaded = now }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// Starts where the recordings do, so a new recording is not a thin strip at the edge.
    private var from: Date { let s = span.start(now); guard let f = minutes?.first?.date else { return s }; return max(s, min(f.addingTimeInterval(-60), now.addingTimeInterval(-600))) }

    private func content(_ m: [Minute]) -> some View {
        let f = Figures(m, from: from, to: now), cores = Double(m.last?.cores ?? 8), top = f.topSessions(6)
        let shades = SessionColor.assign(top.map(\.id), keeping: colors)
        let known = Set(top.map(\.id))
        let memory = top.map { s in Series(id: s.id, name: s.title, color: SessionColor.all[(shades[s.id] ?? 0) % SessionColor.all.count]) { m in m.sessions.filter { $0.id == s.id }.reduce(0) { $0 + $1.own.m + $1.items.reduce(0) { $0 + $1.m } } / 1024 } }
            + [Series(id: "rest", name: f.hasCodex ? "Claude app, Codex app, tab graphics and other sessions" : "Claude app, tab graphics and other sessions", color: .chartGray) { m in (m.app.m + m.graphics.m + (m.codex?.m ?? 0) + m.sessions.filter { !known.contains($0.id) }.reduce(0) { $0 + $1.own.m + $1.items.reduce(0) { $0 + $1.m } }) / 1024 }]
        return VStack(alignment: .leading, spacing: 26) {
            section("CPU, whole Mac", "Who kept the processor busy. 100% is every core fully used.") { StackChart(buckets: f.buckets, series: CPUParts.series(cores, codex: f.hasCodex), from: from, to: now, unit: percent).frame(height: 230) }
            if m.contains(where: { $0.gpu != nil }) {
                let drawn = f.buckets.compactMap { b -> Bucket? in let k = b.minutes.filter { $0.gpu != nil }; return k.isEmpty ? nil : Bucket(start: b.start, end: b.end, minutes: k) }
                section("GPU, graphics chip", "3D scenes and video keep this busy, and it warms the Mac like the CPU does.") {
                    StackChart(buckets: drawn, series: (f.hasCodex ? [Series(id: "codex", name: "Codex", color: .chartCodex) { $0.codexGPU ?? 0 }] : []) + [Series(id: "claude", name: "Claude", color: .chartClaude) { $0.claudeGPU ?? 0 }, Series(id: "rest", name: "macOS and other apps", color: .chartRest) { max(0, ($0.gpu ?? 0) - ($0.claudeGPU ?? 0) - ($0.codexGPU ?? 0)) }], from: from, to: now, unit: percent).frame(height: 190)
                }
                let blown = f.buckets.compactMap { b -> Bucket? in let k = b.minutes.filter { $0.fan != nil }; return k.isEmpty ? nil : Bucket(start: b.start, end: b.end, minutes: k) }
                if !blown.isEmpty { section("Fan speed", "Turns a minute. It follows the CPU and GPU, some minutes behind.") { StackChart(buckets: blown, series: [Series(id: "fan", name: "Fan", color: .chartGray) { $0.fan ?? 0 }], from: from, to: now, unit: { "\(Int($0.rounded()))" }).frame(height: 150) } }
            }
            section("What macOS and other apps were doing", "The green part above, by name. Each figure is a share of one core, so \(Int(cores * 100))% would be the whole Mac.") { rest(f) }
            if f.securityHours > 0 { section("Security and management software", SecurityTiles.link(f)) { VStack(alignment: .leading, spacing: 14) { SecurityTiles(f: f); SecurityChart(figures: f, from: from, to: now).frame(height: 190) } } }
            section("Memory by session", "What each session held, with its tabs, browsers and servers.") { StackChart(buckets: f.buckets, series: memory, from: from, to: now, unit: gigabytes).frame(height: 250) }
            section("Details", "Averages are for the time each one was open. CPU is a share of one core.") { table(f) }
        }.padding(18)
    }

    private func section<C: View>(_ title: String, _ note: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) { VStack(alignment: .leading, spacing: 2) { Text(title).font(.headline); Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }; c() }
    }

    private func rest(_ f: Figures) -> some View {
        let list = f.restTable, shown = list.prefix(14), most = max(shown.first?.average ?? 1, 1)
        return Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow { Text("Name"); Text("Average CPU").gridCellColumns(2); Text("Highest minute").gridColumnAlignment(.trailing) }.font(.caption).foregroundStyle(.secondary)
            ForEach(shown, id: \.name) { p in
                GridRow {
                    Text(p.name).lineLimit(1)
                    GeometryReader { g in RoundedRectangle(cornerRadius: 3).fill(Color.chartRest).frame(width: max(2, g.size.width * p.average / most)) }.frame(height: 12).accessibilityHidden(true)
                    Text(percent(p.average)).monospacedDigit().gridColumnAlignment(.trailing)
                    Text(percent(p.peak)).monospacedDigit().foregroundStyle(.secondary)
                }.font(.callout)
            }
            if list.count > shown.count { GridRow { Text("\(list.count - shown.count) more, \(percent(list.dropFirst(shown.count).reduce(0) { $0 + $1.average })) together").foregroundStyle(.secondary).gridCellColumns(4) }.font(.callout) }
        }
    }

    private func table(_ f: Figures) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Picker("Show", selection: $by) { ForEach(ViewBy.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).fixedSize()
                Picker("Highest first", selection: $sort) { ForEach([SortBy.memory, .cpu], id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).fixedSize()
            }
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 7) {
                GridRow { Text("Name").gridColumnAlignment(.leading); Text("Open for"); Text("CPU work"); Text("Average CPU"); Text("Highest CPU"); Text("Average memory"); Text("Highest memory") }.font(.caption).foregroundStyle(.secondary)
                Divider()
                ForEach(f.table(by: by, sort: sort).prefix(30)) { l in
                    GridRow {
                        VStack(alignment: .leading, spacing: 1) { Text(l.name).lineLimit(1).truncationMode(.middle); if let s = l.session { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) } }.frame(maxWidth: .infinity, alignment: .leading)
                        Text(hours(Double(l.minutes) / 60)); Text(hours(l.coreHours)); Text(percent(l.averageCPU)); Text(percent(l.peakCPU)); Text(megabytes(l.averageMemory)); Text(megabytes(l.peakMemory))
                    }.monospacedDigit().font(.callout)
                }
            }
        }
    }
}

/// One page for whoever manages the Mac: what Security software used and when. It names no session, project or person.
struct ReportPage: View {
    let minutes: [Minute], from: Date, to: Date
    var body: some View {
        let f = Figures(minutes, from: from, to: to), cores = Double(minutes.last?.cores ?? 8)
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Security and management software's use of the processor").font(.title.weight(.semibold))
                Text("\(minutes.first.map { $0.date.formatted(date: .abbreviated, time: .shortened) } ?? "") to \(minutes.last.map { $0.date.formatted(date: .abbreviated, time: .shortened) } ?? ""). \(hours(Double(minutes.count) / 60)) recorded, once a minute. \(Int(cores)) cores, macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion).\(ProcessInfo.processInfo.operatingSystemVersion.minorVersion).").foregroundStyle(.secondary)
            }
            SecurityTiles(f: f)
            Text("Security software used half a core or more for \(hours(Double(f.securityBusyMinutes) / 60)) of this time. \(SecurityTiles.link(f))").fixedSize(horizontal: false, vertical: true)
            Text("Security and management software, share of one core").font(.headline)
            SecurityChart(figures: f, from: from, to: to).frame(height: 170)
            Text("Everything on this Mac, share of all cores").font(.headline)
            StackChart(buckets: f.buckets, series: CPUParts.series(cores, codex: f.hasCodex), from: from, to: to, unit: percent).frame(height: 190)
            Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 6) {
                GridRow { Text("Security and management software").gridColumnAlignment(.leading); Text("Average CPU"); Text("Highest minute"); Text("Total work"); Text("Average memory") }.font(.caption).foregroundStyle(.secondary)
                ForEach(f.securityParts) { p in GridRow { Text(p.name).frame(maxWidth: .infinity, alignment: .leading); Text(percent(p.averageCPU)); Text(percent(p.peakCPU)); Text(hours(p.coreHours)); Text(p.averageMemory > 0 ? megabytes(p.averageMemory) : "not recorded") }.monospacedDigit() }
            }
            Text("How it was measured: processor time of every program, read with the macOS command ps, averaged over one minute. \"Total work\" is how long one core would have been kept fully busy. Empty stretches were not recorded, for example while the Mac was asleep. \(f.hasCodex ? "Claude and Codex are the AI development tools" : "Claude is the AI development tool") used on this Mac; \"quiet\" and \"busy\" are the third of the time when it used the least and the most.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(36).frame(width: 760).background(Color.white).environment(\.colorScheme, .light)
    }
}

@MainActor enum Report {
    static func pdf(_ minutes: [Minute], from: Date, to: Date, url: URL) -> Bool {
        let r = ImageRenderer(content: ReportPage(minutes: minutes, from: from, to: to)); var done = false
        r.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let c = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            c.beginPDFPage(nil); draw(c); c.endPDFPage(); c.closePDF(); done = true
        }
        return done
    }
    private static func ask(_ name: String, _ type: UTType, _ write: (URL) -> Bool) {
        let p = NSSavePanel(); p.nameFieldStringValue = name; p.allowedContentTypes = [type]
        guard p.runModal() == .OK, let u = p.url else { return }
        if write(u) { NSWorkspace.shared.activateFileViewerSelecting([u]) } else { let a = NSAlert(); a.messageText = "The file could not be saved"; a.informativeText = "Choose another folder and try again."; a.runModal() }
    }
    private static func stamp(_ d: Date) -> String { d.formatted(.iso8601.year().month().day()) }
    static func save(_ m: [Minute], from: Date, to: Date) { ask("Security software CPU report \(stamp(to)).pdf", .pdf) { pdf(m, from: from, to: to, url: $0) } }
    static func saveCSV(_ m: [Minute], from: Date, to: Date) { ask("Mac CPU data \(stamp(to)).csv", .commaSeparatedText) { (try? Figures(m, from: from, to: to).csv.write(to: $0, atomically: true, encoding: .utf8)) != nil } }
}
