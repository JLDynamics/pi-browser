import AppKit
import WebKit

extension Browser {
    func acquire(_ owner: String?) {
        driven = true
        self.owner = owner
        onControl()
        note("control", ["state": controlState])
    }

    func releaseControl() {
        driven = false
        owner = nil
        dialogPolicy = "default"
        preparedFiles = nil
        // Release never silently grants a queued file selection or dialog.
        dismissPending()
        downloadDirectory = nil
        cancelDownloads()
        onControl()
        note("control", ["state": "human"])
    }

    func shutdown() {
        closed = true
        dismissPending()
        preparedFiles = nil
        cancelDownloads()
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
    }

    func dismissPending() {
        if let sheet = humanSheet { sheet.sheetParent?.endSheet(sheet, returnCode: .cancel) }
        humanSheet = nil
        let reply = dialogReply
        dialogReply = nil
        pendingDialog = nil
        reply?(false, nil)
        let files = chooserReply
        chooserReply = nil
        chooserID = nil
        files?(nil)
        onControl()
    }

    func presentDialog(kind: String, message: String, defaultText: String?, reply: @escaping (Bool, String?) -> Void) {
        guard !closed else { reply(false, nil); return }
        note("dialog", ["kind": kind, "message": message])
        if driven && dialogPolicy != "default" { reply(dialogPolicy == "accept", defaultText); return }
        pendingDialog = ["id": UUID().uuidString, "kind": kind, "message": message, "defaultText": defaultText as Any? ?? NSNull()]
        dialogReply = reply
        onControl()
        if driven { return }
        guard let window = web.window else { dismissPending(); return }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        if kind != "alert" { alert.addButton(withTitle: "Cancel") }
        let field = kind == "prompt" ? NSTextField(string: defaultText ?? "") : nil
        if let field { field.frame = NSRect(x: 0, y: 0, width: 300, height: 24); alert.accessoryView = field }
        humanSheet = alert.window
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.humanSheet === alert.window, let callback = self.dialogReply else { return }
            self.dialogReply = nil
            self.pendingDialog = nil
            self.humanSheet = nil
            callback(response == .alertFirstButtonReturn, field?.stringValue)
            self.onControl()
        }
    }

    func respondDialog(accept: Bool, text: String?) -> Bool {
        guard let callback = dialogReply else { return false }
        dialogReply = nil
        pendingDialog = nil
        if let sheet = humanSheet { sheet.sheetParent?.endSheet(sheet) }
        humanSheet = nil
        callback(accept, text)
        onControl()
        return true
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        guard !closed else { completionHandler(nil); return }
        if let paths = preparedFiles {
            preparedFiles = nil
            guard parameters.allowsMultipleSelection || paths.count <= 1 else { completionHandler(nil); return }
            uploads += 1
            note("files", ["count": paths.count])
            completionHandler(paths)
            return
        }
        chooserID = UUID().uuidString
        chooserMultiple = parameters.allowsMultipleSelection
        chooserReply = completionHandler
        note("fileChooser", ["multiple": chooserMultiple])
        onControl()
        if driven { return }
        guard let window = web.window else { dismissPending(); return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        humanSheet = panel
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, self.humanSheet === panel, let callback = self.chooserReply else { return }
            self.chooserReply = nil
            self.chooserID = nil
            self.humanSheet = nil
            callback(response == .OK ? panel.urls : nil)
            self.onControl()
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { adopt(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { adopt(download) }

    private func adopt(_ download: WKDownload) {
        guard !closed, downloadDirectory != nil, liveDownloads.count < 16 else {
            download.cancel { _ in }
            note("download", ["status": "failed", "error": "downloads disabled or concurrent transfer limit reached"])
            return
        }
        let key = ObjectIdentifier(download)
        let id = UUID().uuidString
        liveDownloads[key] = download
        downloadIDs[key] = id
        downloadRecords[id] = ["id": id, "status": "started"]
        // Bound metadata retained for long-lived browser sessions.
        if downloadRecords.count > 200, let old = downloadRecords.first(where: { !["started", "downloading"].contains($0.value["status"] as? String ?? "") }) { downloadRecords.removeValue(forKey: old.key) }
        download.delegate = self
        note("download", downloadRecords[id]!)
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        guard !closed, let directory = downloadDirectory, let id = downloadIDs[ObjectIdentifier(download)] else { completionHandler(nil); return }
        // Unique prefix and lastPathComponent prevent overwrites and path traversal.
        let name = (suggestedFilename as NSString).lastPathComponent
        let destination = directory.appendingPathComponent(id + "-" + (name.isEmpty ? "download" : name))
        downloadRecords[id]?.merge(["path": destination.path, "url": response.url?.absoluteString ?? "", "status": "downloading"]) { _, new in new }
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) { finishDownload(download, error: nil) }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { finishDownload(download, error: error) }

    func cancelDownloads() {
        for download in Array(liveDownloads.values) {
            finishDownload(download, error: NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled))
            download.cancel { _ in }
        }
    }

    private func finishDownload(_ download: WKDownload, error: Error?) {
        let key = ObjectIdentifier(download)
        guard let id = downloadIDs.removeValue(forKey: key) else { return }
        liveDownloads.removeValue(forKey: key)
        downloadRecords[id]?["status"] = error == nil ? "completed" : "failed"
        if let error { downloadRecords[id]?["error"] = error.localizedDescription }
        note("download", downloadRecords[id] ?? [:])
    }
}
