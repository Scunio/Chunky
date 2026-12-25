#if !os(tvOS)
import CoreData
import StoreKit
import SwiftUI

/// The reader of text books. `ReaderView` shows it once the file turns out to be one, past the
/// protected-comic gate and with Chunky Pro.
struct TextReaderView: View {
    @ObservedObject var comic: ComicEntity
    let libraryComics: [ComicEntity]
    let isIncognito: Bool
    let onSwitchComic: (ComicEntity) -> Void
    let onHandOverToSurvivor: (ComicEntity) -> Void

    private enum Panel: String, Identifiable {
        case contents, settings

        var id: String { rawValue }
    }

    @StateObject private var controller: TextPageController
    @State private var progress: TextReadingProgress?
    @State private var panel: Panel?
    @State private var isControlsVisible = true
    @State private var isAtEnd = false
    @State private var remotePosition: Int?
    @State private var wasFinishedWhenOpened: Bool?
    @State private var openedLibraryPath: String?
    @State private var openedStoredOnDevice = false
    @State private var openedID: UUID?

    @AppStorage(TextReaderStyle.fontSizeKey) private var fontSize = TextReaderStyle.defaultFontSize
    @AppStorage(TextReaderStyle.themeKey) private var theme = TextReaderStyle.Theme.automatic
    @AppStorage(TextReaderStyle.marginsKey) private var margins = TextReaderStyle.Margins.medium

    @Environment(\.managedObjectContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.requestReview) private var requestReview
    @ReaderDismiss private var dismiss
    #if os(macOS)
    @Environment(\.dismissWindow) private var dismissWindow
    #endif

    init(comic: ComicEntity, book: TextEPUBBook, libraryComics: [ComicEntity], isIncognito: Bool,
         onSwitchComic: @escaping (ComicEntity) -> Void, onHandOverToSurvivor: @escaping (ComicEntity) -> Void) {
        self.comic = comic
        self.libraryComics = libraryComics
        self.isIncognito = isIncognito
        self.onSwitchComic = onSwitchComic
        self.onHandOverToSurvivor = onHandOverToSurvivor
        _controller = StateObject(wrappedValue: TextPageController(book: book))
    }

    private var policy: ProgressRecordingPolicy { ProgressRecordingPolicy(isIncognito: isIncognito) }

    private var style: TextReaderStyle { TextReaderStyle(fontSize: fontSize, theme: theme, margins: margins) }

    private var background: Color { color(style.colors(systemIsDark: colorScheme == .dark).background) }
    private var foreground: Color { color(style.colors(systemIsDark: colorScheme == .dark).text) }

