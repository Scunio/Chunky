import SwiftUI

/// Three short screens shown once, on a first launch with an empty library: what Chunky is,
/// where comics can come from, and how it reads. Nothing about prices or accounts — there are
/// none to set up. Can be shown again from Settings › Informazioni.
#if !os(tvOS)
struct OnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0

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
            text: "Il lettore di fumetti per iPhone, iPad, Mac e Apple TV. Nessun account, nessuna pubblicità, nessun dato raccolto."
        ),
        Page(
            symbol: "tray.and.arrow.down.fill", tint: .blue,
            title: "Porta la tua collezione",
            text: "Aggiungi fumetti da File e iCloud Drive, dal computer via Wi-Fi, o collega un NAS (SMB, WebDAV) o un server OPDS. Con iCloud la libreria è la stessa su tutti i tuoi dispositivi.",
            chips: ["CBZ", "CBR", "CBT", "PDF", "EPUB"]
        ),
        Page(
            symbol: "book.pages.fill", tint: .pink,
            title: "Leggi a modo tuo",
            text: "Manga da destra a sinistra, doppia pagina automatica, zoom che resta tra le pagine, bordi ritagliati e pagine più nitide. Trovi tutto in Impostazioni."
        )
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if step < pages.count - 1 {
                    Button("Salta", action: finish)
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            }
            .frame(height: 44)
            .padding(.horizontal)

            Spacer(minLength: 12)
            pageView(pages[step])
                .id(step)
                .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)))
            Spacer(minLength: 12)

            HStack(spacing: 8) {
                ForEach(pages.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == step ? Color.primary : Color.secondary.opacity(0.35))
                        .frame(width: index == step ? 22 : 8, height: 8)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(Text("Pagina \(step + 1) di \(pages.count)"))
            .padding(.bottom, 20)

            Button(action: advance) {
                Label(step < pages.count - 1 ? "Continua" : "Inizia", systemImage: "arrow.right")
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
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .animation(.easeInOut(duration: 0.3), value: step)
        #if os(macOS)
        .frame(width: 520, height: 560)
        #endif
        .interactiveDismissDisabled()
    }

    private func pageView(_ page: Page) -> some View {
        VStack(spacing: 22) {
            ZStack {
                Circle()
                    .fill(page.tint.gradient.opacity(0.18))
                    .frame(width: 168, height: 168)
                Image(systemName: page.symbol)
                    .font(.system(size: 72, weight: .semibold))
                    .foregroundStyle(page.tint.gradient)
                    .accessibilityHidden(true)
            }
            Text(page.title)
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            Text(page.text)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460)
            if !page.chips.isEmpty {
                HStack(spacing: 8) {
                    ForEach(page.chips, id: \.self) { chip in
                        Text(verbatim: chip)
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.secondary.opacity(0.15)))
                    }
                }
            }
        }
        .padding(.horizontal, 28)
    }

    private func advance() {
        if step < pages.count - 1 {
            step += 1
        } else {
            finish()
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
