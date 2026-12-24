#if !os(tvOS)
import SwiftUI
import WebKit

/// Pages a text book in a web view: one chapter at a time, laid out in columns as wide as the
/// screen. The book's own JavaScript is off and nothing outside the book is loaded; the paging
/// script runs in a world of its own.
@MainActor
final class TextPageController: NSObject, ObservableObject, WKNavigationDelegate {
    /// Where in a chapter to go.
    enum Target: Equatable {
        /// Share of the chapter's text before the place wanted.
        case fraction(Double)
        case fragment(String)
        case lastPage
    }

    private struct Layout: Equatable {
        var size = CGSize.zero
        var css = ""
    }

    let book: TextEPUBBook
    let webView: WKWebView

    /// The position (see `TextPositionMap`) of what is on screen.
    @Published private(set) var position = 0
    @Published private(set) var chapter = 0
    @Published private(set) var page = 0
    @Published private(set) var pages = 1
    @Published private(set) var isLoading = true

    /// Called when the reader turns the page or jumps, never on opening or on a new layout.
    var onTurn: ((Int) -> Void)?

    /// The last step of a load that was started: says where a load that never ends stopped.
    private(set) var stage = "fermo"
    private var layout = Layout()
    /// What stays on screen through a change of size or font. Only the reader's own moves set it.
    private var anchor: (chapter: Int, target: Target) = (0, .fraction(0))
    private var loadedChapter: Int?
    private var generation = 0
    /// The load being waited for, and who is waiting.
    private var navigation: (load: WKNavigation?, done: CheckedContinuation<Void, Never>)?
    private var ruleList: WKContentRuleList?

    private static let world = WKContentWorld.world(name: "chunky")

