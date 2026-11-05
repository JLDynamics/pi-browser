import AppKit

extension Ops {
    func windowAction(_ op: Op, _ done: @escaping Done) {
        switch op.string("action") {
        case "expand": card.setExpanded(true)
        case "restore": card.setExpanded(false)
        case "toggle": card.setExpanded(!card.expanded)
        case "place":
            guard let corner = op.string("corner") else { return done(.error(PanelError(kind: "invalid", message: "place requires corner"))) }
            card.place(corner)
        case "float", "toolbar":
            guard let enabled = op.raw["enabled"] as? Bool else { return done(.error(PanelError(kind: "invalid", message: "float/toolbar requires enabled"))) }
            if op.string("action") == "float" { card.setFloating(enabled) } else { card.setToolbar(enabled) }
        case "dismissError": card.dismissNavigationError()
        default: return done(.error(PanelError(kind: "invalid", message: "unknown window action")))
        }
        browser.note("window", ["action": op.string("action") ?? ""])
        done(.ok(card.geometry))
    }

    func openExternal(_ op: Op, _ done: @escaping Done) {
        guard let url = Card.externalURL(browser.url) else {
            return done(.error(PanelError(kind: "invalid", message: "only HTTP/HTTPS pages can open externally")))
        }
        if op.raw["preview"] as? Bool == true { return done(.ok(["url": url.absoluteString, "preview": true])) }
        guard NSWorkspace.shared.open(url) else {
            return done(.error(PanelError(kind: "failed", message: "no default browser could open this URL")))
        }
        done(.ok(["url": url.absoluteString, "opened": true]))
    }

    func copyURL(_ op: Op, _ done: @escaping Done) {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(browser.url, forType: .string) else {
            return done(.error(PanelError(kind: "failed", message: "clipboard write failed")))
        }
        done(.ok(["copied": true]))
    }
}
