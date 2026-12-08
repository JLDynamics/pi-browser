import AppKit
import WebKit

final class PanelWindow: NSPanel {
    var shortcut: ((NSEvent) -> Bool)?
    /// Set while agent input runs: a synthetic click must not take the user's keyboard.
    var agentInput = false
    override var canBecomeKey: Bool { !agentInput }
    override var canBecomeMain: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if shortcut?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

/// A click edits the address; a drag moves the card like a normal title bar.
final class HeaderTitleButton: NSButton {
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let start = event.locationInWindow
        highlight(true)
        defer { highlight(false) }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseDragged,
               hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 3 {
                highlight(false)
                window.performDrag(with: event)
                return
            }
            if next.type == .leftMouseUp {
                if bounds.contains(convert(next.locationInWindow, from: nil)) { _ = sendAction(action, to: target) }
                return
            }
        }
    }
}

/// Window presentation only. User actions route back through Session/Ops.
final class Card: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    static let sizes: [String: NSSize] = ["card": NSSize(width: 560, height: 430), "medium": NSSize(width: 900, height: 700)]
    let window = PanelWindow(contentRect: .zero, styleMask: [.borderless, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
    var onAction: ([String: Any]) -> Void = { _ in }
    var onPages: () -> NSMenu = { NSMenu() }
    private let holder = NSView()
    private let header = NSView()
    private let navigation = NSView()
    private let status = NSButton()
    private let titleButton = HeaderTitleButton()
    private let expandButton = NSButton()
    private let menuButton = NSButton()
    private let hideButton = NSButton()
    private let back = NSButton()
    private let forward = NSButton()
    private let reload = NSButton()
    private let external = NSButton()
    private let address = NSTextField()
    private let progress = NSProgressIndicator()
    private let errorBar = NSView()
    private let errorLabel = NSTextField(labelWithString: "")
    private let retry = NSButton()
    private let dismiss = NSButton()
    private let web: WKWebView
    private let zoom: Double
    private let preferences: URL
    private var screenObserver: NSObjectProtocol?
    private var restoreFrame: NSRect?
    private var changingFrame = false
    private var suppressedError: String?
    private var currentURL = "about:blank"
    private var loading = false
    private var control = "human"
    private var owner: String?
    private(set) var toolbarVisible = false
    private(set) var expanded = false
    private(set) var alwaysOnTop = true
    private(set) var pageSize = NSSize(width: 1280, height: 800)
    private(set) var sizeName = "card"
    var title: String {
        get { titleButton.title }
        set { titleButton.title = newValue.isEmpty ? "pi-browser" : newValue; titleButton.toolTip = newValue }
    }

    init(web: WKWebView, zoom: Double, shown: Bool = true, preferenceKey: String = "default", placementIndex: Int = 0) {
        self.web = web
        self.zoom = zoom
        preferences = stateDir.appendingPathComponent("window-preferences").appendingPathComponent(preferenceKey + ".json")
        super.init()
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var frame = NSRect(x: screen.maxX - 572, y: screen.minY + 12, width: 560, height: 430)
        if let data = try? Data(contentsOf: preferences), let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let r = saved["frame"] as? [Double], r.count == 4, r.allSatisfy({ $0.isFinite }), r[2] >= 240, r[3] >= 160 {
                frame = NSRect(x: r[0], y: r[1], width: r[2], height: r[3])
            }
            toolbarVisible = saved["toolbar"] as? Bool ?? false
            alwaysOnTop = saved["floating"] as? Bool ?? true
        }
        frame.origin.x -= CGFloat(placementIndex % 6) * 28
        frame.origin.y += CGFloat(placementIndex % 6) * 28
        window.setFrame(clamp(frame), display: false)
        window.level = alwaysOnTop ? .floating : .normal
        window.hidesOnDeactivate = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.minSize = NSSize(width: 240, height: 160)
        window.isReleasedWhenClosed = false
        window.delegate = self
        buildViews()
        window.shortcut = { [weak self] event in self?.shortcut(event) ?? false }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in self?.screensChanged() }
        layout()
        if shown { window.orderFrontRegardless() }
    }

    deinit { if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) } }

    private func button(_ button: NSButton, _ text: String, _ label: String, _ action: Selector) {
        button.title = text
        button.bezelStyle = .inline
        button.isBordered = false
        button.font = .systemFont(ofSize: 13)
        button.contentTintColor = .labelColor
        button.target = self
        button.action = action
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }

    private func buildViews() {
        let container = NSView(frame: NSRect(origin: .zero, size: window.frame.size))
        container.wantsLayer = true
        container.layer?.cornerRadius = 12
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.separatorColor.cgColor
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        container.autoresizingMask = [.width, .height]
        window.contentView = container
        for view in [holder, header, navigation, progress, errorBar] { container.addSubview(view) }
        holder.wantsLayer = true
        holder.layer?.masksToBounds = true
        holder.layer?.backgroundColor = NSColor(white: 0.07, alpha: 1).cgColor
        web.autoresizingMask = []
        holder.addSubview(web)
        button(status, "● Human", "Control state and pending requests", #selector(attention))
        button(titleButton, "pi-browser", "Show address field (⌘L)", #selector(focusAddress))
        titleButton.alignment = .left
        titleButton.lineBreakMode = .byTruncatingTail
        titleButton.font = .systemFont(ofSize: 11.5)
        button(expandButton, "⤢", "Expand / restore (⇧⌘F)", #selector(toggleExpand))
        button(menuButton, "⋯", "Page and window actions", #selector(showMenu))
        button(hideButton, "−", "Hide page (⌘W); session stays alive", #selector(requestHide))
        for view in [status, titleButton, expandButton, menuButton, hideButton] { header.addSubview(view) }
        button(back, "‹", "Back (⌘[)", #selector(goBack))
        button(forward, "›", "Forward (⌘])", #selector(goForward))
        button(reload, "↻", "Reload / stop (⌘R)", #selector(reloadPage))
        button(external, "↗", "Open in default browser; logins are not transferred", #selector(openExternal))
        address.placeholderString = "Enter an address"
        address.font = .systemFont(ofSize: 12)
        address.delegate = self
        address.target = self
        address.action = #selector(navigateAddress)
        address.setAccessibilityLabel("Page address")
        for view in [back, forward, reload, address, external] { navigation.addSubview(view) }
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0; progress.maxValue = 1
        progress.isHidden = true
        errorBar.wantsLayer = true
        errorBar.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.18).cgColor
        errorBar.isHidden = true
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.lineBreakMode = .byTruncatingTail
        button(retry, "Retry", "Retry failed navigation", #selector(retryPage))
        button(dismiss, "×", "Dismiss error", #selector(dismissError))
        for view in [errorLabel, retry, dismiss] { errorBar.addSubview(view) }
    }

    private func layout() {
        guard let container = window.contentView else { return }
        let w = container.bounds.width, h = container.bounds.height
        header.frame = NSRect(x: 0, y: h - 34, width: w, height: 34)
        status.frame = NSRect(x: 7, y: 5, width: 88, height: 24)
        titleButton.frame = NSRect(x: 98, y: 5, width: max(0, w - 194), height: 24)
        expandButton.frame = NSRect(x: w - 88, y: 5, width: 26, height: 24)
        menuButton.frame = NSRect(x: w - 60, y: 5, width: 26, height: 24)
        hideButton.frame = NSRect(x: w - 32, y: 5, width: 26, height: 24)
        navigation.isHidden = !toolbarVisible
        navigation.frame = NSRect(x: 0, y: h - 68, width: w, height: 34)
        back.frame = NSRect(x: 6, y: 4, width: 24, height: 26)
        forward.frame = NSRect(x: 32, y: 4, width: 24, height: 26)
        reload.frame = NSRect(x: 58, y: 4, width: 26, height: 26)
        address.frame = NSRect(x: 90, y: 5, width: max(80, w - 128), height: 24)
        external.frame = NSRect(x: w - 32, y: 4, width: 26, height: 26)
        let top = h - 34 - (toolbarVisible ? 34 : 0)
        progress.frame = NSRect(x: 0, y: top - 2, width: w, height: 2)
        errorBar.frame = NSRect(x: 0, y: top - 30, width: w, height: 30)
        errorLabel.frame = NSRect(x: 10, y: 7, width: max(0, w - 94), height: 17)
        retry.frame = NSRect(x: w - 78, y: 3, width: 48, height: 24)
        dismiss.frame = NSRect(x: w - 28, y: 3, width: 22, height: 24)
        holder.frame = NSRect(x: 0, y: 0, width: w, height: max(1, top - (errorBar.isHidden ? 0 : 30)))
        fit()
    }

    private func fit() {
        let avail = holder.bounds
        var scale = max(0.02, min(1, avail.width / pageSize.width, avail.height / pageSize.height))
        // WebKit rounds fractional view dimensions before applying pageZoom.
        // For conventional viewports, choose an integral-sized fit so showing
        // chrome does not turn an 800px document into a 799px document.
        var integral = false
        if pageSize.width.rounded() == pageSize.width, pageSize.height.rounded() == pageSize.height {
            var a = Int(pageSize.width), b = Int(pageSize.height)
            while b != 0 { let remainder = a % b; a = b; b = remainder }
            if a >= 32, floor(scale * Double(a)) >= 1 {
                scale = floor(scale * Double(a)) / Double(a)
                integral = true
            }
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        web.pageZoom = scale * zoom
        let w = integral ? (pageSize.width * scale).rounded() : pageSize.width * scale
        let h = integral ? (pageSize.height * scale).rounded() : pageSize.height * scale
        web.frame = NSRect(x: (avail.width - w) / 2, y: (avail.height - h) / 2, width: w, height: h)
        CATransaction.commit()
    }

    func update(_ browser: Browser) {
        currentURL = browser.url; loading = web.isLoading; control = browser.controlState; owner = browser.owner
        let host = web.url?.host ?? ""
        title = browser.title.isEmpty ? (host.isEmpty ? "New page" : host) : browser.title + (host.isEmpty ? "" : " · " + host)
        status.title = control == "human" ? "● Human" : control == "agent" ? "● Agent" : "● Attention"
        status.contentTintColor = control == "awaiting-human" ? .systemOrange : control == "agent" ? .systemBlue : .secondaryLabelColor
        status.toolTip = "\(control)\(owner.map { " · " + $0 } ?? "") — click for control actions"
        if window.firstResponder !== address.currentEditor() { address.stringValue = currentURL }
        back.isEnabled = web.canGoBack; forward.isEnabled = web.canGoForward
        reload.title = loading ? "×" : "↻"
        external.isEnabled = Self.externalURL(currentURL) != nil
        progress.doubleValue = web.estimatedProgress
        progress.isHidden = !loading
        if browser.lastError == nil { suppressedError = nil }
        errorLabel.stringValue = browser.lastError ?? ""
        errorLabel.toolTip = browser.lastError
        errorBar.isHidden = browser.lastError == nil || browser.lastError == suppressedError
        layout()
    }

    static func externalURL(_ value: String) -> URL? {
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }

    func setToolbar(_ visible: Bool) { toolbarVisible = visible; layout(); save() }
    func dismissNavigationError() { suppressedError = errorLabel.stringValue; errorBar.isHidden = true; layout() }
    func setFloating(_ enabled: Bool) { alwaysOnTop = enabled; window.level = enabled ? .floating : .normal; save() }
    func setPageSize(_ w: Double, _ h: Double) { pageSize = NSSize(width: max(80, w), height: max(80, h)); fit() }

    func setExpanded(_ enabled: Bool) {
        guard enabled != expanded else { return }
        changingFrame = true
        if enabled { restoreFrame = window.frame; expanded = true; window.setFrame(screenFor(window.frame).visibleFrame, display: true) }
        else { expanded = false; window.setFrame(clamp(restoreFrame ?? window.frame), display: true); restoreFrame = nil }
        changingFrame = false
        sizeName = expanded ? "full" : "custom"
        expandButton.title = expanded ? "⤡" : "⤢"
        save()
    }

    func resize(_ name: String) -> NSSize {
        if name == "full" { setExpanded(true); return window.frame.size }
        expanded = false; restoreFrame = nil; expandButton.title = "⤢"
        if let size = Self.sizes[name] {
            let frame = NSRect(x: window.frame.maxX - size.width, y: window.frame.minY, width: size.width, height: size.height)
            changingFrame = true; window.setFrame(clamp(frame), display: true); changingFrame = false
        }
        sizeName = name; save(); return window.frame.size
    }

    func place(_ corner: String) {
        if expanded { setExpanded(false) }
        let screen = screenFor(window.frame).visibleFrame
        var frame = window.frame
        frame.origin.x = corner.hasSuffix("left") ? screen.minX + 12 : screen.maxX - frame.width - 12
        frame.origin.y = corner.hasPrefix("top") ? screen.maxY - frame.height - 12 : screen.minY + 12
        window.setFrame(clamp(frame), display: true); save()
    }

    private func screenFor(_ frame: NSRect) -> NSScreen {
        NSScreen.screens.max { a, b in
            let x = a.visibleFrame.intersection(frame), y = b.visibleFrame.intersection(frame)
            return (x.isNull ? 0 : x.width * x.height) < (y.isNull ? 0 : y.width * y.height)
        } ?? NSScreen.main!
    }
    private func clamp(_ input: NSRect) -> NSRect {
        let screen = screenFor(input).visibleFrame
        var frame = input
        frame.size.width = min(screen.width, max(240, frame.width))
        frame.size.height = min(screen.height, max(160, frame.height))
        frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - frame.width)
        frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - frame.height)
        return frame
    }
    private func screensChanged() {
        if let restoreFrame { self.restoreFrame = clamp(restoreFrame) }
        changingFrame = true
        window.setFrame(expanded ? screenFor(window.frame).visibleFrame : clamp(window.frame), display: true)
        changingFrame = false; save()
    }
    private func save() {
        let r = expanded ? (restoreFrame ?? window.frame) : window.frame
        let value: [String: Any] = ["frame": [r.minX, r.minY, r.width, r.height], "toolbar": toolbarVisible, "floating": alwaysOnTop]
        guard let data = try? JSONSerialization.data(withJSONObject: value) else { return }
        try? FileManager.default.createDirectory(at: preferences.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: preferences, options: .atomic)
    }
    func windowDidResize(_ notification: Notification) {
        if !changingFrame && expanded { expanded = false; restoreFrame = nil; expandButton.title = "⤢" }
        layout(); if !changingFrame { save() }
    }
    func windowDidMove(_ notification: Notification) { if !changingFrame { save() } }
    func show() { window.setFrame(clamp(window.frame), display: false); window.orderFrontRegardless() }
    @objc func hide() { save(); window.orderOut(nil) }

    private func send(_ op: String, _ fields: [String: Any] = [:]) { var value = fields; value["op"] = op; onAction(value) }
    @objc private func focusAddress() { send("window", ["action": "toolbar", "enabled": true]); window.makeFirstResponder(address); address.selectText(nil) }
    @objc private func navigateAddress() {
        let value = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let hostAndPort = value.range(of: "^[A-Za-z0-9.-]+:[0-9]+(/.*)?$", options: .regularExpression) != nil
        let scheme = URLComponents(string: value)?.scheme?.lowercased()
        if let scheme, !["http", "https"].contains(scheme), !hostAndPort {
            address.toolTip = "Only HTTP and HTTPS addresses are allowed"; NSSound.beep(); return
        }
        let target = value.contains("://") ? value : "https://" + value
        guard Self.externalURL(target) != nil else { address.toolTip = "Enter an HTTP or HTTPS address"; NSSound.beep(); return }
        send("goto", ["url": target]); window.makeFirstResponder(web)
    }
    @objc private func toggleExpand() { send("window", ["action": "toggle"]) }
    @objc private func requestHide() { send("hide") }
    @objc private func goBack() { send("nav", ["go": "back"]) }
    @objc private func goForward() { send("nav", ["go": "forward"]) }
    @objc private func reloadPage() { send("nav", ["go": loading ? "stop" : "reload"]) }
    @objc private func retryPage() { send("nav", ["go": "reload"]) }
    @objc private func openExternal() { send("openExternal") }
    @objc private func dismissError() { send("window", ["action": "dismissError"]) }
    @objc private func attention() { send("attention") }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            address.stringValue = currentURL
            window.makeFirstResponder(web)
            return true
        }
        return false
    }

    private func shortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option) else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "l": focusAddress()
        case "r": reloadPage()
        case "w": requestHide()
        case "[": goBack()
        case "]": goForward()
        case "f" where flags.contains(.shift): toggleExpand()
        default: return false
        }
        return true
    }

    func actionMenu() -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ op: String, _ fields: [String: Any] = [:], checked: Bool = false) {
            let entry = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: "")
            var raw = fields; raw["op"] = op
            entry.representedObject = raw; entry.target = self; entry.state = checked ? .on : .off
            menu.addItem(entry)
        }
        item("Copy URL", "copyURL")
        item("Open in Default Browser…", "openExternal")
        menu.addItem(.separator())
        item("Navigation Toolbar", "window", ["action": "toolbar", "enabled": !toolbarVisible], checked: toolbarVisible)
        item(expanded ? "Restore Window" : "Expand Window", "window", ["action": "toggle"])
        item("Compact", "resize", ["size": "card"]); item("Medium", "resize", ["size": "medium"])
        for corner in ["top-left", "top-right", "bottom-left", "bottom-right"] { item("Move to " + corner, "window", ["action": "place", "corner": corner]) }
        item("Always on Top", "window", ["action": "float", "enabled": !alwaysOnTop], checked: alwaysOnTop)
        menu.addItem(.separator())
        item(control == "human" ? "Acquire Agent Control" : "Hand Control to Human", control == "human" ? "acquire" : "release")
        let pages = NSMenuItem(title: "Pages", action: nil, keyEquivalent: ""); pages.submenu = onPages(); menu.addItem(pages)
        menu.addItem(.separator())
        item("Hide Page", "hide"); item("Close Page…", "close")
        return menu
    }
    @objc private func showMenu() {
        actionMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: menuButton)
    }
    @objc private func menuAction(_ item: NSMenuItem) { if let raw = item.representedObject as? [String: Any] { onAction(raw) } }

    var geometry: [String: Any] {
        func rect(_ r: NSRect) -> [String: Double] { ["x": r.minX, "y": r.minY, "w": r.width, "h": r.height] }
        return ["window": rect(window.frame), "holder": rect(holder.convert(holder.bounds, to: nil)), "web": rect(web.frame),
                "page": ["w": pageSize.width, "h": pageSize.height], "scale": Double(web.pageZoom) / zoom, "zoom": Double(web.pageZoom),
                "key": window.isKeyWindow, "main": window.isMainWindow, "webIsFirst": window.firstResponder === web,
                "expanded": expanded, "floating": alwaysOnTop, "toolbar": toolbarVisible, "errorVisible": !errorBar.isHidden,
                "screen": rect(screenFor(window.frame).visibleFrame), "url": currentURL, "control": control,
                "restoreFrame": restoreFrame.map(rect) as Any? ?? NSNull()]
    }
}
