import SwiftUI

/// Transition style for the page change, used both for "Tap page-turn" and for "Swipe
/// page-turn" (same options for both). With "Scroll" the swipe uses `TabView(.page)`'s
/// native pager on iOS (follows the finger); the other options switch to a manually
/// managed pager — see the note in ReaderView.
enum TapPageTurnStyle: String, CaseIterable, Identifiable {
    case disabled
    case slide
    case immediate
    case fade

    var id: String { rawValue }

    var label: String {
        switch self {
        case .disabled: AppLocalization.localizedString("Disattivato", comment: "Page turn animation")
        case .slide: AppLocalization.localizedString("Scorrimento", comment: "Page turn animation")
        case .immediate: AppLocalization.localizedString("Immediato", comment: "Page turn animation")
        case .fade: AppLocalization.localizedString("Dissolvenza", comment: "Page turn animation")
        }
    }
}

/// How the page is fitted to the screen. "Fit page" shows the whole page; "Fit width" scales
/// to the screen's width, making the page scrollable vertically if it's taller than the screen.
/// A stored "auto" from earlier versions (it behaved exactly like "Fit page") no longer
/// decodes, so `@AppStorage` falls back to the `.fitPage` default.
enum PageZoomMode: String, CaseIterable, Identifiable {
    case fitPage
    case fitWidth

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fitPage: AppLocalization.localizedString("Adatta pagina", comment: "Page zoom mode")
        case .fitWidth: AppLocalization.localizedString("Adatta larghezza", comment: "Page zoom mode")
        }
    }
}

/// The reader's page layout, as the settings show it: the same three states the reader's own
/// button cycles through, stored in the two keys the reader reads (`doublePageAutoMode`,
/// `doublePageMode`). A plain "double page by default" toggle only set the second key, which
/// "Automatico" (the default) ignores.
enum PageLayoutChoice: String, CaseIterable, Identifiable {
    case automatic, single, double

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: AppLocalization.localizedString("Automatico", comment: "Page layout")
        case .single: AppLocalization.localizedString("Pagina singola", comment: "Page layout")
        case .double: AppLocalization.localizedString("Doppia pagina", comment: "Page layout")
        }
    }

    static func binding(autoMode: Binding<Bool>, doublePage: Binding<Bool>) -> Binding<PageLayoutChoice> {
        Binding(
            get: { autoMode.wrappedValue ? .automatic : (doublePage.wrappedValue ? .double : .single) },
            set: { choice in
                autoMode.wrappedValue = choice == .automatic
                if choice != .automatic { doublePage.wrappedValue = choice == .double }
            }
        )
    }
}

/// "ⓘ" icon with a pop-up explanation.
struct InfoButton: View {
    let text: LocalizedStringKey
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented = true
        } label: {
            Image(systemName: "info.circle")
                .foregroundColor(.secondary)
        }
        .buttonStyle(.plain)
        .platformPopover(isPresented: $isPresented) {
            infoText.presentationCompactAdaptation(.popover)
        }
    }

    private var infoText: some View {
        Text(text)
            .font(.footnote)
            .multilineTextAlignment(.leading)
            // The fixed width must be given to the Text *before* the padding: without a
            // concrete width the popover proposes an ambiguous size and the computed height
            // truncates the last lines.
            .frame(width: 260, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding()
    }
}

/// `compact: true` omits the trailing Spacer: use it for a Picker's label, where SwiftUI
/// already adds the current value and the little arrow after the whole label on its own —
/// a Spacer here would make it expand awkwardly instead of staying compact next to the title.
/// `subtitle`: one short line always visible under the title, for options whose name alone
/// doesn't say what they do. `info`: the ⓘ, only when there's detail the subtitle can't hold —
/// an ⓘ that repeats the subtitle is just one more icon to tap for nothing.
func infoLabel(_ title: LocalizedStringKey, subtitle: LocalizedStringKey? = nil, info: LocalizedStringKey?, compact: Bool = false) -> some View {
    HStack(spacing: compact ? 4 : nil) {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            if let subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if !compact { Spacer() }
        if let info { InfoButton(text: info) }
    }
}

