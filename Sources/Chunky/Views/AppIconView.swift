#if os(iOS)
import SwiftUI

/// The icons to choose from on iPhone and iPad. The raw value names the asset catalog entries.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case classic = "Classic", night = "Night", manga = "Manga", retro = "Retro"
    case neon = "Neon", gold = "Gold", burst = "Burst"

    var id: Self { self }

    /// What `setAlternateIconName` takes: nil is the app's own icon.
    var iconName: String? { self == .classic ? nil : "AppIcon-\(rawValue)" }

    var previewName: String { "IconPreview-\(rawValue)" }

    var label: LocalizedStringKey {
        switch self {
        case .classic: "Originale"
        case .night: "Notte"
        case .manga: "Manga"
        case .retro: "Retrò"
        case .neon: "Neon"
        case .gold: "Oro"
        case .burst: "Esploso"
        }
    }

    init(iconName: String?) {
        self = Self.allCases.first { $0.iconName == iconName } ?? .classic
    }
}

/// Changing the icon is Pro; going back to the app's own is free.
struct AppIconView: View {
    @ObservedObject private var pro = ProStore.shared
    @State private var current = AppIconChoice(iconName: UIApplication.shared.alternateIconName)

    var body: some View {
        Form {
            ForEach(AppIconChoice.allCases) { choice in
                if pro.isPro || choice == .classic {
                    Button { select(choice) } label: { row(choice).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(choice == current ? .isSelected : [])
                } else {
                    NavigationLink(destination: ProDestination()) { row(choice) }
                }
            }
        }
        .navigationTitle("Icona dell'app")
    }

    private func row(_ choice: AppIconChoice) -> some View {
        HStack(spacing: 14) {
            Image(choice.previewName)
                .resizable()
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityHidden(true)
            Text(choice.label)
            Spacer()
            if choice == current {
                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
            } else if !pro.isPro && choice != .classic {
                ProBadge()
            }
        }
    }

    private func select(_ choice: AppIconChoice) {
        guard choice != current, UIApplication.shared.supportsAlternateIcons else { return }
        UIApplication.shared.setAlternateIconName(choice.iconName) { error in
            // The system shows its own confirmation; on failure the check mark stays where it was.
            guard error == nil else { return }
            Task { @MainActor in current = choice }
        }
    }
}
#endif
