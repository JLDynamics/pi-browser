// Compiled with Card/Browser in an isolated AppKit process. Exercises native
// widget actions without posting OS input, opening external apps or touching
// the user's clipboard. This is not a screenshot/visual-layout test.
import AppKit
import WebKit

@main
struct WindowUITests {
    static func main() {
        _ = NSApplication.shared
        let web = WKWebView(frame: .zero)
        let card = Card(web: web, zoom: 1, shown: false)
        var calls: [[String: Any]] = []
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            guard condition else { fatalError(message) }
            count += 1
            print("ok   \(message)")
        }
        card.onAction = { raw in
            calls.append(raw)
            if raw["op"] as? String == "window", raw["action"] as? String == "toolbar" { card.setToolbar(raw["enabled"] as? Bool ?? false) }
        }
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let buttons = views(card.window.contentView!).compactMap { $0 as? NSButton }
        func click(_ label: String) {
            guard let button = buttons.first(where: { $0.accessibilityLabel() == label }) else { fatalError("missing accessible button: \(label)") }
            button.performClick(nil)
        }
        click("Expand / restore (⇧⌘F)")
        check(calls.last?["action"] as? String == "toggle", "expand button routes through the operation callback")
        click("Hide page (⌘W); session stays alive")
        check(calls.last?["op"] as? String == "hide", "header hide is not destructive close")
        click("Control state and pending requests")
        check(calls.last?["op"] as? String == "attention", "status button routes pending attention through the controller")
        click("Show address field (⌘L)")
        check(card.toolbarVisible, "title click reveals the address toolbar")
        let field = views(card.window.contentView!).compactMap { $0 as? NSTextField }.first { $0.accessibilityLabel() == "Page address" }!
        field.stringValue = "https://example.com/test"
        _ = NSApp.sendAction(field.action!, to: field.target, from: field)
        check(calls.last?["op"] as? String == "goto" && calls.last?["url"] as? String == "https://example.com/test", "address submission dispatches navigation")
        field.stringValue = "javascript:alert(1)"
        let before = calls.count
        _ = NSApp.sendAction(field.action!, to: field.target, from: field)
        check(calls.count == before, "address field rejects executable schemes")
        click("Open in default browser; logins are not transferred")
        check(calls.last?["op"] as? String == "openExternal", "external button dispatches without directly launching an app")
        func key(_ text: String, _ flags: NSEvent.ModifierFlags) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                        windowNumber: card.window.windowNumber, context: nil, characters: text,
                                        charactersIgnoringModifiers: text, isARepeat: false, keyCode: 0)!
            _ = card.window.performKeyEquivalent(with: event)
        }
        key("l", .command)
        check(calls.last?["action"] as? String == "toolbar", "Command-L routes to the address toolbar")
        key("f", [.command, .shift])
        check(calls.last?["action"] as? String == "toggle", "Shift-Command-F routes expand/restore")
        key("w", .command)
        check(calls.last?["op"] as? String == "hide", "Command-W safely hides the page")
        let menu = card.actionMenu()
        check(menu.items.contains { $0.title == "Copy URL" } && menu.items.contains { $0.title == "Open in Default Browser…" }, "overflow menu exposes URL actions")
        check(menu.items.filter { $0.title.hasPrefix("Move to ") }.count == 4, "overflow menu exposes all four corner placements")
        check(menu.items.contains { $0.title == "Close Page…" } && menu.items.contains { $0.title == "Hide Page" }, "overflow menu distinguishes close and hide")
        check(Card.externalURL("https://example.com") != nil && Card.externalURL("file:///tmp/test") == nil && Card.externalURL("javascript:alert(1)") == nil,
              "external URL policy is HTTP/HTTPS only")
        card.window.close()
        print("\(count) native toolbar checks passed")
    }
}

let stateDir: URL = {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pibrowse-widget-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}()
