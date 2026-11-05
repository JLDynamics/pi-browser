import AppKit
import WebKit

/// Owns page lifetimes and routes requests; each page has its own operation lane.
final class Session: NSObject, NSMenuDelegate {
    static let operations: Set<String> = ["create", "blocks"]
    private(set) var pages: [String: Ops] = [:]
    private var next = 1
    private let generation = UUID().uuidString.prefix(8)
    private let script: String

    private var statusItem: NSStatusItem?

    init(script: String) {
        self.script = script
        super.init()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: "pi-browser pages")
        item.button?.toolTip = "pi-browser — show hidden pages"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        installApplicationMenu()
    }

    func handle(_ raw: [String: Any], human: Bool = false, _ done: @escaping Done) {
        if let message = Validation.error(raw) { return done(.error(PanelError(kind: "invalid", message: message))) }
        let name = raw["op"] as! String
        if name == "ping" { return done(.ok(["pid": ProcessInfo.processInfo.processIdentifier, "version": 2])) }
        if name == "quit" {
            done(.ok())
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            return
        }
        if name == "blocks" {
            return done(.ok(["version": 2, "blocks": pages.keys.sorted().compactMap { pages[$0]?.summary }]))
        }
        if name == "create" {
            guard pages.count < 16 else { return done(.error(PanelError(kind: "busy", message: "at most 16 pages"))) }
            let id = "p\(next)-\(generation)"
            next += 1
            do {
                let shown = raw["show"] as? Bool ?? true
                let page = try make(id, profile: raw["profile"] as? String ?? "default", shown: shown)
                pages[id] = page
                var open: [String: Any] = ["op": "open", "page": id, "show": shown]
                for key in ["url", "owner", "timeout"] { open[key] = raw[key] }
                // `show` is an internal creation option, not a legacy open field.
                page.openCreated(open) { reply in
                    if reply.body["error"] != nil {
                        self.pages.removeValue(forKey: id)
                        page.shutdown()
                    }
                    done(reply)
                }
            } catch let error as PanelError { done(.error(error)) }
            catch { done(.error(PanelError(kind: "failed", message: error.localizedDescription))) }
            return
        }
        let id = raw["page"] as? String ?? "main"
        // Explicit IDs never silently resurrect. Legacy calls lazily get main.
        if pages[id] == nil && raw["page"] == nil {
            guard pages.count < 16 else { return done(.error(PanelError(kind: "busy", message: "at most 16 pages"))) }
            do { pages[id] = try make(id, profile: "default", shown: false) }
            catch let error as PanelError { return done(.error(error)) }
            catch { return done(.error(PanelError(kind: "failed", message: error.localizedDescription))) }
        }
        guard let page = pages[id] else { return done(.error(PanelError(kind: "not_found", message: "unknown page: \(id)"))) }
        if let owner = page.browser.owner, owner != raw["owner"] as? String,
           !Self.reads.contains(name) && name != "quit" && name != "ping" {
            return done(.error(PanelError(kind: "busy", message: "page is owned by another agent")))
        }
        if name == "close", raw["page"] != nil {
            pages.removeValue(forKey: id)
            page.shutdown()
            return done(.ok(["page": id, "closed": true]))
        }
        page.handle(raw, human: human, done)
    }

    private static let reads: Set<String> = ["state", "snapshot", "capture", "events", "geometry"]

    private func make(_ id: String, profile: String, shown: Bool) throws -> Ops {
        if #available(macOS 14.0, *) {} else if profile != "default" {
            throw PanelError(kind: "unsupported", message: "named profiles require macOS 14 or later")
        }
        let browser = Browser(profileID: try profileID(profile), script: script)
        let card = Card(web: browser.web, zoom: pageZoom, shown: shown,
                        preferenceKey: id == "main" ? "main" : "page-" + profile, placementIndex: pages.count)
        let ops = Ops(card: card, browser: browser, input: Input(web: browser.web, window: card.window), pageID: id, profile: profile)
        let update: () -> Void = { [weak card, weak browser] in
            if let browser { card?.update(browser) }
        }
        browser.onTitle = { _ in update() }
        browser.onControl = update
        browser.onChange = update
        card.onAction = { [weak self, weak ops] raw in if let ops { self?.performUI(raw, page: ops) } }
        card.onPages = { [weak self] in self?.pagesMenu() ?? NSMenu() }
        update()
        return ops
    }

    private func profileID(_ name: String) throws -> UUID {
        let file: URL
        if name == "default" { file = stateDir.appendingPathComponent("profile-id.txt") }
        else {
            let directory = stateDir.appendingPathComponent("profiles")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            file = directory.appendingPathComponent(name + ".txt")
        }
        if let s = try? String(contentsOf: file, encoding: .utf8), let id = UUID(uuidString: s.trimmingCharacters(in: .whitespacesAndNewlines)) { return id }
        let id = UUID()
        try id.uuidString.write(to: file, atomically: true, encoding: .utf8)
        return id
    }

    func shutdown() {
        let closing = Array(pages.values)
        pages.removeAll()
        for page in closing { page.shutdown() }
    }
}
