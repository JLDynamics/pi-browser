import AppKit
import WebKit

extension Ops {
    func respondDialog(_ op: Op, _ done: @escaping Done) {
        guard browser.respondDialog(accept: op.raw["accept"] as? Bool ?? false, text: op.string("text")) else {
            return done(.error(PanelError(kind: "not_found", message: "no dialog is pending")))
        }
        done(.ok(["responded": true]))
    }

    private func fileURLs(_ op: Op) throws -> [URL] {
        try (op.raw["paths"] as? [String] ?? []).map { path in
            guard path.hasPrefix("/"), FileManager.default.isReadableFile(atPath: path) else {
                throw PanelError(kind: "invalid", message: "file must be an absolute readable path: \(path)")
            }
            let url = URL(fileURLWithPath: path)
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { throw PanelError(kind: "invalid", message: "upload requires regular files") }
            return url
        }
    }

    func files(_ op: Op, _ done: @escaping Done) {
        guard let callback = browser.chooserReply else { return done(.error(PanelError(kind: "not_found", message: "no file chooser is pending"))) }
        do {
            let urls = try fileURLs(op)
            guard browser.chooserMultiple || urls.count <= 1 else { return done(.error(PanelError(kind: "invalid", message: "chooser accepts one file"))) }
            browser.chooserReply = nil
            browser.chooserID = nil
            if let sheet = browser.humanSheet { sheet.sheetParent?.endSheet(sheet) }
            browser.humanSheet = nil
            callback(urls.isEmpty ? nil : urls)
            browser.onControl()
            done(.ok(["count": urls.count]))
        } catch let error as PanelError { done(.error(error)) }
        catch { done(.error(PanelError(kind: "failed", message: error.localizedDescription))) }
    }

    func upload(_ op: Op, _ done: @escaping Done) {
        do {
            let urls = try fileURLs(op)
            guard !urls.isEmpty else { return done(.error(PanelError(kind: "invalid", message: "upload requires at least one file"))) }
            browser.preparedFiles = urls
            let before = browser.uploads
            var click = op.raw
            click["action"] = "click"
            act(Op(raw: click)) { reply in
                self.browser.preparedFiles = nil
                if reply.body["error"] != nil { return done(reply) }
                guard self.browser.uploads > before else {
                    return done(.error(PanelError(kind: "failed", message: "target did not accept the prepared files")))
                }
                done(.ok(["count": urls.count, "url": self.browser.url]))
            }
        } catch let error as PanelError { done(.error(error)) }
        catch { done(.error(PanelError(kind: "failed", message: error.localizedDescription))) }
    }

    func downloads(_ op: Op, _ done: @escaping Done) {
        if let enabled = op.raw["enabled"] as? Bool, !enabled {
            browser.downloadDirectory = nil
            browser.cancelDownloads()
        } else if op.string("directory") != nil || op.raw["enabled"] as? Bool == true {
            let path = op.string("directory") ?? stateDir.appendingPathComponent("downloads").path
            guard path.hasPrefix("/") else { return done(.error(PanelError(kind: "invalid", message: "download directory must be absolute"))) }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            catch { return done(.error(PanelError(kind: "failed", message: error.localizedDescription))) }
            browser.downloadDirectory = url
        }
        done(.ok(["enabled": browser.downloadDirectory != nil,
                  "directory": browser.downloadDirectory?.path as Any? ?? NSNull(),
                  "downloads": browser.downloadRecords.values.sorted { ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") }]))
    }
}
