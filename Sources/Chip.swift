import SwiftUI
import AppKit

/// Gives every session a colour of its own and keeps it, so the same session is recognised at a glance each time.
enum SessionColor {
    static let all: [Color] = [
        // Checked together for colour-blind readers, in this order, on light and dark.
        Color(light: 0x257de0, dark: 0x338ced), Color(light: 0xf47230, dark: 0xe76624), Color(light: 0x00b894, dark: 0x00a888), Color(light: 0xf2a600, dark: 0xd28e05),
        Color(light: 0xee7fac, dark: 0xe24d8b), Color(light: 0x008a17, dark: 0x0aac23), Color(light: 0x6a4ce2, dark: 0x9887ef), Color(light: 0xec4647, dark: 0xeb6263)]

    /// Colours for the sessions on screen. A session keeps the one it had; a new one takes the first that nobody on screen has.
    static func assign(_ ids: [String], keeping old: [String: Int]) -> [String: Int] {
        var out = old.filter { ids.contains($0.key) }
        for id in ids.sorted() where out[id] == nil {
            let used = Set(out.values)
            out[id] = all.indices.first { !used.contains($0) } ?? out.count % all.count
        }
        return out
    }
}

extension Group {
    /// Opens this session in its own app.
    var link: URL? { id.hasPrefix("local_") ? URL(string: "claude://claude.ai/epitaxy/\(id)") : CodexRecords.link(id) }
}

struct SessionChip: View {
    let group: Group
    let color: Color
    var body: some View {
        Button { if let u = group.link { NSWorkspace.shared.open(u) } } label: {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                if group.tool == .codex { Text("Codex").opacity(0.65) }
                Text(group.title).lineLimit(1).truncationMode(.tail)
            }
            .font(.caption.weight(.medium)).padding(.horizontal, 7).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.18)))
        }
        .buttonStyle(.plain).disabled(group.link == nil).frame(maxWidth: 230, alignment: .leading).fixedSize(horizontal: true, vertical: false)
        .help(group.link != nil ? "\(group.title), \(group.state.rawValue.lowercased()). Click to open it in \((group.tool ?? .claude).rawValue).\(group.places.first.map { " Branch: \($0.name)\($0.isWorktree ? ", worktree \($0.shortRoot)" : "").\($0.progress.isEmpty ? "" : " " + $0.progress.joined(separator: ", ") + ".")" } ?? "")" : group.title)
        .accessibilityLabel("Session \(group.title), \(group.state.rawValue)")
    }
}
