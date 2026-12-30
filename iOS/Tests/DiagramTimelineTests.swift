import Foundation

// Run with DiagramTimeline.swift and DiagramAPI.swift, no camera or network required.
@main
struct DiagramTimelineTests {
    static func main() {
        navigation()
        zoomAnchors()
        frozenBackfill()
        changedServerWindow()
        traceFocus()
        print("Diagram navigation, zoom anchors, locked backfill and window changes passed")
    }

    // Offsets in minutes from a fixed whole hour. The server clock also includes seconds.
    private static func at(_ minute: Int) -> Date {
        Date(timeIntervalSince1970: 1_800_000_000 + Double(minute * 60))
    }

    private static func snapshot(_ minute: Int, hours: Int = 24, closes: [Int] = []) -> DiagramSnapshot {
        let points = closes.map { offset -> DiagramPoint in
            precondition(offset.isMultiple(of: 60) && minute - hours * 60 < offset && offset <= minute)
            return DiagramPoint(end: at(offset), l5: 0.42, s5: 0.57)
        }
        let perHour = DiagramPeriods.base.reduce(0) { $0 + 60 / $1 }
        return DiagramSnapshot(now: at(minute).addingTimeInterval(37), hours: hours, status: "ok",
                               errors: [:], expected: perHour * hours, series: [60: points], count: points.count)
    }

    private static func traceFocus() {
        var axis = DiagramTimeline()
        axis.update(snapshot(0))
        axis.scale(to: 4)
        axis.seek(to: 0.5)
        axis.cursor = at(-720)
        let previous = axis.viewport
        axis.focusTrace(minutes: 75, longestPeriod: 60)
        precondition(axis.following && axis.zoom == 9 && axis.cursor == nil)
        axis.update(snapshot(5))
        axis.restore(previous)
        precondition(axis.visibleEnd == at(-540) && axis.cursor == at(-720))
        precondition(axis.latest?.now == snapshot(5).now)
        axis.toggleLock()
        axis.focusTrace(minutes: 59, longestPeriod: 60)
        precondition(axis.visibleEnd == at(-540) && axis.cursor == at(-720))
        axis.toggleLock()
        axis.focusTrace(minutes: 10080, longestPeriod: 60)
        precondition(axis.zoom == 1 && axis.following)
        axis.update(snapshot(10, hours: 48))
        axis.restore(previous)
        precondition(axis.hours == 48 && axis.zoom == 1 && axis.cursor == nil)
    }

    private static func navigation() {
        var axis = DiagramTimeline()
        axis.toggleLock()
        precondition(!axis.locked)
        axis.update(snapshot(0))
        axis.pan(by: -3600)
        precondition(axis.following && axis.visibleStart == at(-1440) && axis.visibleEnd == at(0))
        axis.scale(to: 4.3)
        precondition(axis.zoom == 4 && axis.span == 6 * 3600 && axis.position == 1 && axis.following)
        axis.seek(to: -1)
        precondition(axis.position == 0 && axis.visibleStart == at(-1440) && !axis.following)
        axis.pan(by: -3600)
        precondition(axis.visibleStart == at(-1440))
        axis.seek(to: 0.5)
        precondition(axis.position == 0.5 && axis.visibleStart == at(-900) && axis.visibleEnd == at(-540))
        axis.cursor = at(-720)
        axis.pan(by: 3600)
        precondition(axis.cursor == nil && axis.visibleEnd == at(-480))
        axis.update(snapshot(2))
        precondition(axis.end == at(2) && axis.visibleEnd == at(-480))
        axis.pan(by: 24 * 3600)
        precondition(axis.following && axis.visibleEnd == at(2))
        axis.update(snapshot(4))
        precondition(axis.visibleEnd == at(4))
        axis.seek(to: 0)
        axis.seek(to: 1)
        precondition(axis.following && axis.visibleEnd == at(4))
        axis.scale(to: 50)
        precondition(axis.zoom == 24 && axis.span == 3600)
        axis.scale(to: 0)
        precondition(axis.zoom == 1 && axis.following && axis.visibleStart == axis.start)
    }

    private static func zoomAnchors() {
        var axis = DiagramTimeline()
        axis.update(snapshot(0))
        axis.scale(to: 4)
        precondition(axis.following && axis.visibleStart == at(-360))
        axis.seek(to: 0.5) // -900 ... -540
        axis.scale(to: 8) // Keep the midpoint at -720.
        precondition(axis.visibleStart == at(-810) && axis.visibleEnd == at(-630))
        axis.scale(to: 4)
        axis.cursor = at(-810) // Keep this cursor at 25% of the visible width.
        axis.scale(to: 8)
        precondition(axis.cursor == at(-810) && axis.visibleStart == at(-855) && axis.visibleEnd == at(-675))
        axis.update(snapshot(720)) // The old viewport now crosses the left edge of available data.
        precondition(axis.visibleStart == at(-720) && axis.cursor == nil)
    }

    private static func frozenBackfill() {
        var axis = DiagramTimeline()
        axis.update(snapshot(0, closes: [-1380, -120, 0]))
        axis.scale(to: 4)
        axis.cursor = at(-120)
        axis.toggleLock()
        axis.scale(to: 12)
        axis.pan(by: -3600)
        axis.seek(to: 0)
        let fresh = snapshot(120, closes: [-120, -60, 0, 60, 120])
        axis.update(fresh)
        axis.update(fresh) // Duplicate polls must not duplicate points.
        precondition(axis.locked && axis.cursor == at(-120) && axis.latest?.now == fresh.now)
        precondition(axis.zoom == 4 && axis.visibleStart == at(-360) && axis.visibleEnd == at(0))
        // The old left edge survives eviction, the gap fills, and newer closes stay outside.
        precondition(axis.series[60]?.map(\.end) == [-1380, -120, -60, 0].map(at))
        axis.toggleLock()
        precondition(!axis.locked && axis.following && axis.visibleEnd == at(120))
        precondition(axis.zoom == 4 && axis.visibleStart == at(-240) && axis.series == fresh.series)
    }

    private static func changedServerWindow() {
        var axis = DiagramTimeline()
        axis.update(snapshot(0, closes: [-1260, 0]))
        axis.scale(to: 4)
        axis.seek(to: 0)
        axis.cursor = at(-1260)
        axis.toggleLock()
        let fresh = snapshot(120, hours: 96, closes: [-1500, -1440, -1260, 0, 120])
        axis.update(fresh)
        precondition(axis.hours == 24 && axis.visibleStart == at(-1440) && axis.visibleEnd == at(-1080))
        precondition(axis.series[60]?.map(\.end) == [at(-1260), at(0)])
        axis.toggleLock()
        precondition(axis.hours == 96 && axis.zoom == 1 && axis.following && axis.cursor == nil)
        precondition(axis.visibleStart == at(120 - 96 * 60) && axis.visibleEnd == at(120))
        precondition(axis.series == fresh.series)
    }
}
