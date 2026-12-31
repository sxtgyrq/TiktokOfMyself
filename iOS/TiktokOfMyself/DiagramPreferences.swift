import Foundation

struct DiagramFilters: Codable, Equatable {
    var selected = Set(DiagramPeriods.base)
    var split = true
    var long = true
    var short = true
    var descending = true
    var expanded = false
    var showCycles = false
    var legendPeriod: Int?
    var dailyTop: Int?
    var cycleTop: Int?
    var visible: [Int] { ordered(DiagramPeriods.all).filter { selected.contains($0) } }
    var extraCount: Int { selected.subtracting(DiagramPeriods.base).count }
    var activeExtras: [Int] { showCycles ? DiagramPeriods.cycles : DiagramPeriods.extra }

    func ordered(_ group: [Int]) -> [Int] { descending ? Array(group.reversed()) : group }

    mutating func sort(descending: Bool) {
        self.descending = descending
        legendPeriod = nil
        dailyTop = nil
        cycleTop = nil
    }

    mutating func focus(_ minutes: Int) {
        let regular = DiagramPeriods.base.contains(minutes)
        if !regular { showCycles = DiagramPeriods.cycles.contains(minutes) }
        selected = selected == [minutes] ? Set(regular ? DiagramPeriods.base : activeExtras) : [minutes]
    }

    mutating func toggle(_ minutes: Int) {
        if !selected.insert(minutes).inserted { selected.remove(minutes) }
    }
}

/// Store view state only. Samples and rule definitions always come from the monitor.
struct DiagramPreferences: Codable, Equatable {
    var filters = DiagramFilters()
    var folded = false
    var showTrace = true
    var zoom = 1.0
    var selectedRule: String?
    var hours: Int?
    var cursor: Date?
    var rightEdge: Date?
    var locked = false
    var topPeriod: Int?
    var beforeFocus: Bookmark?

    struct Bookmark: Codable, Equatable {
        let filters: DiagramFilters
        let viewport: DiagramTimeline.Viewport
        let showTrace: Bool
        let topPeriod: Int?
    }

    private static func key(for base: URL) -> String {
        "btc.diagram.display.v1." + base.absoluteString
    }

    static func load(for base: URL, in defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key(for: base)),
              var settings = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if !settings.filters.selected.isEmpty {
            settings.filters.selected.formIntersection(DiagramPeriods.all)
            if settings.filters.selected.isEmpty { settings.filters.selected = Set(DiagramPeriods.base) }
        }
        if !settings.filters.long && !settings.filters.short {
            settings.filters.long = true
            settings.filters.short = true
        }
        if !(1...24).contains(settings.zoom) { settings.zoom = 1 }
        if let hours = settings.hours, !(6...168).contains(hours) { settings.hours = nil }
        if let top = settings.topPeriod, !settings.filters.selected.contains(top) { settings.topPeriod = nil }
        if let top = settings.filters.legendPeriod, !settings.filters.selected.contains(top) { settings.filters.legendPeriod = nil }
        if let top = settings.filters.dailyTop, !DiagramPeriods.extra.contains(top) { settings.filters.dailyTop = nil }
        if let top = settings.filters.cycleTop, !DiagramPeriods.cycles.contains(top) { settings.filters.cycleTop = nil }
        if let prior = settings.beforeFocus,
           !(1...24).contains(prior.viewport.zoom) || !(6...168).contains(prior.viewport.hours) ||
           !prior.filters.selected.isSubset(of: DiagramPeriods.all) {
            settings.beforeFocus = nil
        }
        return settings
    }

    func save(for base: URL, in defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.key(for: base))
    }
}
