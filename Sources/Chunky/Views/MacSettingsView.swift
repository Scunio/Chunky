#if os(macOS)
import SwiftUI

/// macOS Preferences: category sidebar + detail panel, like System Settings.app
/// on macOS Ventura+, instead of the single long, navigable `Form` used by `SettingsView` (that
/// one stays for iOS, where it's the correct pattern). Each category shows all of its own content
/// with no further navigation: macOS's HIG doesn't call for a back button inside
/// Preferences.
///
/// We don't use an icon-based `TabView` (the "classic Preferences" style of Mail/Safari/Xcode):
/// when it's the direct content of `Settings`, macOS produces a fixed-size panel
/// that ignores `.windowResizability` — verified live, zooming and manually resizing had
/// no effect at all. The sidebar is a regular window, so it stays resizable.
struct MacSettingsView: View {
    private enum Category: String, CaseIterable, Identifiable {
        case pro, reading, navigation, imageQuality, appearance, language, library, trackers, parentalLock, diagnostics, info

        var id: String { rawValue }

        var title: String {
            switch self {
            case .pro: "Chunky Pro"
            case .trackers: AppLocalization.localizedString("Liste di lettura online", comment: "Settings category")
            case .reading: AppLocalization.localizedString("Lettura", comment: "Settings category")
            case .navigation: AppLocalization.localizedString("Navigazione", comment: "Settings category")
            case .appearance: AppLocalization.localizedString("Colori", comment: "Settings category")
            case .imageQuality: AppLocalization.localizedString("Qualità immagine", comment: "Settings category")
            case .parentalLock: AppLocalization.localizedString("Codice e protezione", comment: "Settings category")
            case .library: AppLocalization.localizedString("Libreria e sincronizzazione", comment: "Settings category")
            case .diagnostics: AppLocalization.localizedString("Diagnostica", comment: "Settings category")
            case .language: AppLocalization.localizedString("Lingua", comment: "Settings category")
            case .info: AppLocalization.localizedString("Informazioni", comment: "Settings category")
            }
        }

        var systemImage: String {
            switch self {
            case .pro: "star.circle"
            case .trackers: "checklist"
            case .reading: "book"
            case .navigation: "cursorarrow.click"
            case .appearance: "paintpalette"
            case .imageQuality: "wand.and.stars"
            case .parentalLock: "lock"
            case .library: "books.vertical"
            case .diagnostics: "stethoscope"
            case .language: "globe"
            case .info: "info.circle"
            }
        }
    }

    /// Sidebar groups, in display order: everyday reading first, support last — Diagnostica is a
    /// tool for when something goes wrong, not a preference among the others.
    private static var groups: [(title: String, categories: [Category])] {
        // Absent while Pro is not on sale.
        (ProStore.shared.isOnSale ? [("Chunky", [.pro])] : []) + standardGroups
    }

    private static let standardGroups: [(title: String, categories: [Category])] = [
        (AppLocalization.localizedString("Lettura", comment: "Settings group"), [.reading, .navigation, .imageQuality]),
        (AppLocalization.localizedString("Aspetto", comment: "Settings group"), [.appearance, .language]),
        (AppLocalization.localizedString("Libreria", comment: "Settings group"),
         TrackerConfiguration.isAvailable ? [.library, .trackers] : [.library]),
        (AppLocalization.localizedString("Privacy", comment: "Settings group"), [.parentalLock]),
        (AppLocalization.localizedString("Supporto", comment: "Settings group"), [.diagnostics, .info])
    ]

    @State private var selection: Category? = .reading

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(Self.groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.categories) { category in
                            Label(category.title, systemImage: category.systemImage)
                                .tag(category)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 220)
        } detail: {
            content(for: selection ?? .reading)
                .navigationTitle((selection ?? .reading).title)
                // Minimum width for the detail panel alone: without this, rows with
                // wide controls (e.g. "Accent color" with its ColorPicker) overflow
                // and get clipped by the column edge when the window is narrow
                // (verified live).
                .frame(minWidth: 420)
        }
        .navigationSplitViewStyle(.balanced)
        // The button to collapse the sidebar is generated by the system (by the NSSplitViewController
        // underneath NavigationSplitView), the exact same control as Mail/Notes/Finder — it isn't
        // removable with public APIs, and attempts to place something else next to it in the toolbar
        // (tried live) only made it more misaligned. We leave it: for a Mac user
        // it's a recognizable native element, not a flaw in this window.
        .frame(minWidth: 680, idealWidth: 760, minHeight: 460, idealHeight: 640)
    }

    @ViewBuilder
    private func content(for category: Category) -> some View {
        switch category {
        case .pro: ProView()
        case .trackers: NavigationStack { TrackerSettingsGate() }
        case .reading: ReadingSettingsTab()
        case .navigation: NavigationSettingsTab()
        case .appearance: ColorThemeView()
        case .imageQuality: ImageQualitySettingsTab(openPro: { selection = .pro })
        case .parentalLock: ParentalLockSettingsTab()
        case .library: LibrarySettingsTab()
        case .diagnostics: DiagnosticsSettingsTab()
        case .language: AppLanguageSettings()
        case .info: InfoSettingsTab()
        }
    }
}