@available(*, deprecated, renamed: "infoLabel")
func labelWithInfo(_ title: LocalizedStringKey, info: LocalizedStringKey, compact: Bool = false) -> some View {
    infoLabel(title, info: info, compact: compact)
}

/// The sub-pages of Settings on iPhone/iPad.
enum SettingsPage {
    case root, reading, controls, appearance, library
}

struct SettingsView: View {
    var page: SettingsPage = .root
    // Read only so the view re-evaluates after an in-app language change: UIKit caches the
    // navigation title of the root otherwise.
    @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.system.rawValue
    @AppStorage(PageThumbnails.enabledKey) private var isPageThumbnailsEnabled = true
    @AppStorage(CoverTint.enabledKey) private var isCoverTintEnabled = true
    @AppStorage(LibraryGroupStyle.storageKey) private var groupStyleRaw = LibraryGroupStyle.grid.rawValue
    @AppStorage(LibraryHeaderCardStyle.storageKey) private var headerCardStyleRaw = LibraryHeaderCardStyle.classic.rawValue
    @AppStorage(ReaderLayoutKeys.keepsPagesClearOfCamera) private var keepsPagesClearOfCamera = true
    #if os(iOS)
    @AppStorage(WidePageMode.key) private var widePageMode = WidePageMode.whole
    #endif
    @AppStorage("defaultReadingDirection") private var defaultReadingDirectionRawValue = ReadingDirection.leftToRight.rawValue
    @AppStorage("doublePageMode") private var isDoublePageEnabled = false
    @AppStorage("doublePageAutoMode") private var isDoublePageAutoMode = true
    @AppStorage("doublePageCoverAlone") private var isCoverAlone = true
    @AppStorage("tapPageTurnStyle") private var tapPageTurnStyle = TapPageTurnStyle.slide
    @AppStorage("swipePageTurnStyle") private var swipePageTurnStyle = TapPageTurnStyle.slide
    @AppStorage("fadeTransitionDuration") private var fadeTransitionDuration = 0.25
    @AppStorage(EdgeTapBehavior.sharedActionKey) private var isTapToPanEnabled = false
    @AppStorage(EdgeTapBehavior.goesBackKey) private var tapEdgesGoBack = false
    @AppStorage("hotCornersEnabled") private var isHotCornersEnabled = false
    @AppStorage("autoCropEnabled") private var isAutoCropEnabled = false
    @AppStorage("upscalingEnabled") private var isUpscalingEnabled = false
    @AppStorage("autoTintContrastEnabled") private var isAutoTintContrastEnabled = false
    @AppStorage("twoFingerBrightnessEnabled") private var isTwoFingerBrightnessEnabled = true
    @AppStorage(ReviewPrompter.enabledKey) private var isAskingForReviews = true
    @AppStorage("singlePageZoomMode") private var singlePageZoomMode = PageZoomMode.fitPage
    #if os(iOS)
    @AppStorage(ZoomLock.enabledKey) private var isZoomLockEnabled = false
    @AppStorage("verticalScrollEnabled") private var isVerticalScrollEnabled = false
    #endif
    @AppStorage("doublePageZoomMode") private var doublePageZoomMode = PageZoomMode.fitPage
    #if os(macOS)
    @AppStorage("includeInBackup") private var isIncludedInBackup = true
    #endif

    @ObservedObject private var pro = ProStore.shared
    @Environment(\.managedObjectContext) private var context
    @State private var pendingDirection: ReadingDirection?
    @State private var isShowingOnboarding = false

    private var defaultReadingDirection: Binding<ReadingDirection> {
        ReadingDirection.defaultBinding(rawValue: $defaultReadingDirectionRawValue, pending: $pendingDirection, context: context)
    }

