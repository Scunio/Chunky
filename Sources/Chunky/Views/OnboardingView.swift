import SwiftUI

/// Three short screens shown once, on a first launch with an empty library: what Chunky is,
/// where comics can come from, and how it reads. Nothing about prices or accounts — there are
/// none to set up. Can be shown again from Settings › Informazioni.
#if !os(tvOS)
struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    #endif
    @State private var step = 0
    @AccessibilityFocusState private var focusedTitle: Int?
    #if os(macOS)
    @FocusState private var isPagerFocused: Bool
    #endif

    private struct Page {
        let symbol: String
        let tint: Color
        let title: LocalizedStringKey
        let text: LocalizedStringKey
        var chips: [String] = []
    }

    private let pages: [Page] = [
        Page(
            symbol: "books.vertical.fill", tint: .orange,
            title: "Benvenuto in Chunky",
            text: "Il lettore di fumetti per iPhone, iPad, Mac e Apple TV. Nessun account da creare, nessuna pubblicità, nessun dato raccolto."
        ),
        Page(
            symbol: "tray.and.arrow.down.fill", tint: .blue,
            title: "Porta la tua collezione",
            text: "Importa da File e iCloud Drive o dal computer via Wi-Fi. Collega un NAS (SMB, WebDAV), Komga, Jellyfin o un server OPDS, oppure leggi una cartella senza copiarla. Con iCloud la libreria è la stessa su tutti i tuoi dispositivi.",
            chips: ["CBZ", "CBR", "CB7", "CBT", "PDF", "EPUB"]
        ),
        Page(
            symbol: "book.pages.fill", tint: .pink,
            title: "Leggi a modo tuo",
            text: "Manga da destra a sinistra, doppia pagina automatica e zoom che resta tra le pagine. Ritaglia i bordi, rendi le pagine più nitide e scegli le impostazioni per ogni fumetto. Trovi tutto in Impostazioni."
        )
    ]

    private var isLastPage: Bool { step == pages.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            pager
            controls
        }
        .background(alignment: .top) {
            LinearGradient(colors: [pages[step].tint.opacity(0.14), .clear], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.3), value: step)
        }
        #if os(macOS)
        .focusable()
        .focusEffectDisabled()
        .focused($isPagerFocused)
        .onAppear { isPagerFocused = true }
        .onKeyPress(.leftArrow) { go(to: step - 1); return .handled }
        .onKeyPress(.rightArrow) { go(to: step + 1); return .handled }
        .frame(width: 520, height: 560)
        #endif
        .onChange(of: step) { _, new in focusedTitle = new }
        .interactiveDismissDisabled()
    }

    @ViewBuilder
    private var pager: some View {
        #if os(macOS)
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ForEach(pages.indices, id: \.self) { index in
                    pageView(pages[index], index: index)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .accessibilityHidden(index != step)
                        .allowsHitTesting(index == step)
                }
            }
            .offset(x: -CGFloat(step) * proxy.size.width)
        }
        .clipped()
        #else
        TabView(selection: $step) {
            ForEach(pages.indices, id: \.self) { index in
                pageView(pages[index], index: index).tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        #endif
    }

    private var controls: some View {
        VStack(spacing: 0) {
            dots
            Spacer().frame(height: 12)
            Button(action: advance) {
                Label(isLastPage ? "Inizia" : "Continua", systemImage: "arrow.right")
                    .labelStyle(TrailingIconLabelStyle())
                    .font(.headline)
                    .frame(maxWidth: 420)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(pages[step].tint)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            Spacer().frame(height: 4)
            Button("Salta", action: finish)
                .buttonStyle(.borderless)
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .keyboardShortcut(.cancelAction)
                .opacity(isLastPage ? 0 : 1)
                .disabled(isLastPage)
                .accessibilityHidden(isLastPage)
        }
        .padding(.horizontal, 24)
        #if os(macOS)
        .padding(.bottom, 20)
        #else
        .padding(.bottom, 12)
        #endif
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: step)
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(pages.indices, id: \.self) { index in
                Button {
                    go(to: index)
                } label: {
                    Capsule()
                        .fill(index == step ? pages[step].tint : Color.secondary.opacity(0.35))
                        .frame(width: index == step ? 22 : 8, height: 8)
                        .frame(width: 30, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(macOS)
                .focusable(false)
                #endif
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Pagina \(step + 1) di \(pages.count)"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: go(to: step + 1)
            case .decrement: go(to: step - 1)
            @unknown default: break
            }
        }
    }

    private var compactIcon: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
        #else
        dynamicTypeSize.isAccessibilitySize
        #endif
    }

    private func pageView(_ page: Page, index: Int) -> some View {
        GeometryReader { proxy in
            ScrollView(.vertical) {
                VStack(spacing: 20) {
                    ZStack {
                        Circle()
                            .fill(page.tint.gradient.opacity(0.18))
                            .frame(width: compactIcon ? 112 : 168, height: compactIcon ? 112 : 168)
                        Image(systemName: page.symbol)
                            .font(.system(size: compactIcon ? 48 : 72, weight: .semibold))
                            .foregroundStyle(page.tint.gradient)
                            .accessibilityHidden(true)
                    }
                    Text(page.title)
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($focusedTitle, equals: index)
                    Text(page.text)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 460)
                    if !page.chips.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                ForEach(page.chips, id: \.self) { chip in
                                    Text(verbatim: chip)
                                        .font(.caption.weight(.bold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                                }
                            }
                            Text(verbatim: page.chips.joined(separator: " · "))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.automatic)
        }
    }

    private func go(to index: Int) {
        let target = min(max(index, 0), pages.count - 1)
        guard target != step else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { step = target }
    }

    private func advance() {
        if isLastPage {
            finish()
        } else {
            go(to: step + 1)
        }
    }

    private func finish() {
        OnboardingGate.markSeen()
        dismiss()
    }
}

private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.title
            configuration.icon
        }
    }
}

/// Shows `OnboardingView` once: on a launch where it was never seen and the library is still
/// empty after loading. Someone updating with comics already in the library never sees it.
struct OnboardingPresenter: ViewModifier {
    let isLibraryEmpty: Bool
    @State private var isPresented = false
    @State private var didDecide = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) { OnboardingView() }
            .task {
                guard !didDecide else { return }
                didDecide = true
                guard OnboardingGate.shouldOffer else { return }
                // The first fetch can be empty for a moment while the store loads: decide
                // once it has had time to fill.
                try? await Task.sleep(for: .seconds(1.2))
                if isLibraryEmpty, OnboardingGate.shouldOffer {
                    isPresented = true
                } else {
                    OnboardingGate.markSeen()
                }
            }
    }
}
#endif

enum OnboardingGate {
    static let seenKey = "onboardingSeen"

    /// Never during UI tests (it would cover the library they drive).
    static var shouldOffer: Bool {
        !UserDefaults.standard.bool(forKey: seenKey) && !CommandLine.arguments.contains("--uitesting")
    }

    static func markSeen() {
        UserDefaults.standard.set(true, forKey: seenKey)
    }
}
