import SwiftUI

/// Footer chrome (page counter, slider, layout-mode button) and the iCloud download
/// overlay. Split out of ReaderView.swift to keep `ReaderContentView`'s body under
/// SwiftLint's `type_body_length`.
extension ReaderContentView {
    var footer: some View {
        Group {
            if let provider = provider, provider.pageCount > 1 {
                // Real end of the current spread, i.e. the start of the next one: `pageStep`
                // is 2 for double page throughout, but with "cover alone" the first spread
                // contains just one, and the label used to announce "1–2" while only the
                // cover was on screen. Same thing for the last page of a comic with an odd
                // page count.
                let upperBound = spreadStarts(pageCount: provider.pageCount)
                    .first(where: { $0 > currentPage }) ?? provider.pageCount
                let label = upperBound - currentPage > 1
                    ? "\(currentPage + 1)–\(upperBound) / \(provider.pageCount)"
                    : "\(currentPage + 1) / \(provider.pageCount)"
                #if os(tvOS)
                // Just the page count, as its own floating pill: the slider next to it used
                // to just be a progress decoration — there's no drag gesture on tvOS (no
                // touch/trackpad to scrub with), so it was never actually usable, only ever
                // reflecting the same number this label already says.
                tvOSFloatingPill {
                    Text(label)
                        .font(.title3.monospacedDigit())
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundColor(chromeForeground)
                .environment(\.colorScheme, isBackgroundDark ? .dark : .light)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                #else
                // Column width computed on the worst case ("100–101 / 164"), not on the
                // current label: fixed avoids the slider jumping on every page, but it must
                // grow with the digit count and with double page, otherwise the label wraps.
                let digits = String(provider.pageCount).count
                let labelChars = effectiveDoublePage ? digits * 3 + 4 : digits * 2 + 3
                // Scaled with Dynamic Type: at accessibility sizes the fixed 7pt/char estimate
                // clipped the label (it's `.fixedSize`, so it overflowed onto the slider).
                let labelWidth = max(pageCounterMinWidth, CGFloat(labelChars) * pageCounterCharWidth + 8)
                // On iPhone/iPad the capsule grows upward into one glass panel when the
                // thumbnails are open (strip on top, the counter and slider row stays below).
                VStack(spacing: 0) {
                footerThumbnailStrip
                HStack(spacing: 4) {
                    // Fixed-width column: the page number's width varies (e.g. "1 / 20" vs
                    // "10–11 / 20") and without pre-allocating the space, the slider next to
                    // it would shift every time the page changes.
                    //
                    // Tapping it opens "Go to page" (it used to flip the side of the old
                    // one-handed mode on iOS, a chevron nobody could guess the meaning of).
                    Button(action: pageCounterTapped) {
                        VStack(spacing: 0) {
                            Text(label)
                                .font(.callout.monospacedDigit())
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            // How much is left, under the page number (not on Mac: one line
                            // in its slimmer HUD).
                            #if os(iOS)
                            if provider.pageCount - upperBound > 0 {
                                Text(pagesLeftText(provider.pageCount - upperBound))
                                    .font(.caption2.monospacedDigit())
                                    .opacity(0.65)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            #endif
                        }
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                    }
                    #if os(macOS)
                    .frame(width: labelWidth, height: 32)
                    #else
                    .frame(width: max(labelWidth, 64), height: 44)
                    #endif
                    .accessibilityHint(Text(isPageThumbnailsEnabled ? "Mostra le miniature delle pagine" : "Vai a pagina"))
                    #if os(macOS)
                    .help(isPageThumbnailsEnabled ? "Mostra le miniature delle pagine" : "Vai a pagina")
                    #endif
                    // "Vai a pagina" by number: a long press (right click on the Mac) on the counter.
                    .contextMenu {
                        Button {
                            jumpPageNumber = currentPage + 1
                            isPageJumpPresented = true
                        } label: {
                            Label("Vai a pagina…", systemImage: "number")
                        }
                    }
                    pageSlider(provider: provider)
                    if isThumbnailStripPresented {
                        Button { isThumbnailGridPresented = true } label: {
                            Image(systemName: "square.grid.2x2")
                                #if os(macOS)
                                .frame(width: 32, height: 32)
                                #else
                                .frame(width: 44, height: 44)
                                #endif
                        }
                        .accessibilityLabel(Text("Tutte le pagine"))
                        #if os(macOS)
                        .help("Tutte le pagine")
                        #endif
                        .transition(.opacity)
                    }
                    if isDoublePageAllowed && !isLayoutButtonInHeader {
                        // Cycles single → double → automatic page.
                        Button(action: cyclePageLayoutMode) {
                            Image(systemName: pageLayoutModeIconName)
                                .font(.footnote.weight(.semibold))
                                #if os(macOS)
                                .frame(width: 32, height: 32)
                                #else
                                .frame(width: 44, height: 44)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(footerInk.opacity(0.7), lineWidth: 1)
                                        .frame(width: 26, height: 20)
                                )
                                #endif
                        }
                        .accessibilityLabel(Text("Layout pagine"))
                        .accessibilityValue(Text(pageLayoutModeAccessibilityValue))
                    }
                }
                }
                .foregroundColor(footerInk)
                #if os(iOS)
                // A floating capsule over the page, above the home indicator, like the system
                // players: no bar across the whole width.
                .padding(.leading, 14)
                .padding(.trailing, (isDoublePageAllowed && !isLayoutButtonInHeader) || isThumbnailStripPresented ? 4 : 18)
                .readerFooterGlass(expanded: isThumbnailStripPresented)
                .animation(.spring(duration: 0.35), value: isThumbnailStripPresented)
                .frame(maxWidth: 560)
                .padding(.horizontal, 16)
                // Same landscape insets as the header (see `PlatformSafeArea.leftInset`).
                .padding(.leading, PlatformSafeArea.leftInset)
                .padding(.trailing, PlatformSafeArea.rightInset)
                .padding(.top, 4)
                .padding(.bottom, max(PlatformSafeArea.bottomInset, 12) + 4)
                .frame(maxWidth: .infinity)
                #elseif os(macOS)
                .padding(.leading, 14)
                .padding(.trailing, isDoublePageAllowed || isThumbnailStripPresented ? 4 : 18)
                .padding(.vertical, 4)
                // Floating glass capsule over the page (see `controlsChrome`), like the iOS
                // reader's: Liquid Glass on macOS 26, a thin material before.
                .readerFooterGlass(expanded: isThumbnailStripPresented)
                .animation(.spring(duration: 0.35), value: isThumbnailStripPresented)
                .frame(maxWidth: 620)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
                #else
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                .background(chromeBackground)
                #endif
                #if os(iOS)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ChromeFooterHeightKey.self, value: proxy.size.height)
                })
                .onPreferenceChange(ChromeFooterHeightKey.self) { footerHeight = $0 }
                #endif
                .environment(\.colorScheme, isBackgroundDark ? .dark : .light)
                .buttonStyle(PlainButtonStyle())
                .transition(.move(edge: .bottom).combined(with: .opacity))
                #endif
            }
        }
    }

    /// Ink of the footer's contents. On the Mac they sit on glass that adapts (or is forced dark
    /// when the thumbnails are open): the system's primary colour follows it, a fixed
    /// `chromeForeground` (black on a light page) turned black-on-dark in the open panel.
    var footerInk: Color {
        #if os(macOS)
        .primary
        #else
        chromeForeground
        #endif
    }

    /// iPad (regular width) has the layout button in the header's capsule with the other
    /// reading actions; iPhone keeps it next to the slider.
    var isLayoutButtonInHeader: Bool {
        #if os(iOS)
        horizontalSizeClass != .compact
        #else
        false
        #endif
    }

    /// "12 rimaste" under the page counter.
    func pagesLeftText(_ count: Int) -> String {
        AppLocalization.plural(count, singularKey: "%d rimasta", pluralKey: "%d rimaste", comment: "Pages left, under the page counter")
    }

    /// VoiceOver value for the tvOS layout-cycle button (the icon alone says nothing).
    var pageLayoutModeAccessibilityValue: LocalizedStringKey {
        if isDoublePageAutoMode { return "Automatico" }
        return isDoublePageEnabled ? "Doppia pagina" : "Pagina singola"
    }

    var pageLayoutModeIconName: String {
        if isDoublePageAutoMode { return "a.square" }
        return isDoublePageEnabled ? "square.split.2x1" : "square"
    }

    func cyclePageLayoutMode() {
        if isDoublePageAutoMode {
            isDoublePageAutoMode = false
            isDoublePageEnabled = false
        } else if !isDoublePageEnabled {
            isDoublePageEnabled = true
        } else {
            isDoublePageAutoMode = true
        }
    }

    private func pageSlider(provider: ComicPageProvider) -> some View {
        let maxValue = Double(max(provider.pageCount - 1, 0))
        let isRTL = comic.readingDirection == .rightToLeft
        // We don't use the system Slider: overlaid on TabView(.page), its internal pan
        // gesture loses the arbitration against the page's scroll gesture (the page turns
        // instead of dragging the thumb — verified live, the thumb stays still while the
        // pager shows the swipe indicators). A high-priority DragGesture always wins over
        // the underlying swipe gesture.
        return GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let progress = maxValue > 0 ? CGFloat(currentPage) / CGFloat(maxValue) : 0
            let thumbX = isRTL ? width * (1 - progress) : width * progress

            // Mirrored by hand (fill side, thumb position, drag fraction), so no RTL
            // `layoutDirection` on this view: with both, manga mirrored it twice and the thumb
            // sat on the left at page 1, on the wrong side of the fill.
            ZStack(alignment: isRTL ? .trailing : .leading) {
                Capsule().fill(footerInk.opacity(0.25))
                Capsule().fill(footerInk).frame(width: width * progress)
            }
            .frame(height: 4)
            .frame(maxHeight: .infinity, alignment: .center)

            bookmarkTicks(width: width, maxValue: maxValue, rightToLeft: isRTL)

            Circle()
                .fill(Color.white)
                .frame(width: 14, height: 14)
                // An edge of its own: on the light glass a plain white dot all but disappeared.
                .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.3), radius: 2)
                .position(x: thumbX, y: proxy.size.height / 2)
                .allowsHitTesting(false)

            // The page number above the finger while dragging: the label on the left is
            // hidden under the thumb of the hand doing the dragging.
            if let scrubPage {
                Text("\(scrubPage + 1)")
                    .font(.headline.monospacedDigit())
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(chromeBackground))
                    .overlay(Capsule().strokeBorder(chromeForeground.opacity(0.15), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    .position(x: min(max(thumbX, 24), width - 24), y: -30)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // `DragGesture` doesn't exist on tvOS (no direct-touch scrubbing with the Siri
            // Remote): the slider there is a plain progress indicator, and page navigation
            // happens via `.onMoveCommand` in `tvOSPager` instead.
            #if !os(tvOS)
            Color.clear
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard maxValue > 0 else { return }
                            let fraction = min(max(value.location.x / width, 0), 1)
                            let target = Int((Double(isRTL ? 1 - fraction : fraction) * maxValue).rounded())
                            let starts = spreadStarts(pageCount: provider.pageCount)
                            // Dragging the thumb crosses many pages in a row: animating
                            // them one by one would be slow and jerky.
                            turnStyle = .immediate
                            currentPage = starts.min(by: { abs($0 - target) < abs($1 - target) }) ?? 0
                            scrubPage = currentPage
                        }
                        .onEnded { _ in withAnimation(.easeOut(duration: 0.2)) { scrubPage = nil } }
                )
            #endif
        }
        .frame(height: 24)
        // A custom drawing, not a `Slider`: without this VoiceOver saw nothing to adjust.
        // Swipe up/down moves one spread in reading order.
        .accessibilityElement()
        .accessibilityLabel(Text("Pagina"))
        .accessibilityValue(Text("Pagina \(currentPage + 1) di \(provider.pageCount)"))
        .accessibilityAdjustableAction { direction in
            let starts = spreadStarts(pageCount: provider.pageCount)
            let target: Int?
            switch direction {
            case .increment: target = starts.first(where: { $0 > currentPage })
            case .decrement: target = starts.last(where: { $0 < currentPage })
            @unknown default: target = nil
            }
            guard let target else { return }
            turnStyle = .immediate
            currentPage = target
        }
    }

    /// Shown while the comic is being downloaded from iCloud: real percentage and the
    /// ability to cancel without having to go through the Downloads screen.
    @ViewBuilder
    func downloadOverlay(progress: Double) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "icloud.and.arrow.down")
                .font(.largeTitle)
                .foregroundColor(chromeForeground)
            Text(comic.title ?? AppLocalization.localizedString("Fumetto", comment: "Fallback comic title"))
                .foregroundColor(chromeForeground)
                .multilineTextAlignment(.center)
            ProgressView(value: progress)
                .frame(maxWidth: 240)
            Text("\(Int(progress * 100))%")
                .font(.caption)
                .foregroundColor(chromeForeground.opacity(0.7))
            Button(action: { downloadItem?.cancel() }) {
                Text("Annulla")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.secondary.opacity(0.25))
                    .cornerRadius(8)
            }
        }
        .padding(.horizontal, 32)
    }
}