    private func color(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            page
            footer
        }
        .foregroundStyle(foreground)
        .background(background.ignoresSafeArea())
        #if os(macOS)
        .navigationTitle(comic.title ?? "")
        .frame(minWidth: 360, minHeight: 420)
        #endif
        .onAppear(perform: open)
        .onDisappear(perform: close)
        .modifier(ReadingStatsRecorder(comic: comic, currentPage: controller.position, pageStep: 1, policy: policy))
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { progress?.flush() }
        }
        .onChange(of: comic.lastReadPage) { _, remote in
            remotePosition = progress?.remoteChange(to: Int(remote), showing: controller.position)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSManagedObjectContextObjectsDidChange, object: context)) { note in
            handleDeletion(note)
        }
        .onReceive(ParentalLock.shared.$isLocked.removeDuplicates().filter { $0 }) { _ in
            panel = nil
            isAtEnd = false
        }
        .sheet(item: $panel) { panel in
            NavigationStack {
                switch panel {
                case .settings:
                    TextReaderSettingsView()
                        .toolbarDoneButton { self.panel = nil }
                case .contents:
                    TextReaderContentsView(entries: controller.book.contents) { entry in
                        self.panel = nil
                        controller.jump(to: entry)
                    }
                    .toolbarDoneButton { self.panel = nil }
                }
            }
            .sheetSized()
        }
        .alert("Fine del libro", isPresented: $isAtEnd) {
            if let next = nextComic {
                Button("Apri \(next.title ?? "")") { onSwitchComic(next) }
            }
            Button("Torna alla libreria") { exit() }
            Button("Annulla", role: .cancel) {}
        }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: 16) {
            Button(action: exit) {
                Image(systemName: "chevron.backward").frame(width: 32, height: 32)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(Text("Libreria"))
            .accessibilityIdentifier("textReader.close")
            Text(verbatim: comic.title ?? "")
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity)
            if isIncognito { IncognitoBadge() }
            if !controller.book.contents.isEmpty {
                Button { panel = .contents } label: {
                    Image(systemName: "list.bullet").frame(width: 32, height: 32)
                }
                .accessibilityLabel(Text("Indice"))
                .accessibilityIdentifier("textReader.contents")
            }
            Button { panel = .settings } label: {
                Image(systemName: "textformat.size").frame(width: 32, height: 32)
            }
            .accessibilityLabel(Text("Aspetto"))
            .accessibilityIdentifier("textReader.settings")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .opacity(isControlsVisible ? 1 : 0)
        .disabled(!isControlsVisible)
    }

    private var page: some View {
        GeometryReader { proxy in
            let css = style.css(width: Int(proxy.size.width), height: Int(proxy.size.height),
                                systemIsDark: colorScheme == .dark)
            ZStack {
                TextWebView(webView: controller.webView)
                    .opacity(controller.isLoading ? 0 : 1)
                    .allowsHitTesting(false)
                if controller.isLoading { ProgressView() }
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { drag in
                        handleTouch(drag, width: proxy.size.width)
                    })
                if let remotePosition { remoteBanner(remotePosition) }
            }
            .onAppear { controller.apply(size: proxy.size, css: css) }
            .onChange(of: css) { controller.apply(size: proxy.size, css: css) }
            .onChange(of: proxy.size) { controller.apply(size: proxy.size, css: css) }
        }
    }

    private var footer: some View {
        HStack {
            Button(action: controller.previous) {
                Image(systemName: "chevron.left").frame(width: 44, height: 32)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])
            .accessibilityLabel(Text("Pagina precedente"))
            .accessibilityIdentifier("textReader.previous")
            Spacer()
            Text("Posizione \(controller.position + 1) di \(controller.book.positions.count)")
                .font(.caption.monospacedDigit())
                .accessibilityIdentifier("textReader.position")
            Spacer()
            Button(action: forward) {
                Image(systemName: "chevron.right").frame(width: 44, height: 32)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])
            .accessibilityLabel(Text("Pagina successiva"))
            .accessibilityIdentifier("textReader.next")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background {
            Button("", action: forward)
                .keyboardShortcut(.space, modifiers: [])
                .opacity(0)
                .accessibilityHidden(true)
        }
        .opacity(isControlsVisible ? 1 : 0)
    }

    private func remoteBanner(_ position: Int) -> some View {
        VStack {
            HStack(spacing: 12) {
                Image(systemName: "icloud.and.arrow.down")
                Text("Posizione \(position + 1) su un altro dispositivo")
                    .font(.subheadline)
                Button("Vai") {
                    remotePosition = nil
                    controller.jump(toPosition: position)
                }
                .font(.subheadline.bold())
                Button { remotePosition = nil } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Ignora")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.85), in: Capsule())
            .padding(.top, 8)
            Spacer()
        }
    }

    // MARK: - Actions

    /// A swipe or a tap on a side turns the page, a tap in the middle hides the controls.
    private func handleTouch(_ drag: DragGesture.Value, width: CGFloat) {
        let distance = drag.translation.width
        // The system's drag down that closes a comic never starts over this gesture: close here.
        if abs(drag.translation.height) > max(40, abs(distance)) {
            #if os(iOS)
            if drag.translation.height > 120 { exit() }
            #endif
            return
        }
        if abs(distance) > 40 {
            if distance < 0 { forward() } else { controller.previous() }
        } else if drag.location.x < width * 0.3 {
            controller.previous()
        } else if drag.location.x > width * 0.7 {
            forward()
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { isControlsVisible.toggle() }
        }
    }

    private func forward() {
        guard !controller.next() else { return }
        // A book that fits one screen is only finished here: there was no page to turn.
        progress?.record(controller.book.positions.count - 1)
        isAtEnd = true
    }

    private func open() {
        guard progress == nil else { return }
        if wasFinishedWhenOpened == nil { wasFinishedWhenOpened = comic.isFinished }
        if comic.sourceAccountID == nil, let path = comic.relativePath, !path.isEmpty {
            openedLibraryPath = path
            openedStoredOnDevice = comic.isStoredOnDevice
            openedID = comic.id
        }
        let new = TextReadingProgress(comic: comic, count: controller.book.positions.count,
                                      policy: policy, context: context)
        progress = new
        controller.onTurn = { position in
            new.record(position)
            if remotePosition == position { remotePosition = nil }
        }
        controller.open(position: new.open())
    }

    private func close() {
        progress?.flush()
        // The closure holds this view, which holds the controller.
        controller.onTurn = nil
        progress = nil
        guard policy.asksForReview, wasFinishedWhenOpened == false, comic.isFinished,
              !ParentalLock.shared.isLocked else { return }
        var prompter = ReviewPrompter()
        guard prompter.comicFinished() else { return }
        let requestReview = requestReview
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(700))
            guard !ParentalLock.shared.isLocked else { return }
            requestReview()
        }
    }

    private var nextComic: ComicEntity? {
        guard let index = libraryComics.firstIndex(where: { $0.objectID == comic.objectID }),
              libraryComics.indices.contains(index + 1) else { return nil }
        return libraryComics[index + 1]
    }

    private func exit() {
        #if os(macOS)
        dismissWindow()
        #else
        dismiss()
        #endif
    }

    /// See `ReaderContentView.handleOpenComicDeleted`.
    private func handleDeletion(_ note: Notification) {
        let isDeleted = [NSDeletedObjectsKey, NSInvalidatedObjectsKey].contains { key in
            (note.userInfo?[key] as? Set<NSManagedObject>)?.contains { $0.objectID == comic.objectID } == true
        }
        guard isDeleted, let survivor = ComicEntity.replacement(
            of: comic, id: openedID, libraryPath: openedLibraryPath, storedOnDevice: openedStoredOnDevice, in: context
        ) else { return }
        progress?.abandon()
        if policy.savesProgress, let local = progress?.local, local.date > (survivor.dateLastOpened ?? .distantPast) {
            survivor.lastReadPage = local.position
            survivor.dateLastOpened = local.date
            try? context.save()
            RemoteProgressSync.requestPush(survivor)
        }
        onHandOverToSurvivor(survivor)
    }
}
#endif
