import Foundation
import Observation

/// A menu preference only. Store the exceptions so new filters appear by default.
@MainActor @Observable
final class FilterMenuSettings {
    static let shared = FilterMenuSettings()
    static let layerFilters = AdjustmentKind.filters.compactMap(\.filterKind)
    static let otherFilters = FilterKind.allCases.filter { $0.repeatsAsLastFilter && !layerFilters.contains($0) }

    private static let key = "filters.hiddenFromMenus"
    private let defaults: UserDefaults
    private(set) var hidden: Set<FilterKind> {
        didSet {
            if hidden.isEmpty { defaults.removeObject(forKey: Self.key) }
            else { defaults.set(hidden.map(\.rawValue).sorted(), forKey: Self.key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let names = defaults.stringArray(forKey: Self.key) ?? []
        hidden = Set(names.compactMap(FilterKind.init(rawValue:))).intersection(Self.layerFilters + Self.otherFilters)
    }

    func setVisible(_ visible: Bool, for kind: FilterKind) {
        if visible { hidden.remove(kind) } else { hidden.insert(kind) }
    }

    func showAll() { hidden.removeAll() }

    /// Each group that's left gets one divider before it, after Last Filter.
    var visibleGroups: [[FilterKind]] {
        [Self.layerFilters, Self.otherFilters].map { group in
            group.filter { !hidden.contains($0) }
        }.filter { !$0.isEmpty }
    }

    var visibleAdjustments: [AdjustmentKind] {
        AdjustmentKind.filters.filter { $0.filterKind.map(hidden.contains) != true }
    }
}
