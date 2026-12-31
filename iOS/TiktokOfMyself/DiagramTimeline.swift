import Foundation

/// Time is absolute here. Only labels and the extended-period sampling use Beijing wall time.
struct DiagramTimeline {
    private(set) var latest: DiagramSnapshot?
    private(set) var series: [Int: [DiagramPoint]] = [:]
    private(set) var hours = 24
    private(set) var end = Date(timeIntervalSince1970: 0)
    private(set) var zoom = 1.0
    private(set) var locked = false
    private var rightEdge: Date?
    private var restoredHours: Int?
    var cursor: Date?

    init(preferences: DiagramPreferences = DiagramPreferences()) {
        hours = preferences.hours ?? 24
        zoom = preferences.zoom
        rightEdge = preferences.rightEdge
        cursor = preferences.cursor
        locked = preferences.locked
        restoredHours = preferences.hours
    }

    // A shorter view fits in the data already supplied by the monitor. Request
    // extra history only on entry, never on every poll or foreground transition.
    func historyNeeded(for serverHours: Int) -> Int? {
        guard latest == nil, let restoredHours, restoredHours > serverHours else { return nil }
        return restoredHours
    }

    mutating func followServerHours() { restoredHours = nil }

    var rememberedEdge: Date? {
        guard latest != nil else { return rightEdge }
        return zoom > 1 && (locked || cursor != nil || !following) ? visibleEnd : nil
    }

    var duration: TimeInterval { Double(hours * 3600) }
    var start: Date { end.addingTimeInterval(-duration) }
    var span: TimeInterval { duration / zoom }
    var visibleEnd: Date { min(end, max(start.addingTimeInterval(span), rightEdge ?? end)) }
    var visibleStart: Date { visibleEnd.addingTimeInterval(-span) }
    var position: Double {
        guard zoom > 1 else { return 1 }
        return visibleStart.timeIntervalSince(start) / (duration - span)
    }
    var following: Bool { rightEdge == nil }

    // Bookmark just the viewport. Live samples continue to arrive while a rule is focused.
    struct Viewport: Codable, Equatable {
        let hours: Int
        let zoom: Double
        let rightEdge: Date?
        let cursor: Date?
    }

    var viewport: Viewport { Viewport(hours: hours, zoom: zoom, rightEdge: rememberedEdge, cursor: cursor) }

    mutating func focusTrace(minutes: Int, longestPeriod: Int) {
        guard !locked, latest != nil, minutes > 0, longestPeriod > 0 else { return }
        let seconds = Double(minutes + longestPeriod) * 60
        zoom = min(24, max(1, floor(duration / (seconds * 1.18))))
        rightEdge = nil
        cursor = nil
    }

    mutating func restore(_ view: Viewport) {
        guard !locked, hours == view.hours else { return }
        zoom = view.zoom
        rightEdge = view.rightEdge
        cursor = view.cursor
        recoverViewport()
    }

    private mutating func recoverViewport() {
        if let edge = rightEdge, edge > start && edge <= end {
            move(to: edge)
        } else {
            rightEdge = nil
        }
        guard let cursor else { return }
        if cursor < start || cursor > end {
            rightEdge = nil
            self.cursor = end
        } else if cursor < visibleStart || cursor > visibleEnd {
            move(to: min(end, cursor.addingTimeInterval(span / 2)))
        }
    }

    mutating func update(_ data: DiagramSnapshot) {
        let first = latest == nil
        if let previous = latest, previous.hours != data.hours { followServerHours() }
        latest = data
        if locked && !first {
            // Backfill holes, but never let the moving server window evict a locked point.
            for (minutes, incoming) in data.series {
                let old = series[minutes] ?? []
                if incoming == old { continue }
                var points = Dictionary(uniqueKeysWithValues: old.map { ($0.end, $0) })
                for p in incoming where p.end > start && p.end <= end { points[p.end] = p }
                series[minutes] = points.values.sorted { $0.end < $1.end }
            }
            return
        }
        let displayed = min(restoredHours ?? data.hours, data.hours)
        if first {
            hours = displayed
        } else if hours != displayed {
            hours = displayed
            zoom = 1
            rightEdge = nil
            cursor = nil
        }
        end = Date(timeIntervalSince1970: floor(data.now.timeIntervalSince1970 / 60) * 60)
        series = data.series
        // A pinned instant takes precedence over auto-scrolling, including on reconnect.
        if first || cursor != nil { recoverViewport() }
    }

    mutating func toggleLock() {
        guard let latest else { return }
        locked.toggle()
        if !locked { update(latest) }
    }

    mutating func scale(to value: Double) {
        guard !locked else { return }
        let fraction = cursor.map { min(1, max(0, $0.timeIntervalSince(visibleStart) / span)) }
            ?? (following ? 1 : 0.5)
        let anchor = cursor ?? visibleStart.addingTimeInterval(fraction * span)
        zoom = min(24, max(1, value.rounded()))
        move(to: anchor.addingTimeInterval((1 - fraction) * span))
    }

    private mutating func move(to time: Date) {
        rightEdge = zoom == 1 || time >= end.addingTimeInterval(-0.001)
            ? nil : max(start.addingTimeInterval(span), time)
    }

    mutating func pan(by seconds: TimeInterval) {
        guard !locked, zoom > 1 else { return }
        cursor = nil
        move(to: visibleEnd.addingTimeInterval(seconds))
    }

    mutating func seek(to fraction: Double) {
        guard !locked else { return }
        cursor = nil
        move(to: start.addingTimeInterval(span + (duration - span) * min(1, max(0, fraction))))
    }
}
