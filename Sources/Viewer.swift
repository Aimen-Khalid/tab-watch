import SwiftUI
import AppKit

/// A page inside a background browser, as that browser lists it.
struct WatchedPage: Identifiable, Equatable {
    let id: String, title: String, url: String, socket: URL
}

enum Watch {
    /// The port a background browser listens on, written by Chrome in its own throwaway profile.
    static func port(profile: String) -> Int? {
        guard let s = try? String(contentsOfFile: profile + "/DevToolsActivePort", encoding: .utf8) else { return nil }
        return s.split(separator: "\n").first.flatMap { Int($0) }
    }
    static func parse(_ data: Data, port: Int) -> [WatchedPage] {
        let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        return list.compactMap { d in
            guard d["type"] as? String == "page", let id = d["id"] as? String, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
                  let socket = URL(string: "ws://127.0.0.1:\(port)/devtools/page/\(id)") else { return nil }
            return WatchedPage(id: id, title: d["title"] as? String ?? "", url: d["url"] as? String ?? "", socket: socket)
        }
    }
    static func request(_ port: Int) -> URLRequest { URLRequest(url: URL(string: "http://127.0.0.1:\(port)/json/list")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2) }
    static func pages(_ port: Int) async -> [WatchedPage]? {
        guard let (d, _) = try? await URLSession.shared.data(for: request(port)) else { return nil }
        return parse(d, port: port)
    }
    /// For the scanner, which runs on its own queue.
    static func pagesNow(_ port: Int) -> [WatchedPage] {
        let done = DispatchSemaphore(value: 0); var out: [WatchedPage] = []
        var r = request(port); r.timeoutInterval = 0.4
        URLSession.shared.dataTask(with: r) { d, _, _ in if let d { out = parse(d, port: port) }; done.signal() }.resume()
        return done.wait(timeout: .now() + 0.5) == .success ? out : []
    }
}

/// Receives a live picture of one browser. It only ever asks for pictures: it sends no clicks, keys or scripts.
@MainActor final class LiveView: ObservableObject {
    @Published var image: NSImage?
    @Published var pages: [WatchedPage] = []
    @Published var chosen: String?          // set when the person picks a page; otherwise the newest is followed
    @Published var ended = false
    private(set) var frames = 0
    private(set) var changed = Date()       // a picture only comes when something on the page moves
    private var current: WatchedPage?
    private var socket: URLSessionWebSocketTask?
    private var loop: Task<Void, Never>?
    let port: Int
    init(port: Int) { self.port = port }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                guard let self else { return }
                if let list = await Watch.pages(self.port) {
                    misses = 0
                    if self.pages != list { self.pages = list }
                    if let c = self.chosen, !list.contains(where: { $0.id == c }) { self.chosen = nil }
                    let want = list.first { $0.id == self.chosen } ?? list.first
                    if want?.id != self.current?.id || self.socket == nil { self.watch(want) }
                } else {
                    misses += 1
                    if misses >= 2 { self.ended = true; self.stop(); return }
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }

    func stop() { loop?.cancel(); loop = nil; socket?.cancel(with: .goingAway, reason: nil); socket = nil; current = nil }

    private func watch(_ page: WatchedPage?) {
        socket?.cancel(with: .goingAway, reason: nil); socket = nil; current = page
        guard let page else { return }
        let s = URLSession.shared.webSocketTask(with: page.socket)
        s.maximumMessageSize = 32 << 20
        socket = s; s.resume()
        send(s, 1, "Page.startScreencast", ["format": "jpeg", "quality": 60, "maxWidth": 1280, "maxHeight": 960, "everyNthFrame": 1])
        receive(s)
    }

    private func send(_ s: URLSessionWebSocketTask, _ id: Int, _ method: String, _ params: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": params]) else { return }
        s.send(.string(String(decoding: d, as: UTF8.self))) { _ in }
    }