    init(book: TextEPUBBook) {
        self.book = book
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.setURLSchemeHandler(EPUBSchemeHandler(archive: book.archive), forURLScheme: EPUBSchemeHandler.scheme)
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Self.world
        ))
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.allowsLinkPreview = false
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        #endif
    }

    // MARK: - Moves

    /// Resumes from a saved position.
    func open(position: Int) {
        let location = book.positions.location(ofPosition: position)
        let length = book.chapters.indices.contains(location.chapter) ? book.chapters[location.chapter].length : 0
        anchor = (location.chapter, .fraction(length > 0 ? Double(location.offset) / Double(length) : 0))
        self.position = position
        chapter = location.chapter
        show(byReader: false)
    }

    /// A new screen size or a new style.
    func apply(size: CGSize, css: String) {
        let new = Layout(size: CGSize(width: size.width.rounded(.down), height: size.height.rounded(.down)), css: css)
        guard new != layout, new.size.width > 0, new.size.height > 0 else { return }
        layout = new
        show(byReader: false)
    }

    func jump(to entry: TextEPUBBook.ContentsEntry) {
        anchor = (entry.chapter, entry.fragment.map(Target.fragment) ?? .fraction(0))
        show(byReader: true)
    }

    func jump(toPosition position: Int) {
        open(position: position)
        onTurn?(position)
    }

    /// False at the end of the book.
    @discardableResult
    func next() -> Bool {
        guard !isLoading else { return true }
        if page + 1 < pages {
            turn(to: page + 1)
        } else if chapter + 1 < book.chapters.count {
            anchor = (chapter + 1, .fraction(0))
            show(byReader: true)
        } else {
            return false
        }
        return true
    }

    func previous() {
        guard !isLoading else { return }
        if page > 0 {
            turn(to: page - 1)
        } else if chapter > 0 {
            anchor = (chapter - 1, .lastPage)
            show(byReader: true)
        }
    }

    private func turn(to newPage: Int) {
        generation += 1
        let current = generation
        page = newPage
        Task {
            _ = await call("chunky.go(page)", ["page": newPage])
            await report(byReader: true, generation: current)
        }
    }

    // MARK: - Loading

    private func show(byReader: Bool) {
        guard layout.size.width > 0, book.chapters.indices.contains(anchor.chapter) else { return }
        generation += 1
        let current = generation
        isLoading = true
        Task { await load(byReader: byReader, generation: current) }
    }

    private func load(byReader: Bool, generation current: Int) async {
        stage = "regole"
        await prepareRules()
        guard current == generation else { return }
        let target = anchor
        if loadedChapter != target.chapter {
            guard let url = EPUBSchemeHandler.url(forPath: book.chapters[target.chapter].path) else { return }
            finishNavigation()
            // Until the new one is in, the web view holds no chapter in particular.
            loadedChapter = nil
            stage = "navigazione"
            await withCheckedContinuation { continuation in
                navigation = (webView.load(URLRequest(url: url)), continuation)
            }
            guard current == generation else { return }
            loadedChapter = target.chapter
        }
        let width = Int(layout.size.width)
        stage = "impaginazione"
        let count = await call("return await chunky.layout(css, width)", ["css": layout.css, "width": width]) as? Int ?? 1
        stage = "posizionamento"
        var newPage = 0
        switch target.target {
        case .fraction(let fraction):
            newPage = await call("return chunky.pageOfFraction(fraction)", ["fraction": fraction]) as? Int ?? 0
        case .fragment(let fragment):
            newPage = await call("return chunky.pageOfFragment(name)", ["name": fragment]) as? Int ?? 0
        case .lastPage:
            newPage = count - 1
        }
        newPage = min(max(newPage, 0), count - 1)
        _ = await call("chunky.go(page)", ["page": newPage])
        guard current == generation else { return }
        chapter = target.chapter
        pages = count
        page = newPage
        if byReader {
            await report(byReader: true, generation: current)
        }
        if current == generation { isLoading = false }
    }

    /// Where the screen is in the book, after a move of the reader's.
    private func report(byReader: Bool, generation current: Int) async {
        let range = await call("return chunky.screen(page)", ["page": page]) as? [Double]
        guard current == generation, let range, range.count == 2, book.chapters.indices.contains(chapter) else { return }
        anchor = (chapter, .fraction(range[0]))
        let start = book.positions.start(ofChapter: chapter)
        let length = Double(book.chapters[chapter].length)
        let isLast = chapter == book.chapters.count - 1 && page >= pages - 1
        position = book.positions.position(showing: start + Int((range[0] * length).rounded()),
                                           to: start + Int((range[1] * length).rounded()),
                                           isLastScreen: isLast)
        if byReader { onTurn?(position) }
    }

    private func call(_ body: String, _ arguments: [String: Any]) async -> Any? {
        do {
            return try await webView.callAsyncJavaScript(body, arguments: arguments, in: nil, contentWorld: Self.world)
        } catch {
            AppLog.log("EPUB: impaginazione fallita (\(error.localizedDescription))")
            return nil
        }
    }

    /// A second line of defence after the Content Security Policy: nothing but the book loads.
    private func prepareRules() async {
        guard ruleList == nil else { return }
        let rules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},"#
            + #"{"trigger":{"url-filter":"^chunkybook:"},"action":{"type":"ignore-previous-rules"}}]"#
        let list = try? await WKContentRuleListStore.default()
            .compileContentRuleList(forIdentifier: "chunkybook", encodedContentRuleList: rules)
        guard ruleList == nil, let list else { return }
        ruleList = list
        webView.configuration.userContentController.add(list)
    }

    /// Ends the wait for `load`, or for whatever is being waited for when nil. A superseded
    /// load reporting late must not end the wait for the one that replaced it.
    private func finishNavigation(of load: WKNavigation? = nil) {
        guard load == nil || navigation?.load === load else { return }
        navigation?.done.resume()
        navigation = nil
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        // Only the chapters asked for here: never a link, a redirect or a refresh of the book's.
        let isBook = action.request.url?.scheme == EPUBSchemeHandler.scheme
        decisionHandler(isBook && action.navigationType == .other ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishNavigation(of: navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finishNavigation(of: navigation)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finishNavigation(of: navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadedChapter = nil
        finishNavigation()
        show(byReader: false)
    }

    // MARK: - Paging script

    private static let script = """
    var chunky = {
      width: 1, pages: 1, nodes: [], starts: [], total: 0,
      async layout(css, width) {
        this.width = width;
        let style = document.getElementById('chunky-style');
        if (!style) {
          style = document.createElementNS('http://www.w3.org/1999/xhtml', 'style');
          style.id = 'chunky-style';
          (document.head || document.documentElement).appendChild(style);
        }
        style.textContent = css;
        const root = document.documentElement;
        root.style.minWidth = '';
        window.scrollTo(0, 0);
        await Promise.all(Array.from(document.images).map(image => image.decode().catch(() => {})));
        this.pages = Math.max(1, Math.ceil((root.scrollWidth - 1) / width));
        root.style.minWidth = (this.pages * width) + 'px';
        this.index();
        return this.pages;
      },
      index() {
        this.nodes = []; this.starts = []; this.total = 0;
        if (!document.body) { return; }
        const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
          const node = walker.currentNode;
          if (!node.data.trim() || node.parentElement.closest('script, style')) { continue; }
          this.nodes.push(node);
          this.starts.push(this.total);
          this.total += node.data.length;
        }
      },
      pageAt(left) {
        return Math.min(this.pages - 1, Math.max(0, Math.floor((left + window.scrollX + 1) / this.width)));
      },
      pageOfIndex(index) {
        const range = document.createRange();
        for (let i = index; i < Math.min(this.total, index + 200); i++) {
          let low = 0, high = this.nodes.length - 1;
          while (low < high) {
            const middle = (low + high + 1) >> 1;
            if (this.starts[middle] <= i) { low = middle; } else { high = middle - 1; }
          }
          range.setStart(this.nodes[low], i - this.starts[low]);
          range.setEnd(this.nodes[low], i - this.starts[low] + 1);
          const rect = Array.from(range.getClientRects()).find(r => r.width > 0);
          if (rect) { return this.pageAt(rect.left); }
        }
        return this.pages - 1;
      },
      firstIndexOnPage(page) {
        let low = 0, high = this.total;
        while (low < high) {
          const middle = (low + high) >> 1;
          if (this.pageOfIndex(middle) >= page) { high = middle; } else { low = middle + 1; }
        }
        return low;
      },
      pageOfFraction(fraction) {
        if (fraction <= 0 || !this.total) { return 0; }
        if (fraction >= 1) { return this.pages - 1; }
        return this.pageOfIndex(Math.min(this.total - 1, Math.floor(fraction * this.total + 0.5)));
      },
      pageOfFragment(name) {
        const element = document.getElementById(name) || document.getElementsByName(name)[0];
        const rect = element && element.getClientRects()[0];
        return rect ? this.pageAt(rect.left) : 0;
      },
      screen(page) {
        if (!this.total) { return [0, 0]; }
        const start = page > 0 ? this.firstIndexOnPage(page) : 0;
        return [start / this.total, this.firstIndexOnPage(page + 1) / this.total];
      },
      go(page) { window.scrollTo(page * this.width, 0); }
    };
    """
}

#if os(iOS)
struct TextWebView: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
struct TextWebView: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
#endif
