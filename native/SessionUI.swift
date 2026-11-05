import AppKit

extension Session {
    func installApplicationMenu() {
        let main = NSMenu()
        let app = NSMenuItem(); app.submenu = NSMenu(title: "pi-browser")
        let pages = NSMenuItem(title: "Pages", action: nil, keyEquivalent: "")
        pages.submenu = NSMenu(); pages.submenu?.delegate = self
        app.submenu?.addItem(pages)
        main.addItem(app)
        let edit = NSMenuItem(); edit.submenu = NSMenu(title: "Edit")
        for (title, selector, key) in [("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.submenu?.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        main.addItem(edit)
        NSApp.mainMenu = main
    }

    func pagesMenu() -> NSMenu {
        let menu = NSMenu(title: "Pages")
        if pages.isEmpty { let empty = NSMenuItem(title: "No pages open", action: nil, keyEquivalent: ""); empty.isEnabled = false; menu.addItem(empty) }
        for id in pages.keys.sorted() {
            guard let page = pages[id] else { continue }
            let host = page.browser.web.url?.host ?? "New page"
            let title = page.browser.title.isEmpty ? host : String(page.browser.title.prefix(55))
            let state = page.browser.web.isLoading ? "loading" : page.browser.controlState
            let entry = NSMenuItem(title: "\(title) — \(state)\(page.browser.owner.map { " · " + $0 } ?? "")", action: nil, keyEquivalent: "")
            entry.state = page.card.window.isVisible ? .on : .off
            entry.submenu = NSMenu()
            for (label, op) in [("Show", "show"), ("Hide", "hide"), ("Close Page…", "close")] {
                let action = NSMenuItem(title: label, action: #selector(pageMenuAction(_:)), keyEquivalent: "")
                action.target = self; action.representedObject = ["op": op, "page": id]
                entry.submenu?.addItem(action)
            }
            menu.addItem(entry)
        }
        return menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        for entry in Array(pagesMenu().items) { entry.menu?.removeItem(entry); menu.addItem(entry) }
    }

    @objc func pageMenuAction(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? [String: Any], let id = raw["page"] as? String, let page = pages[id] else { return }
        performUI(raw, page: page)
    }

    func performUI(_ value: [String: Any], page: Ops) {
        guard !page.closed else { return }
        let name = value["op"] as? String ?? ""
        if name == "attention" { attention(page); return }
        if ["goto", "nav"].contains(name), page.browser.driven || page.isBusy {
            notice("Hand control to the human before navigating. Finish or cancel any active operation first.", page: page)
            return
        }
        var raw = value
        raw["page"] = page.pageID
        // The local human can explicitly release/close their own window. Agent
        // navigation never silently steals a lease; it is gated above.
        raw["owner"] = page.browser.owner
        let dispatch: () -> Void = { [weak self, weak page] in
            self?.handle(raw, human: true) { reply in
                guard let page, !page.closed, let error = reply.body["error"] as? [String: Any] else { return }
                self?.notice(error["message"] as? String ?? "Operation failed", page: page)
            }
        }
        if name == "close" {
            var show: [String: Any] = ["op": "show", "page": page.pageID]
            show["owner"] = page.browser.owner
            handle(show, human: true) { _ in }
            confirm("Close this page?", detail: "This destroys the page and ends its pending operations. Use Hide to keep the session alive.", page: page, accept: "Close Page", dispatch)
        } else if name == "openExternal" {
            let originalURL = page.browser.url
            guard Card.externalURL(originalURL) != nil else { notice("Only HTTP and HTTPS pages can be opened externally.", page: page); return }
            confirm("Open in your default browser?", detail: "\(originalURL)\n\nCookies and login state are not transferred.", page: page, accept: "Open Browser") {
                guard page.browser.url == originalURL else { self.notice("The page address changed. Open the browser action again to confirm the new address.", page: page); return }
                dispatch()
            }
        } else { dispatch() }
    }

    private func notice(_ message: String, page: Ops) {
        guard page.card.window.attachedSheet == nil else { NSSound.beep(); return }
        let alert = NSAlert(); alert.messageText = message; alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: page.card.window) { _ in }
    }

    private func confirm(_ title: String, detail: String, page: Ops, accept: String, _ work: @escaping () -> Void) {
        guard page.card.window.attachedSheet == nil else { NSSound.beep(); return }
        let alert = NSAlert(); alert.messageText = title; alert.informativeText = detail
        alert.addButton(withTitle: accept); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: page.card.window) { response in if response == .alertFirstButtonReturn, !page.closed { work() } }
    }

    private func attention(_ page: Ops) {
        if let dialog = page.browser.pendingDialog {
            guard page.card.window.attachedSheet == nil else { return }
            let alert = NSAlert(); alert.messageText = dialog["message"] as? String ?? "Page dialog"
            alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancel")
            let field = dialog["kind"] as? String == "prompt" ? NSTextField(string: dialog["defaultText"] as? String ?? "") : nil
            if let field { field.frame = NSRect(x: 0, y: 0, width: 300, height: 24); alert.accessoryView = field }
            alert.beginSheetModal(for: page.card.window) { response in
                guard !page.closed, page.browser.pendingDialog?["id"] as? String == dialog["id"] as? String else { return }
                var raw: [String: Any] = ["op": "respondDialog", "accept": response == .alertFirstButtonReturn]
                if let field { raw["text"] = field.stringValue }
                self.performUI(raw, page: page)
            }
        } else if page.browser.chooserReply != nil {
            guard page.card.window.attachedSheet == nil else { return }
            let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = page.browser.chooserMultiple
            let chooserID = page.browser.chooserID
            panel.beginSheetModal(for: page.card.window) { response in
                guard !page.closed, chooserID == page.browser.chooserID else { return }
                self.performUI(["op": "files", "paths": response == .OK ? panel.urls.map(\.path) : []], page: page)
            }
        } else {
            let menu = NSMenu()
            let title = page.browser.driven ? "Hand Control to Human" : "Acquire Agent Control"
            let entry = NSMenuItem(title: title, action: #selector(pageMenuAction(_:)), keyEquivalent: "")
            entry.target = self; entry.representedObject = ["page": page.pageID, "op": page.browser.driven ? "release" : "acquire"]
            menu.addItem(entry)
            menu.popUp(positioning: nil, at: NSPoint(x: 8, y: page.card.window.frame.height - 34), in: page.card.window.contentView)
        }
    }
}
