#if os(iOS)
import SwiftUI

/// The purchase screen on iPhone and iPad, in the comic style of the app's icon: the icons Pro
/// unlocks, what else it does, and the price with its button always in reach. Only the looks:
/// buying and restoring stay in `ProView`.
struct ProPaywallView: View {
    let state: ProViewState
    let isWorking: Bool
    let buy: () -> Void
    let restore: () -> Void
    let retry: () -> Void

    private static let ink = Color(red: 0.06, green: 0.07, blue: 0.16)
    private static let yellow = Color(red: 1, green: 0.84, blue: 0.1)

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ProIconFan()
                header
                benefits
            }
            .frame(maxWidth: 560)
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) { purchaseBar }
        .background { backdrop }
        .environment(\.colorScheme, .dark)
        .navigationTitle("Chunky Pro")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(Self.ink, for: .navigationBar)
    }

    // MARK: - Top

    private var header: some View {
        VStack(spacing: 8) {
            Text(verbatim: "PRO")
                .font(.system(.subheadline, design: .rounded, weight: .black))
                .tracking(3)
                .padding(.horizontal, 16)
                .padding(.vertical, 5)
                .foregroundStyle(.black)
                .background(Self.yellow, in: Capsule())
                .overlay(Capsule().stroke(.black, lineWidth: 2))
            Text("Più Chunky, per sempre")
                .font(.system(.title, design: .rounded, weight: .black))
                .foregroundStyle(.white)
                .shadow(color: .black, radius: 0, x: 3, y: 3)
        }
        .multilineTextAlignment(.center)
    }

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(ProFeature.available(on: .current)) { feature in
                let content = ProFeatureRow(feature: feature).content
                HStack(spacing: 14) {
                    Image(systemName: content.image)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 46, height: 46)
                        .background(color(of: feature), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(.black, lineWidth: 2))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(content.title).font(.headline).foregroundStyle(.white)
                        Text(content.subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.15)))
    }

    private func color(of feature: ProFeature) -> Color {
        switch feature {
        case .unlimitedServers, .cloudAccounts: Color(red: 0.0, green: 0.55, blue: 0.85)
        case .imageQuality, .trackers: Color(red: 0.87, green: 0.18, blue: 0.2)
        case .statistics: Color(red: 0.95, green: 0.5, blue: 0.05)
        case .widgets: Color(red: 0.0, green: 0.62, blue: 0.65)
        case .appIcons: Color(red: 0.56, green: 0.27, blue: 0.75)
        case .textEPUB: Color(red: 0.16, green: 0.6, blue: 0.3)
        }
    }

    private var backdrop: some View {
        ZStack {
            Self.ink
            RadialGradient(colors: [Color(red: 0, green: 0.6, blue: 0.85).opacity(0.45), .clear],
                           center: .top, startRadius: 10, endRadius: 420)
            // Halftone dots, as on a printed page.
            Canvas { context, size in
                for row in 0...Int(size.height / 18) {
                    for column in 0...Int(size.width / 18) {
                        let x = CGFloat(column) * 18 + (row.isMultiple(of: 2) ? 0 : 9)
                        let dot = CGRect(x: x, y: CGFloat(row) * 18, width: 4, height: 4)
                        context.fill(Path(ellipseIn: dot), with: .color(.white.opacity(0.07)))
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    // MARK: - Bottom

    private var purchaseBar: some View {
        VStack(spacing: 10) {
            purchaseContent
            HStack(spacing: 24) {
                Button("Ripristina acquisti", action: restore)
                    .disabled(isWorking)
                    .accessibilityIdentifier("pro.restore")
                if let url = URL(string: ProView.privacyURL) {
                    Link("Informativa sulla privacy", destination: url)
                }
            }
            .font(.footnote)
            .foregroundStyle(.white.opacity(0.75))
            .buttonStyle(.plain)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .frame(maxWidth: 560)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Self.ink.ignoresSafeArea())
    }

    @ViewBuilder
    private var purchaseContent: some View {
        switch state {
        case .loading:
            HStack(spacing: 12) {
                ProgressView()
                Text("Caricamento…")
            }
        case .unavailable:
            Text("L'acquisto non è disponibile in questo momento.")
                .multilineTextAlignment(.center)
            Button("Riprova", action: retry)
                .buttonStyle(.bordered)
        case .offer(let price, let familyShareable, let notice):
            if let notice {
                noticeText(notice).font(.footnote.bold()).multilineTextAlignment(.center)
            }
            priceCard(price: price, familyShareable: familyShareable)
            Button(action: buy) {
                Text("Sblocca Chunky Pro · \(price)")
                    .font(.system(.headline, design: .rounded, weight: .heavy))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Self.yellow, in: Capsule())
                    .overlay(Capsule().stroke(.black, lineWidth: 2.5))
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .opacity(isWorking ? 0.6 : 1)
            .accessibilityIdentifier("pro.buy")
        case .alreadyPro:
            Label("Hai già Chunky Pro", systemImage: "checkmark.seal.fill")
                .font(.headline)
                .foregroundStyle(Self.yellow)
        case .included:
            Label("Pro incluso: grazie, usavi già Chunky", systemImage: "heart.fill")
                .font(.headline)
                .foregroundStyle(Self.yellow)
        }
    }

    private func priceCard(price: String, familyShareable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Un solo acquisto, senza abbonamento.").font(.subheadline.bold())
                Spacer()
                Text(verbatim: price).font(.system(.title2, design: .rounded, weight: .black))
            }
            if familyShareable {
                Text("Include \"In famiglia\": vale anche per i tuoi familiari.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Self.yellow, lineWidth: 1.5))
    }

    private func noticeText(_ notice: ProViewState.Notice) -> Text {
        switch notice {
        case .pendingApproval: Text("In attesa di approvazione: Pro si attiva appena l'acquisto viene confermato.")
        case .cancelled: Text("Acquisto annullato.")
        case .failed: Text("Qualcosa non ha funzionato. Riprova.")
        case .nothingToRestore: Text("Nessun acquisto da ripristinare.")
        }
    }
}

/// The app's own icon in front, the Pro ones fanned out behind it: the fan opens when the screen
/// appears, then the icons keep floating, one after the other. Still with Reduce Motion.
private struct ProIconFan: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false

    private let sides: [(AppIconChoice, AppIconChoice)] = [(.night, .manga), (.retro, .neon), (.gold, .burst)]

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(Array(sides.enumerated().reversed()), id: \.offset) { step, pair in
                    let distance = CGFloat(step + 1)
                    ForEach([(pair.0, -1.0), (pair.1, 1.0)], id: \.0) { choice, side in
                        // Its place from the left decides when the wave reaches it.
                        let wave = sin(time * 2 - side * Double(distance) * 0.8)
                        let open: CGFloat = isOpen || reduceMotion ? 1 : 0
                        icon(choice, size: 92 - distance * 12)
                            .rotationEffect(.degrees((side * distance * 7 + wave * 3) * open))
                            .offset(x: side * (18 + distance * 40) * open,
                                    y: distance * distance * 4 * open + wave * 5)
                    }
                }
                icon(.classic, size: 96)
                    .scaleEffect(1 + 0.025 * sin(time * 2))
                    .offset(y: sin(time * 2) * 4)
            }
        }
        .frame(height: 132)
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.6).delay(0.25)) { isOpen = true }
        }
        .accessibilityHidden(true)
    }

    private func icon(_ choice: AppIconChoice, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        return Image(choice.previewName)
            .resizable()
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay(shape.stroke(.black, lineWidth: 2.5))
            .shadow(color: .black.opacity(0.5), radius: 8, y: 5)
    }
}
#endif
