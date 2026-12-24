import SwiftUI

/// Floating reader cards: "Go to page", end-of-comic "continue with…" confirmation and the
/// remote-progress banner. Split out of ReaderView.swift to keep `ReaderContentView`'s
/// body under SwiftLint's `type_body_length`.
extension ReaderContentView {
    /// Card to jump directly to a specific page, opened from the header's "..." menu.
    /// `.card`'s tvOS focus halo is sized by the system, not by a button's own background/corner
    /// radius — with a plain style it still draws a halo that can bleed into a tightly-spaced
    /// sibling. Shared by `pageJumpCard` and `nextComicConfirmation`, whose "Annulla"/conferma
    /// button pairs are the same shape.
    private var readerCardButtonSpacing: CGFloat {
        #if os(tvOS)
        24
        #else
        12
        #endif
    }

    func pageJumpCard(provider: ComicPageProvider) -> some View {
        VStack(spacing: 16) {
            Text("Vai a pagina")
                .font(.headline)
                .foregroundColor(.white)

            // `Stepper` doesn't exist on tvOS: two plain buttons do the same job there.
            #if os(tvOS)
            // ±10 next to ±1: one press per page made a 200-page comic practically
            // unjumpable with the remote.
            HStack(spacing: 20) {
                Button(action: { jumpPageNumber = max(1, jumpPageNumber - 10) }) {
                    Text("-10")
                }
                .accessibilityLabel(Text("Indietro di 10 pagine"))
                .focused($readerFocus, equals: .dialogStep(-10))
                Button(action: { jumpPageNumber = max(1, jumpPageNumber - 1) }) {
                    Image(systemName: "minus.circle")
                }
                .accessibilityLabel(Text("Pagina precedente"))
                .focused($readerFocus, equals: .dialogStep(-1))
                Text("Pagina \(jumpPageNumber) di \(provider.pageCount)")
                    .foregroundColor(.white)
                    .monospacedDigit()
                Button(action: { jumpPageNumber = min(max(provider.pageCount, 1), jumpPageNumber + 1) }) {
                    Image(systemName: "plus.circle")
                }
                .accessibilityLabel(Text("Pagina successiva"))
                .focused($readerFocus, equals: .dialogStep(1))
                Button(action: { jumpPageNumber = min(max(provider.pageCount, 1), jumpPageNumber + 10) }) {
                    Text("+10")
                }
                .accessibilityLabel(Text("Avanti di 10 pagine"))
                .focused($readerFocus, equals: .dialogStep(10))
            }
            .padding(.horizontal, 8)
            #else
            Stepper(value: $jumpPageNumber, in: 1...max(provider.pageCount, 1)) {
                Text("Pagina \(jumpPageNumber) di \(provider.pageCount)")
                    .foregroundColor(.white)
            }
            .padding(.horizontal, 8)
            #endif

            HStack(spacing: readerCardButtonSpacing) {
                Button(action: {
                    isPageJumpPresented = false
                    #if os(tvOS)
                    readerFocus = .pager
                    // See the identical fix on `nextComicConfirmation`'s Annulla for why.
                    isAwaitingPagerReturn = true
                    #endif
                }) {
                    Text("Annulla")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, readerCardButtonVerticalPadding)
                        #if !os(tvOS)
                        .background(Color.white.opacity(0.15))
                        .foregroundColor(.white)
                        .cornerRadius(10)
                        #endif
                }
                #if os(tvOS)
                .focused($readerFocus, equals: .dialogCancel)
                #endif
                #if !os(tvOS)
                .keyboardShortcut(.cancelAction)
                #endif
                Button(action: confirmPageJump) {
                    Text("Vai")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, readerCardButtonVerticalPadding)
                        #if !os(tvOS)
                        .background(Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                        #endif
                }
                #if os(tvOS)
                .focused($readerFocus, equals: .dialogConfirm)
                .tint(.accentColor)
                #endif
                #if !os(tvOS)
                .keyboardShortcut(.defaultAction)
                #endif
            }
            #if os(tvOS)
            .buttonStyle(.card)
            #else
            .buttonStyle(PlainButtonStyle())
            #endif
        }
        .padding(readerCardPadding)
        .frame(maxWidth: readerCardMaxWidth)
        .background(readerCardBackground)
        .cornerRadius(16)
    }

    /// Card shown at the end of reading: a short summary of the comic just finished (pages,
    /// progress through its series) and, when there is one, the next comic in the library to
    /// open — or a way back to the library when there isn't.
    func nextComicConfirmation(_ next: ComicEntity?) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 36))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
                Text("Fine del fumetto")
                    #if os(tvOS)
                    .font(.title2.bold())
                    #else
                    .font(.headline)
                    #endif
                Text(finishSummary)
                    #if os(tvOS)
                    .font(.callout)
                    #else
                    .font(.caption)
                    #endif
                    .foregroundColor(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                finishStats
                    .padding(.top, 8)
            }
            .foregroundColor(.white)

            if let next {
                HStack(spacing: 12) {
                    ComicCoverView(comic: next)
                        #if os(tvOS)
                        .frame(width: 180, height: 270)
                        #else
                        .frame(width: 90, height: 135)
                        #endif
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Continuare con:")
                            #if os(tvOS)
                            .font(.callout)
                            #else
                            .font(.caption)
                            #endif
                            .foregroundColor(.white.opacity(0.7))
                        Text(next.title ?? "")
                            #if os(tvOS)
                            .font(.title3.bold())
                            #else
                            .font(.subheadline.bold())
                            #endif
                            .foregroundColor(.white)
                            .lineLimit(2)
                    }
                    Spacer()
                }
            }

            HStack(spacing: readerCardButtonSpacing) {
                endCardButton(next == nil ? "Chiudi" : "Annulla", prominent: false, action: dismissEndCard)
                    #if os(tvOS)
                    .focused($readerFocus, equals: .dialogCancel)
                    #else
                    .keyboardShortcut(.cancelAction)
                    #endif
                endCardButton(next == nil ? "Torna alla libreria" : "Apri", prominent: true) {
                    if let next { switchToComic(next) } else { exitReader() }
                }
                #if os(tvOS)
                .focused($readerFocus, equals: .dialogConfirm)
                .tint(.accentColor)
                #else
                .keyboardShortcut(.defaultAction)
                #endif
            }
        }
        .padding(readerCardPadding)
        .frame(maxWidth: readerCardMaxWidth)
        .background(Color(white: 0.1))
        .cornerRadius(16)
    }

    /// Time spent on this comic since it was opened, and the days-in-a-row streak (with today
    /// counted, since a page was just read). Only what's worth showing.
    @ViewBuilder private var finishStats: some View {
        let minutes = max(ReadingStats.shared.data.totalSeconds - statsSecondsAtOpen, 0) / 60
        let streak = ReadingStats.shared.data.streak(today: Date())
        if recordingPolicy.recordsStats && StatisticsGate.isShown(isPro: pro.isPro) && (minutes > 0 || streak > 1) {
            HStack(spacing: 24) {
                if minutes > 0 {
                    finishFigure(systemImage: "clock", value: minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min",
                                 label: "di lettura", tint: .white)
                }
                if streak > 1 {
                    finishFigure(systemImage: "flame.fill", value: "\(streak)", label: "giorni di fila", tint: .orange)
                }
            }
        }
    }

    private func finishFigure(systemImage: String, value: String, label: LocalizedStringKey, tint: Color) -> some View {
        VStack(spacing: 2) {
            Label { Text(verbatim: value) } icon: { Image(systemName: systemImage).foregroundStyle(tint) }
                .font(.headline.monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundColor(.white.opacity(0.7))
        }
    }

    /// "24 pagine · Dylan Dog: 3 di 12 letti" — the series part only for comics in a series.
    private var finishSummary: String {
        let pages = AppLocalization.plural(
            Int(comic.pageCount), singularKey: "%d pagina", pluralKey: "%d pagine", comment: "End of comic summary"
        )
        guard let series = comic.seriesName, !series.isEmpty else { return pages }
        let inSeries = libraryComics.filter { $0.seriesName == series }
        guard inSeries.count > 1 else { return pages }
        // Reaching this card counts the open comic as read, except in incognito.
        let read = inSeries.filter { ($0.objectID == comic.objectID && recordingPolicy.savesProgress) || $0.isFinished }.count
        let progress = AppLocalization.format(
            "%@: %lld di %lld letti", comment: "End of comic summary: series progress",
            arguments: [series, read, inSeries.count]
        )
        return pages + " · " + progress
    }

    private func dismissEndCard() {
        pendingNextComic = nil
        isShowingFinishCard = false
        #if os(tvOS)
        readerFocus = .pager
        // Dismissing a Button bound via `.focused($readerFocus, equals:)` resets
        // `readerFocus` to nil as it leaves the tree — confirmed live via a temporary print
        // trace: the explicit `.pager` assignment right above gets raced/overwritten, and real
        // UIKit focus lands on some header button instead. Reuse the header's own proven fix:
        // force the Left/Right page-turn proxy on immediately, so paging still works right
        // away regardless of which header button silently ends up focused.
        isAwaitingPagerReturn = true
        #endif
    }

    private func endCardButton(_ title: LocalizedStringKey, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
                .padding(.vertical, readerCardButtonVerticalPadding)
                #if !os(tvOS)
                .background(prominent ? Color.accentColor : Color.white.opacity(0.15))
                .foregroundColor(.white)
                .cornerRadius(10)
                #endif
        }
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(PlainButtonStyle())
        #endif
    }

    /// Floating banner for `pendingRemotePage`: deliberately not an auto-jump, which
    /// would yank the page from under the user while they're actively reading on this
    /// device too. Hidden while search/panel/next-comic cards are up so the cards
    /// don't stack.
    func remotePageBanner(target: Int) -> some View {
        VStack {
            HStack(spacing: 12) {
                Image(systemName: "icloud.and.arrow.down")
                Text("Pagina \(target + 1) su un altro dispositivo")
                    .font(.subheadline)
                    .lineLimit(1)
                Button("Vai") { jumpToRemotePage() }
                    .font(.subheadline.bold())
                Button(action: {
                    pendingRemotePage = nil
                    #if os(tvOS)
                    readerFocus = .pager
                    isAwaitingPagerReturn = true
                    #endif
                }) {
                    Image(systemName: "xmark")
                        .font(.footnote.bold())
                }
                .accessibilityLabel("Ignora")
            }
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.85))
            .cornerRadius(20)
            #if os(iOS)
            // Measured on the capsule only (not the full-screen wrapper): the page gestures
            // exclude everything above its bottom edge, so "Vai" can't turn the page underneath.
            .background(GeometryReader { proxy in
                Color.clear.preference(key: RemoteBannerBottomKey.self, value: proxy.frame(in: .global).maxY)
            })
            #endif
            // The reader fills the screen edge to edge on iOS, so a fixed 8pt inset
            // puts this banner under the status bar and on top of the header pill.
            // When the controls are visible, place it just below the measured header;
            // otherwise keep it below the status bar. The measured height also adapts
            // to iPad and landscape layouts where the header can be taller.
            #if os(iOS)
            .padding(.top, isControlsVisible
                     ? headerHeight + 8
                     : PlatformSafeArea.statusBarHeight + 8)
            #else
            .padding(.top, 8)
            #endif
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(true)
        #if os(iOS)
        .onPreferenceChange(RemoteBannerBottomKey.self) { remoteBannerBottom = $0 }
        .onDisappear { remoteBannerBottom = 0 }
        #endif
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
