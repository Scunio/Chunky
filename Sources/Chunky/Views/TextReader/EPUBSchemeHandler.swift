#if !os(tvOS)
import WebKit

/// Serves a book's files to the web view, straight from the archive, under a scheme of its own.
/// Every response forbids anything that isn't in the book.
final class EPUBSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "chunkybook"
    static let contentSecurityPolicy = "default-src 'none'; img-src chunkybook: data:; "
        + "style-src chunkybook: 'unsafe-inline'; font-src chunkybook: data:; form-action 'none'; base-uri 'none'"

    private let archive: EPUBArchive

    init(archive: EPUBArchive) {
        self.archive = archive
    }

    static func url(forPath path: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "book"
        components.path = "/" + path
        return components.url
    }

    static func path(of url: URL) -> String? {
        guard url.scheme == scheme, url.host == "book" else { return nil }
        return String(url.path.drop { $0 == "/" })
    }

    // Everything is answered before returning, so a stopped task is never answered.
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let path = Self.path(of: url), var data = archive.data(at: path) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let type = Self.mimeType(forPath: path)
        if type.contains("html") { data = Self.addingViewport(to: data) }
        let headers = [
            "Content-Type": type,
            "Content-Length": String(data.count),
            "Content-Security-Policy": Self.contentSecurityPolicy
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(URLError(.cannotParseResponse))
            return
        }
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    static func mimeType(forPath path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "xhtml", "xht", "xml": "application/xhtml+xml"
        case "html", "htm": "text/html"
        case "css": "text/css"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        case "svg": "image/svg+xml"
        case "ttf": "font/ttf"
        case "otf": "font/otf"
        case "woff": "font/woff"
        case "woff2": "font/woff2"
        default: "application/octet-stream"
        }
    }

    /// Without it the chapter is laid out on a 980-point page and shrunk to fit.
    static func addingViewport(to data: Data) -> Data {
        guard var html = String(data: data, encoding: .utf8) else { return data }
        html = html.replacingOccurrences(of: #"<meta\b[^>]*name\s*=\s*["']viewport["'][^>]*>"#, with: "",
                                         options: [.regularExpression, .caseInsensitive])
        guard let head = html.range(of: #"<head(\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) else {
            return data
        }
        html.insert(contentsOf: #"<meta name="viewport" content="width=device-width, initial-scale=1"/>"#, at: head.upperBound)
        return Data(html.utf8)
    }
}
#endif