    var body: some View {
        content
        #if os(macOS)
        // Without an explicit style, a Form pushed into a NavigationStack (not root) on
        // macOS falls back to a flat list with no grouped backgrounds — verified live,
        // completely different look from the same Form shown as the root.
        .formStyle(.grouped)
        // A `maxHeight` here would clip the excess content with no scrolling (verified:
        // that's exactly what happened). Just a width limit, and the window — made
        // resizable in ChunkyApp.swift — can open shorter and let the Form scroll on its
        // own, like any other scrollable list/form.
        .frame(maxWidth: 600)
        #endif
        .modifier(ReadingDirectionApplyPrompt(pending: $pendingDirection))
        #if !os(tvOS)
        .sheet(isPresented: $isShowingOnboarding) { OnboardingView() }
        #endif
    }

    @ViewBuilder
    private var content: some View {
        #if os(iOS)
        // iPhone/iPad: a short first page that leads to one page per topic (like the Mac's
        // sidebar categories), instead of fifteen sections in one scroll.
        switch page {
        case .root:
            Form {
                proSection
                statsSection
                Section {
                    NavigationLink(destination: SettingsView(page: .reading)) {
                        Label("Lettura", systemImage: "book")
                    }
                    NavigationLink(destination: SettingsView(page: .controls)) {
                        Label("Controlli", systemImage: "hand.tap")
                    }
                    NavigationLink(destination: SettingsView(page: .appearance)) {
                        Label("Aspetto", systemImage: "paintpalette")
                    }
                    NavigationLink(destination: SettingsView(page: .library)) {
                        Label("Libreria e sincronizzazione", systemImage: "books.vertical")
                    }
                }
                Section {
                    NavigationLink(destination: ParentalLockSettingsView()) {
                        Label("Codice e protezione", systemImage: "lock")
                    }
                    NavigationLink(destination: AppLanguageSettings()) {
                        Label("Lingua", systemImage: "globe")
                    }
                }
                supportSection
                infoSection
            }
            .navigationTitle(AppLocalization.localizedString("Impostazioni", comment: "Settings title"))
        case .reading:
            Form { readingSections }.navigationTitle("Lettura")
        case .controls:
            Form { controlsSection }.navigationTitle("Controlli")
        case .appearance:
            Form { appearanceSections }.navigationTitle("Aspetto")
        case .library:
            Form { librarySections }.navigationTitle("Libreria e sincronizzazione")
        }
        #else
        Form {
            statsSection
            readingSections
            controlsSection
            appearanceSections
            privacyAndAppearanceSection
            librarySections
            supportSection
            infoSection
        }
        .navigationTitle(AppLocalization.localizedString("Impostazioni", comment: "Settings title"))
        #endif
    }

    // MARK: - Sections (one long Form on Mac/tvOS, sub-pages on iPhone/iPad)

    #if os(iOS)
    /// Absent while Pro is not on sale.
    @ViewBuilder private var proSection: some View {
        if ProStore.shared.isOnSale {
            Section {
                NavigationLink(destination: ProView()) { ProSettingsLabel() }
                    .accessibilityIdentifier("settings.pro")
            }
        }
    }
    #endif

    @ViewBuilder private var statsSection: some View {
        #if !os(tvOS)
        Section {
            NavigationLink(destination: ReadingStatsGate()) {
                HStack {
                    Label("Statistiche di lettura", systemImage: "flame")
                    if !StatisticsGate.isShown(isPro: pro.isPro) {
                        Spacer()
                        ProBadge()
                    }
                }
            }
            .accessibilityIdentifier("settings.stats")
        }
        if TrackerConfiguration.isAvailable {
            Section {
                NavigationLink(destination: TrackerSettingsGate()) { TrackerSettingsLabel() }
                    .accessibilityIdentifier("settings.trackers")
            }
        }
        #endif
    }