private struct ReadingSettingsTab: View {
    @AppStorage("defaultReadingDirection") private var defaultReadingDirectionRawValue = ReadingDirection.leftToRight.rawValue
    @AppStorage("doublePageMode") private var isDoublePageEnabled = false
    @AppStorage("doublePageAutoMode") private var isDoublePageAutoMode = true
    @AppStorage(PageThumbnails.enabledKey) private var isPageThumbnailsEnabled = true
    @AppStorage("doublePageCoverAlone") private var isCoverAlone = true
    @AppStorage("singlePageZoomMode") private var singlePageZoomMode = PageZoomMode.fitPage
    @AppStorage("doublePageZoomMode") private var doublePageZoomMode = PageZoomMode.fitPage

    @Environment(\.managedObjectContext) private var context
    @State private var pendingDirection: ReadingDirection?

    private var defaultReadingDirection: Binding<ReadingDirection> {
        ReadingDirection.defaultBinding(rawValue: $defaultReadingDirectionRawValue, pending: $pendingDirection, context: context)
    }

    var body: some View {
        Form {
            Section(
                header: Text("Lettura"),
                footer: Text("La direzione predefinita si applica ai nuovi fumetti importati. Puoi comunque cambiarla per ogni fumetto dal lettore.")
            ) {
                Picker("Direzione predefinita", selection: defaultReadingDirection) {
                    ForEach(ReadingDirection.allCases) { direction in
                        Text(direction.label).tag(direction)
                    }
                }
                Picker("Pagine", selection: PageLayoutChoice.binding(autoMode: $isDoublePageAutoMode, doublePage: $isDoublePageEnabled)) {
                    ForEach(PageLayoutChoice.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                Toggle(isOn: $isCoverAlone) {
                    infoLabel("Copertina da sola", subtitle: "In doppia pagina, la prima pagina resta da sola.", info: nil)
                }
                Toggle("Miniature delle pagine", isOn: $isPageThumbnailsEnabled)
            }

            Section(
                header: Text("Zoom"),
                footer: Text("\"Adatta pagina\" mostra sempre l'intera pagina. \"Adatta larghezza\" scala alla larghezza dello schermo e rende la pagina scorrevole verticalmente se più alta dello schermo.")
            ) {
                Picker("Pagine singole", selection: $singlePageZoomMode) {
                    ForEach(PageZoomMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Picker("Pagine doppie", selection: $doublePageZoomMode) {
                    ForEach(PageZoomMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .modifier(ReadingDirectionApplyPrompt(pending: $pendingDirection))
    }
}

private struct NavigationSettingsTab: View {
    @AppStorage("tapPageTurnStyle") private var tapPageTurnStyle = TapPageTurnStyle.slide
    @AppStorage("swipePageTurnStyle") private var swipePageTurnStyle = TapPageTurnStyle.slide
    @AppStorage(EdgeTapBehavior.sharedActionKey) private var isTapToPanEnabled = false
    @AppStorage(EdgeTapBehavior.goesBackKey) private var tapEdgesGoBack = false
    @AppStorage("hotCornersEnabled") private var isHotCornersEnabled = false

    var body: some View {
        Form {
            Section(header: Text("Navigazione")) {
                // Mac wording (click, not tap/thumb), and no "one-handed mode": a thumb
                // affordance for phones that the Mac reader doesn't apply.
                Picker(selection: EdgeTapBehavior.binding(sharedAction: $isTapToPanEnabled, goesBack: $tapEdgesGoBack)) {
                    ForEach(EdgeTapBehavior.allCases) { Text($0.label).tag($0) }
                } label: {
                    infoLabel("Clic sui bordi", subtitle: "Avanti e indietro seguono il verso di lettura, anche nei manga.", info: nil, compact: true)
                }
                .disabled(tapPageTurnStyle == .disabled)
                Toggle(isOn: $isHotCornersEnabled) {
                    infoLabel("Angoli attivi", subtitle: "Fai clic in un angolo per uscire, aprire le impostazioni o passare alla doppia pagina.", info: nil)
                }
                .disabled(tapPageTurnStyle == .disabled)
                Picker("Cambio pagina al clic", selection: $tapPageTurnStyle) {
                    ForEach(TapPageTurnStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                Picker("Cambio pagina con scorrimento", selection: $swipePageTurnStyle) {
                    ForEach(TapPageTurnStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
            }

        }
        .formStyle(.grouped)
    }
}

private struct ImageQualitySettingsTab: View {
    let openPro: () -> Void
    @AppStorage("autoCropEnabled") private var isAutoCropEnabled = false
    @AppStorage("upscalingEnabled") private var isUpscalingEnabled = false
    @AppStorage("autoTintContrastEnabled") private var isAutoTintContrastEnabled = false

    var body: some View {
        Form {
            Section(
                header: Text("Qualità immagine")
            ) {
                Toggle(isOn: $isAutoCropEnabled) {
                    infoLabel("Ritaglia bordi bianchi", subtitle: "Toglie i margini bianchi per pagine più grandi.", info: nil)
                }
                ProGatedToggle(isOn: $isAutoTintContrastEnabled, openPro: openPro) {
                    infoLabel("Tinta e contrasto automatici", subtitle: "Ravviva le pagine ingiallite e l'inchiostro sbiadito.", info: nil)
                }
                ProGatedToggle(isOn: $isUpscalingEnabled, openPro: openPro) {
                    infoLabel("Upscaling pagine a bassa risoluzione", subtitle: "Pagine piccole più nitide, con un filtro di qualità.", info: nil)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ParentalLockSettingsTab: View {
    var body: some View {
        Form {
            ParentalLockSections()
        }
        .formStyle(.grouped)
    }
}

private struct LibrarySettingsTab: View {
    // Default on, matching `ChunkyApp.init` on macOS (Time Machine included by default).
    @AppStorage("includeInBackup") private var isIncludedInBackup = true
    /// Which iCloud Drive folder the library syncs (moved here from the Accounts window).
    @State private var isICloudFolderPresented = false

    var body: some View {
        Form {
            Section(
                footer: Text("Se disattivato, la cartella dei fumetti viene esclusa dai backup, Time Machine compreso — utile per risparmiare spazio se hai già una copia altrove.")
            ) {
                Toggle("Includi fumetti nel backup", isOn: Binding(
                    get: { isIncludedInBackup },
                    set: { newValue in
                        isIncludedInBackup = newValue
                        LibraryStorage.setExcludedFromBackup(!newValue)
                    }
                ))
                // Without iCloud the library folder lives in the sandbox container
                // (~/Library/Containers/com.scunio.Chunky/...), which nobody finds on their own in
                // Finder: a direct way to get there, instead of leaving it hidden.
                Button("Mostra la cartella della libreria nel Finder") {
                    RevealInFinder.reveal(LibraryStorage.storesNewComicsOnDevice ? LibraryStorage.deviceRootURL : LibraryStorage.rootFolderURL())
                }
            }
            LibraryLocationSection()
            Section {
                Button("Cartella iCloud Drive…") { isICloudFolderPresented = true }
            }
            ICloudStatusSections()
            RebuildLibrarySection()
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isICloudFolderPresented) {
            NavigationStack {
                ICloudSyncFolderView().toolbarDoneButton { isICloudFolderPresented = false }
            }
            .frame(minWidth: 480, minHeight: 360)
        }
    }
}

private struct DiagnosticsSettingsTab: View {
    var body: some View {
        // Its own panel, not placed alongside other sections in "Libreria": the log's
        // fixed-height ScrollView stopped respecting its own limit when it shared the
        // Form with other sections imported from elsewhere (verified live — the log text
        // expanded without containment). Here it exactly replicates the structure of
        // `DiagnosticsView`, the only one confirmed to work well.
        Form {
            DiagnosticsSections()
        }
        .formStyle(.grouped)
    }
}

private struct InfoSettingsTab: View {
    @State private var isShowingAcknowledgements = false
    @State private var isShowingOnboarding = false
    @State private var isShowingStats = false
    @AppStorage(ReviewPrompter.enabledKey) private var isAskingForReviews = true

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Versione")
                    Spacer()
                    Text(appVersion)
                        .foregroundColor(.secondary)
                }
                Button("Licenze open source…") {
                    isShowingAcknowledgements = true
                }
                Button("Mostra il benvenuto") { isShowingOnboarding = true }
                Button("Statistiche di lettura…") { isShowingStats = true }
            }
            Section(footer: Text("Dopo aver finito un fumetto, Chunky può chiederti ogni tanto una valutazione. Disattiva per non ricevere più queste richieste.")) {
                Button(action: ToolsPanelView.sendFeedbackEmail) {
                    Label("Feedback / Segnala un problema", systemImage: "envelope")
                }
                Link(destination: ReviewPrompter.writeReviewURL) {
                    Label("Lascia una recensione", systemImage: "star")
                }
                Toggle("Chiedi una valutazione", isOn: $isAskingForReviews)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $isShowingOnboarding) { OnboardingView() }
        .sheet(isPresented: $isShowingStats) {
            NavigationStack {
                ReadingStatsGate()
                    .toolbarDoneButton { isShowingStats = false }
            }
            .frame(minWidth: 460, minHeight: 560)
        }
        .sheet(isPresented: $isShowingAcknowledgements) {
            NavigationStack {
                AcknowledgementsView()
                    .toolbarDoneButton { isShowingAcknowledgements = false }
            }
            .frame(minWidth: 420, minHeight: 480)
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

#Preview {
    MacSettingsView()
}
#endif