    private func receive(_ s: URLSessionWebSocketTask) {
        s.receive { [weak self] result in
            Task { @MainActor in
                guard let self, self.socket === s else { return }
                guard case .success(let m) = result else { self.socket = nil; return }      // the page went away; the loop finds the next
                if case .string(let t) = m, let o = (try? JSONSerialization.jsonObject(with: Data(t.utf8))) as? [String: Any],
                   o["method"] as? String == "Page.screencastFrame", let p = o["params"] as? [String: Any], let id = p["sessionId"] as? Int {
                    if let b = p["data"] as? String, let d = Data(base64Encoded: b), let i = NSImage(data: d) { self.image = i; self.frames += 1; self.changed = Date() }
                    // The browser waits for this answer before the next picture, which keeps it to a handful a second.
                    Task { try? await Task.sleep(nanoseconds: 400_000_000); self.send(s, 2, "Page.screencastFrameAck", ["sessionId": id]) }
                }
                self.receive(s)
            }
        }
    }
}

struct LiveWindow: View {
    @ObservedObject var live: LiveView
    @ObservedObject var model: Model
    let itemID: String
    let session: String
    let detail: String
    let hide: () -> Void

    /// What the person needs to know before closing: is anything still going on here?
    private func status(_ now: Date) -> (text: String, color: Color) {
        if live.ended { return ("Finished. This browser has closed.", .secondary) }
        let group = model.snap?.groups.first { $0.items.contains { $0.id == itemID } }
        let still = now.timeIntervalSince(live.changed)
        let picture = still < 5 ? "the picture is changing" : "nothing has moved for \(still < 60 ? "\(Int(still)) s" : Scanner.span(still))"
        switch group?.state {
        case .working: return ("\(session) is working, and \(picture).", .green)
        case .idle, .asleep: return ("\(session) is idle, and \(picture).", .secondary)
        default: return ("Live, and \(picture).", .secondary)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if live.pages.count > 1 {
                    Picker("Page", selection: Binding(get: { live.chosen ?? live.pages.first?.id ?? "" }, set: { live.chosen = $0 })) {
                        ForEach(live.pages) { p in Text(Scanner.label(p)).tag(p.id) }
                    }.labelsHidden().frame(maxWidth: 360)
                } else { Text(live.pages.first.map(Scanner.label) ?? "No page open").lineLimit(1).truncationMode(.middle) }
                Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Hide", action: hide).keyboardShortcut(.cancelAction).help("Closes this window only. The browser and the session carry on.")
            }.padding([.horizontal, .top], 10)
            TimelineView(.periodic(from: .now, by: 1)) { t in
                let s = status(t.date)
                HStack(spacing: 6) {
                    Circle().fill(s.color).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text(s.text)
                    Spacer()
                    Text("View only. Hiding this window never affects the work.").foregroundStyle(.secondary)
                }.font(.callout).lineLimit(1)
            }.padding(10)
            Divider()
            ZStack {
                Color.black
                if let i = live.image { Image(nsImage: i).resizable().scaledToFit() }
                else if !live.ended { ProgressView("Waiting for a picture").tint(.white).foregroundStyle(.white) }
                if live.ended {
                    Text("This browser has closed. This is the last picture.").padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.regularMaterial)).frame(maxHeight: .infinity, alignment: .bottom).padding(16)
                }
            }
        }.frame(minWidth: 520, minHeight: 360)
    }
}

/// Opens and closes the live windows, one for each browser.
@MainActor final class Viewers: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var open: Set<String> = []
    private var windows: [String: (window: NSWindow, live: LiveView)] = [:]

    weak var model: Model?

    func toggle(_ i: Item, session: String) { if let w = windows[i.id] { w.window.close() } else { show(i, session: session) } }

    private func show(_ i: Item, session: String) {
        guard let port = i.watch, let model else { return }
        let live = LiveView(port: port)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "\(session): \(i.title)"; w.isReleasedWhenClosed = false; w.delegate = self
        w.contentViewController = NSHostingController(rootView: LiveWindow(live: live, model: model, itemID: i.id, session: session, detail: i.script, hide: { [weak w] in w?.close() }))
        w.setContentSize(NSSize(width: 960, height: 640)); w.center()
        windows[i.id] = (w, live); open.insert(i.id); model.watching = true
        live.start(); w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) {
        guard let w = n.object as? NSWindow, let id = windows.first(where: { $0.value.window === w })?.key else { return }
        windows[id]?.live.stop(); windows[id] = nil; open.remove(id); model?.watching = !open.isEmpty
    }
}
