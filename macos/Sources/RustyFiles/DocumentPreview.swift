import AppKit
import UniformTypeIdentifiers
@preconcurrency import WebKit

/// Markdown, HTML, CSV, SQL and the contents of archives in the preview pane. Its zoom makes the text larger and wraps it
/// again, where Quick Look's drawing can only be magnified.
///
/// Selecting a file must be safe, so the page runs no scripts and reaches no server. Pictures
/// and style sheets on this Mac are read through a URL scheme of our own.
@MainActor
final class DocumentPreview: NSView, WKNavigationDelegate, WKURLSchemeHandler {
    nonisolated private static let scheme = "rf-preview"
    nonisolated private static let maxFile = 20 << 20
    static let scales: [CGFloat] = [0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    /// One text size for every document, kept across starts.
    static var textScale: CGFloat {
        get {
            let v = CGFloat(UserDefaults.standard.double(forKey: "previewTextScale"))
            return scales.contains(v) ? v : 1
        }
        set { UserDefaults.standard.set(Double(newValue), forKey: "previewTextScale") }
    }

    nonisolated private static func isHTML(_ url: URL) -> Bool { ["html", "htm", "xhtml"].contains(url.pathExtension.lowercased()) }
    nonisolated static func handles(_ url: URL) -> Bool {
        isArchive(path: url.path) || isHTML(url) || ["md", "markdown", "mdown", "mkd", "csv", "tsv", "sql"].contains(url.pathExtension.lowercased())
    }

    /// Read off the main thread. nil: left to Quick Look.
    nonisolated static func page(for url: URL) -> Data? {
        if isHTML(url) { return read(url) }
        let page = isArchive(path: url.path)
            ? previewArchive(path: url.path, words: ArchiveWords(
                summary: String(localized: "Files: {count} · Unpacked: {size}"),
                cut: String(localized: "Not everything is shown. Open the archive to see the rest."),
                locked: String(localized: "This archive needs a password to show its contents."),
                large: String(localized: "This archive is too large to list here. Open it to see its contents.")))
            : previewPage(path: url.path, cutNote: String(localized: "Only the beginning of the file is shown."))
        return page.map { Data($0.utf8) }
    }

    nonisolated private static func read(_ url: URL) -> Data? {
        guard let v = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              v.isRegularFile == true, (v.fileSize ?? 0) <= maxFile else { return nil }
        return try? Data(contentsOf: url)
    }

    private(set) var web: WKWebView!
    private var page: (data: Data, address: URL, type: String)?
    /// Requests WebKit still wants: answering one it has stopped raises an exception.
    private var waiting = Set<ObjectIdentifier>()

    override init(frame: NSRect) {
        super.init(frame: frame)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.setURLSchemeHandler(self, forURLScheme: Self.scheme)
        web = WKWebView(frame: bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        addSubview(web)
        applyScale()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func applyScale() { web.pageZoom = Self.textScale }

    func show(_ data: Data, at url: URL) {
        var c = URLComponents()
        c.scheme = Self.scheme
        c.host = "file"
        c.path = url.path
        guard let address = c.url else { return }
        let xhtml = url.pathExtension.lowercased() == "xhtml"
        // A page that is not UTF-8 names its own encoding.
        let type = (xhtml ? "application/xhtml+xml" : "text/html") + (String(data: data, encoding: .utf8) != nil ? "; charset=utf-8" : "")
        page = (data, address, type)
        // another pane may have changed the size
        applyScale()
        web.load(URLRequest(url: address))
    }

    func clear() {
        guard page != nil else { return }
        page = nil
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }

    // MARK: files

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let id = ObjectIdentifier(task)
        waiting.insert(id)
        if let page, url.path == page.address.path { return answer(task, page.data, page.type) }
        let file = URL(fileURLWithPath: url.path)
        DispatchQueue.global(qos: .userInitiated).async {
            let data = Self.read(file)
            let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            DispatchQueue.main.async { MainActor.assumeIsolated { self.answer(task, data, type) } }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { waiting.remove(ObjectIdentifier(task)) }

    private func answer(_ task: any WKURLSchemeTask, _ data: Data?, _ type: String) {
        guard waiting.remove(ObjectIdentifier(task)) != nil, let url = task.request.url else { return }
        let own = "\(Self.scheme): data:"
        let headers = [
            "Content-Type": type,
            "Content-Security-Policy": "default-src 'none'; img-src \(own); media-src \(own); font-src \(own); style-src \(own) 'unsafe-inline'",
        ]
        guard let data, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers) else {
            return task.didFailWithError(URLError(.fileDoesNotExist))
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    // MARK: links

    /// Only the shown file loads here. A clicked web link opens in the browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if action.navigationType == .linkActivated, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
            NSWorkspace.shared.open(url)
            return .cancel
        }
        if url.absoluteString == "about:blank" { return .allow }
        return url.scheme == Self.scheme && url.path == page?.address.path ? .allow : .cancel
    }
}