    @ViewBuilder private var readingSections: some View {
        Section(
            // The header names the choice, so the inline picker needs no title row of its own.
            header: Text(page == .reading ? "Direzione predefinita" : "Lettura"),
            footer: Text("La direzione predefinita si applica ai nuovi fumetti importati. Puoi comunque cambiarla per ogni fumetto dal lettore.")
        ) {
            Picker("Direzione predefinita", selection: defaultReadingDirection) {
                ForEach(ReadingDirection.allCases) { direction in
                    Text(direction.label).tag(direction)
                }
            }
            #if os(iOS)
            .pickerStyle(.inline)
            .labelsHidden()
            #endif
        }

        // Own section so the reading-direction footer above sits right under the
        // direction picker it explains, not under "Copertina da sola".
        Section(footer: Text("Valgono per tutti i fumetti, tranne quelli in cui le hai cambiate dal lettore.")) {
            Picker("Layout pagine", selection: PageLayoutChoice.binding(autoMode: $isDoublePageAutoMode, doublePage: $isDoublePageEnabled)) {
                ForEach(PageLayoutChoice.allCases) { choice in
                    Text(choice.label).tag(choice)
                }
            }
            #if os(iOS)
            Picker("Pagine doppie in verticale", selection: $widePageMode) {
                Text("Intera").tag(WidePageMode.whole)
                Text("Ruota").tag(WidePageMode.rotate)
                Text("Dividi").tag(WidePageMode.split)
            }
            Toggle(isOn: $isVerticalScrollEnabled) {
                infoLabel("Scorrimento verticale", subtitle: "Le pagine una sotto l'altra, da scorrere come un webtoon.", info: nil)
            }
            #endif
            #if os(iOS)
            Toggle(isOn: $keepsPagesClearOfCamera) {
                infoLabel("Pagine lontane dalla fotocamera", subtitle: "In orizzontale e sullo schermo esterno di iPhone Duo, le pagine non finiscono sotto la fotocamera.", info: nil)
            }
            #endif
            Toggle(isOn: $isCoverAlone) {
                #if os(iOS)
                infoLabel("Copertina da sola", subtitle: "In doppia pagina, la prima pagina resta da sola. È il valore di partenza: ogni fumetto può cambiarlo da Aspetto, nel lettore.", info: nil)
                #else
                infoLabel("Copertina da sola", subtitle: "In doppia pagina, la prima pagina resta da sola.", info: nil)
                #endif
            }
        }
        #if os(iOS)
        Section(footer: Text("Tocca il numero di pagina nel lettore per scorrere le miniature.")) {
            Toggle("Miniature delle pagine", isOn: $isPageThumbnailsEnabled)
        }
        #endif

        Section(
            header: Text("Zoom"),
            footer: Text("\"Adatta pagina\" mostra sempre l'intera pagina. \"Adatta larghezza\" scala alla larghezza dello schermo e rende la pagina scorrevole verticalmente se più alta dello schermo.")
        ) {
            Picker("Pagine singole", selection: $singlePageZoomMode) {
                ForEach(PageZoomMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            #if os(iOS)
            Toggle(isOn: $isZoomLockEnabled) {
                infoLabel("Mantieni lo zoom", subtitle: "Cambiando pagina lo zoom resta uguale, partendo dall'inizio della pagina, finché chiudi il fumetto.", info: nil)
            }
            #endif
            #if os(macOS)
            // iPhone/iPad zoom a double spread as one pair (`SpreadPairView`), always
            // fitted to the screen: a "Fit width" choice for it would do nothing there.
            Picker("Pagine doppie", selection: $doublePageZoomMode) {
                ForEach(PageZoomMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            #endif
        }

        // Short labels under their own header: "Cambio pagina con scorrimento" was too long
        // for an iPhone row, and the Form pushed its value onto a second line.
        Section(header: Text("Cambio pagina")) {
            Picker("Al tocco", selection: $tapPageTurnStyle) {
                ForEach(TapPageTurnStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            Picker("Con lo scorrimento", selection: $swipePageTurnStyle) {
                ForEach(TapPageTurnStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            #if os(iOS)
            // Only affects the iOS pager's cross-dissolve (`PageCollectionPager`):
            // macOS's `.fade` still uses the plain SwiftUI `.opacity` transition, so
            // the slider stays off there rather than sitting next to a control with no
            // visible effect.
            if tapPageTurnStyle == .fade || swipePageTurnStyle == .fade {
                VStack(alignment: .leading) {
                    Text("Velocità dissolvenza")
                    HStack {
                        Text("Veloce").font(.caption).foregroundStyle(.secondary)
                        Slider(value: $fadeTransitionDuration, in: 0.1...0.6)
                        Text("Lenta").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            #endif
        }
    }

    @ViewBuilder private var controlsSection: some View {
        Section(
            header: Text("Navigazione"),
            footer: Text("Avanti e indietro seguono il verso di lettura, anche nei manga.")
        ) {
            // One choice instead of a toggle plus the old unlabelled arrow under the page
            // number that flipped it: both edges forward, both back, or one each.
            Picker(selection: EdgeTapBehavior.binding(sharedAction: $isTapToPanEnabled, goesBack: $tapEdgesGoBack)) {
                ForEach(EdgeTapBehavior.allCases) { Text($0.label).tag($0) }
            } label: {
                // A plain label: a subtitle here pushed the picker's value onto its own line.
                Text("Tocco sui bordi")
            }
            .disabled(tapPageTurnStyle == .disabled)
            Toggle(isOn: $isHotCornersEnabled) {
                infoLabel("Angoli attivi", subtitle: "Tocca un angolo per uscire, aprire gli strumenti o passare alla doppia pagina.", info: nil)
            }
            .disabled(tapPageTurnStyle == .disabled)
            #if os(iOS)
            Toggle(isOn: $isTwoFingerBrightnessEnabled) {
                infoLabel("Luminosità con due dita", subtitle: "Trascina su e giù con due dita mentre leggi.", info: nil)
            }
            #endif
        }
    }

    @ViewBuilder private var appearanceSections: some View {
        Section {
            NavigationLink("Colori e sfondo pagina", destination: ColorThemeView())
            #if os(iOS)
            NavigationLink("Icona dell'app", destination: AppIconView())
            Toggle(isOn: $isCoverTintEnabled) {
                infoLabel("Colori dalla copertina", subtitle: "I controlli del lettore prendono il colore della copertina.", info: nil)
            }
            #endif
        }

        Section(
            header: Text("Qualità immagine")
        ) {
            Toggle(isOn: $isAutoCropEnabled) {
                infoLabel("Ritaglia bordi bianchi", subtitle: "Toglie i margini bianchi per pagine più grandi.", info: nil)
            }
            ProGatedToggle(isOn: $isAutoTintContrastEnabled) {
                infoLabel("Tinta e contrasto automatici", subtitle: "Ravviva le pagine ingiallite e l'inchiostro sbiadito.", info: nil)
            }
            ProGatedToggle(isOn: $isUpscalingEnabled) {
                infoLabel("Upscaling pagine a bassa risoluzione", subtitle: "Pagine piccole più nitide, con un filtro di qualità.", info: nil)
            }
        }
    }

    private var groupsFooter: Text {
        #if os(iOS)
        Text("Come si presentano serie e cartelle quando la libreria è raggruppata, e quale scheda compare in cima.")
        #else
        Text("Come si presentano le serie e le cartelle quando la libreria è raggruppata.")
        #endif
    }

    @ViewBuilder private var librarySections: some View {
        #if !os(tvOS)
        LibraryLocationSection()

        Section(footer: groupsFooter) {
            Picker("Gruppi", selection: $groupStyleRaw) {
                ForEach(LibraryGroupStyle.allCases) { style in
                    Text(style.label).tag(style.rawValue)
                }
            }
            #if os(iOS)
            Picker("Scheda in alto", selection: $headerCardStyleRaw) {
                ForEach(LibraryHeaderCardStyle.allCases) { style in
                    style.pickerTitle(isPro: pro.isPro).tag(style.rawValue)
                }
            }
            #endif
        }
        #endif

        Section(header: Text(page == .library ? "iCloud" : "Libreria e sincronizzazione")) {
            NavigationLink("Stato iCloud", destination: ICloudStatusView())
            // Moved here from the Accounts screen: which iCloud Drive folder the library
            // syncs is a library setting, not a server.
            NavigationLink("Cartella iCloud Drive", destination: ICloudSyncFolderView())
            #if os(macOS)
            // Without iCloud the library folder lives inside the sandbox container
            // (~/Library/Containers/com.scunio.Chunky/...), which nobody finds on their
            // own in the Finder: a direct way to get there, instead of leaving it hidden.
            Button("Mostra la cartella della libreria nel Finder") {
                RevealInFinder.reveal(LibraryStorage.storesNewComicsOnDevice ? LibraryStorage.deviceRootURL : LibraryStorage.rootFolderURL())
            }
            // Time Machine: on iPhone/iPad the library sits in iCloud Drive, which the
            // device backup never includes anyway, so the toggle is Mac-only.
            Toggle("Includi fumetti nel backup", isOn: Binding(
                get: { isIncludedInBackup },
                set: { newValue in
                    isIncludedInBackup = newValue
                    LibraryStorage.setExcludedFromBackup(!newValue)
                }
            ))
            #endif
        }

        RebuildLibrarySection()
    }

    @ViewBuilder private var privacyAndAppearanceSection: some View {
        Section(header: Text("Aspetto")) {
            NavigationLink("Colori", destination: ColorThemeView())
            NavigationLink("Lingua", destination: AppLanguageSettings())
        }

        Section(header: Text("Privacy")) {
            NavigationLink("Codice e protezione", destination: ParentalLockSettingsView())
        }
    }

    @ViewBuilder private var supportSection: some View {
        // Support: for when something goes wrong, so after everything else.
        Section(
            header: Text("Supporto")
        ) {
            // Rows in the text color with an icon each, like the rows above (links in blue
            // looked like a web page).
            NavigationLink(destination: DiagnosticsView()) {
                Label("Diagnostica", systemImage: "stethoscope")
            }
            Button(action: ToolsPanelView.sendFeedbackEmail) {
                Label("Invia un feedback", systemImage: "envelope")
                    .foregroundStyle(.primary)
            }
            #if !os(tvOS)
            Link(destination: ReviewPrompter.writeReviewURL) {
                Label("Lascia una recensione", systemImage: "star")
                    .foregroundStyle(.primary)
            }
            #endif
        }
        #if !os(tvOS)
        // A setting, not a link: its own section, with its explanation.
        Section(footer: Text("Dopo aver finito un fumetto, Chunky può chiederti ogni tanto una valutazione. Disattiva per non ricevere più queste richieste.")) {
            Toggle("Chiedi una valutazione", isOn: $isAskingForReviews)
        }
        #endif
    }

    @ViewBuilder private var infoSection: some View {
        Section(header: Text("Informazioni")) {
            HStack {
                Text("Versione")
                Spacer()
                Text(appVersion)
                    .foregroundColor(.secondary)
            }
            NavigationLink("Licenze open source", destination: AcknowledgementsView())
            #if !os(tvOS)
            Button("Mostra il benvenuto") { isShowingOnboarding = true }
            #endif
        }
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

extension EdgeTapBehavior {
    /// One picker over the two stored flags.
    static func binding(sharedAction: Binding<Bool>, goesBack: Binding<Bool>) -> Binding<EdgeTapBehavior> {
        Binding(
            get: { EdgeTapBehavior(sharedAction: sharedAction.wrappedValue, goesBack: goesBack.wrappedValue) },
            set: { behavior in
                sharedAction.wrappedValue = behavior.sharedAction
                goesBack.wrappedValue = behavior.goesBack
            }
        )
    }
}

/// Settings as a sheet of its own (opened from the library toolbar), with its own "Fatto".
struct SettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SettingsView()
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        SheetCloseButton { dismiss() }
                    }
                }
        }
        .sheetSized()
    }
}

#Preview {
    SettingsView()
        .environmentObject(LibraryViewModel())
}
