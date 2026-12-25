import Foundation

enum ProPlatform: CaseIterable {
    case iOS, macOS, tvOS

    static var current: ProPlatform {
        #if os(macOS)
        .macOS
        #elseif os(tvOS)
        .tvOS
        #else
        .iOS
        #endif
    }
}

/// What is built and set up: the purchase screen never promises the rest.
struct ProFeatureConfiguration: Equatable {
    var hasAlternateIcons = false
    var hasTrackers = false
    var hasCloudAccounts = false
    var hasTextEPUB = false

    static let current = ProFeatureConfiguration(hasAlternateIcons: true,
                                                 hasTrackers: TrackerConfiguration.isAvailable,
                                                 hasCloudAccounts: !CloudConfiguration.current.providers.isEmpty,
                                                 hasTextEPUB: true)
}

/// What Chunky Pro unlocks, in the order the purchase screen lists it.
enum ProFeature: CaseIterable, Identifiable {
    case unlimitedServers, imageQuality, statistics, widgets, appIcons, trackers, cloudAccounts, textEPUB

    var id: Self { self }

    static func available(on platform: ProPlatform,
                          configuration: ProFeatureConfiguration = .current) -> [ProFeature] {
        allCases.filter { feature in
            switch feature {
            case .unlimitedServers, .imageQuality: true
            case .statistics: platform != .tvOS  // no screen there
            case .widgets: platform == .iOS
            case .appIcons: platform == .iOS && configuration.hasAlternateIcons
            case .trackers: platform != .tvOS && configuration.hasTrackers
            case .cloudAccounts: platform != .tvOS && configuration.hasCloudAccounts
            case .textEPUB: platform != .tvOS && configuration.hasTextEPUB
            }
        }
    }
}
