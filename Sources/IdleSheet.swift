import SwiftUI

/// Shown before everything idle is turned off: what it is, whose it is, and what it frees.
struct IdleSheet: View {
    struct Part: Identifiable { let group: Group; let items: [Item]; var id: String { group.id } }
    let parts: [Part]
    var color: (Group) -> Color = { _ in .gray }
    let turnOff: ([Item]) -> Void, cancel: () -> Void
    var forPicture = false

    static func parts(_ s: Snapshot, pins: Set<String>) -> [Part] {
        s.groups.compactMap { g in let i = g.items.filter { Policy.closable($0, g, pins: pins) }.sorted { $0.memory > $1.memory }; return i.isEmpty ? nil : Part(group: g, items: i) }
            .sorted { $0.items.reduce(0) { $0 + $1.memory } > $1.items.reduce(0) { $0 + $1.memory } }
    }
    private var all: [Item] { parts.flatMap(\.items) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Turn off \(all.count == 1 ? "1 idle thing" : "\(all.count) idle things")?").font(.title3.weight(.semibold))
                Text("From \(parts.count == 1 ? "1 session" : "\(parts.count) sessions"). Frees about \(size(all.reduce(0) { $0 + $1.memory })).").foregroundStyle(.secondary)
            }.padding(20)
            Divider()
            if forPicture { list } else { ScrollView { list }.frame(maxHeight: 380) }
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                Text("Only these are turned off. The sessions and their conversations stay. Working sessions, and anything you keep or that is being used, are left alone.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack { Spacer(); Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction); Button("Turn off \(all.count == 1 ? "it" : "all \(all.count)")") { turnOff(all) }.keyboardShortcut(.defaultAction) }
            }.padding(20)
        }.frame(width: 540)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(parts) { p in
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 8) {
                        Circle().fill(color(p.group)).frame(width: 9, height: 9).accessibilityHidden(true)
                        Text(p.group.title).font(.headline).lineLimit(1)
                        if let t = p.group.tool { Text(t.rawValue).font(.caption.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill((t == .codex ? Color.chartCodex : .chartClaude).opacity(0.18))).fixedSize() }
                        Text(p.group.state == .asleep ? "Not running" : "Idle\(p.group.idleSince.map { " for \(Scanner.span(max(60, Date().timeIntervalSince($0))))" } ?? "")").font(.callout).foregroundStyle(.secondary).fixedSize()
                        Spacer(minLength: 0)
                    }
                    ForEach(p.items) { i in
                        HStack(spacing: 10) {
                            Image(systemName: i.kind == .tab ? "macwindow" : i.kind == .chrome ? "eye.slash" : "server.rack").frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(i.title).lineLimit(1).truncationMode(.middle)
                                Text([i.kind == .tab ? "Browser tab" : i.kind == .chrome ? "Hidden browser" : "Server", i.detail.isEmpty ? nil : i.detail, "started \(Scanner.ago(i.start))"].compactMap { $0 }.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 8)
                            Text(size(i.memory)).monospacedDigit().fixedSize()
                        }
                    }
                    if p.items.contains(where: { $0.kind == .server }) { Text("Links to a server stop working until it is started again.").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
    }
}
