import SwiftUI

/// Room on a disk, counted the way the Finder does: a GB is a thousand million bytes, and what macOS gives up when it is needed is free.
func diskSize(_ b: UInt64) -> String {
    let v = Double(b)
    return v >= 1e12 ? String(format: "%.2f TB", v / 1e12) : v >= 1e11 ? String(format: "%.0f GB", v / 1e9) : v >= 1e9 ? String(format: "%.1f GB", v / 1e9) : "\(Int((v / 1e6).rounded())) MB"
}

struct Disk: Identifiable, Equatable {
    let id: String, name: String
    let total: UInt64, free: UInt64
    var trees: UInt64 = 0, count = 0, whole = true        // whole: all of them have been measured
    var other: UInt64 { total - min(total, free + trees) }

    /// The disk a folder is on.
    static func of(_ path: String) -> Disk? {
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let v = try? URL(fileURLWithPath: path).resourceValues(forKeys: keys), let total = v.volumeTotalCapacity, total > 0 else { return nil }
        // Some disks, such as a USB stick or a server, only tell the plain figure.
        let soft = v.volumeAvailableCapacityForImportantUsage ?? 0, free = soft > 0 ? soft : Int64(v.volumeAvailableCapacity ?? 0)
        return Disk(id: v.volume?.path ?? "/", name: v.volumeName ?? "Disk", total: UInt64(total), free: min(UInt64(total), UInt64(max(0, free))))
    }
    /// One for each disk that holds a chosen folder or a worktree, with the worktrees on it.
    static func all(folders: [String], trees: [Tree]) -> [Disk] {
        var out: [Disk] = [], place: [String: String] = [:]
        for p in folders + trees.map(\.id) { if let d = of(p) { place[p] = d.id; if !out.contains(where: { $0.id == d.id }) { out.append(d) } } }
        for t in trees { if let i = out.firstIndex(where: { $0.id == place[t.id] }) { out[i].count += 1; if let b = t.bytes { out[i].trees += b } else { out[i].whole = false } } }
        return out
    }
}

struct DiskBar: View {
    let disk: Disk, named: Bool
    private var tight: Bool { Double(disk.free) < Double(disk.total) * 0.1 }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(diskSize(disk.free)).font(.title2.weight(.semibold)).monospacedDigit()
                Text("free of \(diskSize(disk.total))\(named ? " on \(disk.name)" : "")").foregroundStyle(.secondary)
            }
            GeometryReader { g in
                let w = { (b: UInt64) in g.size.width * Double(b) / Double(max(disk.total, 1)) }
                HStack(spacing: 2) {
                    if disk.trees > 0 { Rectangle().fill(Color.chartRest).frame(width: max(3, w(disk.trees) - 2)) }
                    if disk.other > 0 { Rectangle().fill(Color.chartGray).frame(width: max(2, w(disk.other) - 2)) }
                    Rectangle().fill(Color.secondary.opacity(0.15))
                }
            }.frame(height: 12).clipShape(RoundedRectangle(cornerRadius: 4)).accessibilityHidden(true)
            HStack(spacing: 18) {
                part(disk.count == 1 ? "1 worktree" : "\(disk.count) worktrees", disk.trees == 0 && !disk.whole ? "Measuring" : diskSize(disk.trees) + (disk.whole ? "" : " so far"), .chartRest)
                part("Everything else", diskSize(disk.other), .chartGray)
                part("Free", diskSize(disk.free), .secondary.opacity(0.3))
            }.font(.callout)
            if tight { Label("This disk is nearly full.", systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange) }
        }.help("Free includes what macOS gives up by itself when room is needed. Deleted worktrees take room until the Trash is emptied.").accessibilityElement(children: .combine)
    }
    private func part(_ label: String, _ value: String, _ c: Color) -> some View {
        HStack(spacing: 6) { Circle().fill(c).frame(width: 8, height: 8); Text(label).foregroundStyle(.secondary); Text(value).fontWeight(.medium).monospacedDigit() }.fixedSize()
    }
}
