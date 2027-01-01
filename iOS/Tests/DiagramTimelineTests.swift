import Foundation

// Foundation-only checks. No camera, network or personal app settings are used.
@main
struct DiagramTimelineTests {
    static func main() {
        navigation()
        zoomAnchors()
        pinchAnchors()
        frozenBackfill()
        changedServerWindow()
        traceFocus()
        displayPreferences()
        restoredViewport()
        restoredLock()
        integralMeasurement()
        integralSelection()
        print("Diagram navigation, zoom anchors, locked backfill, window changes and preference recovery passed")
        print("Diagram integral clipping, gaps and endpoint dragging passed")
    }

    private static func integralMeasurement() {
        let points = [
            DiagramPoint(end: at(0), l5: 0.2, s5: 0.8),
            DiagramPoint(end: at(2), l5: 0.6, s5: 0.4),
            DiagramPoint(end: at(4), l5: 0.4, s5: 0.6),
            DiagramPoint(end: at(8), l5: 0.9, s5: 0.1)
        ]
        func check(_ area: DiagramIntegral, _ l5: Double, _ s5: Double, _ covered: Double) {
            precondition(abs(area.l5 - l5) < 1e-10 && abs(area.s5 - s5) < 1e-10)
            precondition(abs(area.covered - covered) < 1e-10)
        }
        check(.measure(points, minutes: 2, from: at(0), to: at(8)), 1.8, 2.2, 4)
        check(.measure(points, minutes: 2, from: at(1), to: at(3)), 1.05, 0.95, 2)
        check(.measure(points, minutes: 2, from: at(4), to: at(8)), 0, 0, 0)
        check(.measure(points, minutes: 2, from: at(2), to: at(1)), 0, 0, 0)
        check(.measure([], minutes: 2, from: at(0), to: at(8)), 0, 0, 0)
        check(.measure([points[0]], minutes: 2, from: at(0), to: at(8)), 0, 0, 0)
        // A valid segment after the gap still contributes. The two scores are independent.
        let resumed = points + [DiagramPoint(end: at(10), l5: 0.7, s5: 0.5)]
        check(.measure(resumed, minutes: 2, from: at(-2), to: at(12)), 3.4, 2.8, 6)
        let half = at(8).addingTimeInterval(30)
        check(.measure(resumed, minutes: 2, from: half, to: at(9)), 0.4125, 0.125, 0.5)
    }

    private static func integralSelection() {
        var selection = DiagramIntegralSelection()
        let visible = at(0)...at(10)
        let later = at(20)...at(30)
        precondition(!selection.isFixed && selection.range(in: visible) == visible)
        selection.move(start: true, to: at(2).addingTimeInterval(31), in: visible)
        precondition(selection.isFixed && selection.range(in: visible) == (at(3)...at(10)))
        selection.move(start: false, to: at(8).addingTimeInterval(29), in: visible)
        precondition(selection.range(in: later) == (at(3)...at(8)))
        selection.move(start: true, to: at(12), in: visible)
        precondition(selection.range(in: visible) == (at(7)...at(8)))
        selection.set(at(3)...at(8))
        selection.move(start: false, to: at(0), in: visible)
        precondition(selection.range(in: visible) == (at(3)...at(4)))
        selection.move(start: true, to: at(-1), in: visible)
        selection.move(start: false, to: at(15), in: visible)
        precondition(selection.range(in: visible) == visible)
        selection.follow()
        precondition(!selection.isFixed && selection.range(in: later) == later)
        let zoomed = at(0).addingTimeInterval(5)...at(10).addingTimeInterval(-5)
        selection.move(start: false, to: at(10), in: zoomed)
        precondition(selection.range(in: zoomed) == zoomed)
        selection.set(at(-5)...at(6))
        selection.move(start: false, to: at(8), in: visible)
        precondition(selection.range(in: visible) == (at(-5)...at(8)))
        selection.move(start: true, to: at(25), in: later)
        precondition(selection.range(in: later) == (at(-5)...at(8)))
    }

    private static func displayPreferences() {
        let suite = "DiagramTimelineTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = URL(string: "http://192.168.1.33:26388/")!
        let other = URL(string: "http://192.168.1.33:26389/")!
        func reopen() -> DiagramPreferences {
            DiagramPreferences.load(for: server, in: UserDefaults(suiteName: suite)!)
        }

        let initial = reopen()
        let f = initial.filters
        precondition(f.descending && f.split && f.long && f.short && !f.expanded && !f.showCycles)
        precondition(initial.zoom == 1 && !initial.folded && initial.showTrace)
        precondition(initial.hours == nil && initial.selectedRule == nil)
        precondition(initial.topPeriod == nil && !initial.locked && initial.cursor == nil && initial.rightEdge == nil)
        precondition(f.visible == [60, 30, 20, 15, 12, 10, 6, 5, 4, 3, 2, 1])
        precondition(f.ordered(DiagramPeriods.base) == f.visible)
        precondition(f.ordered(DiagramPeriods.extra) == [48, 45, 40, 36, 32, 24, 18, 16, 9, 8])
        let cycles = (1...60).reversed().filter { 1440 % $0 != 0 }
        precondition(cycles.count == 38 && f.ordered(DiagramPeriods.cycles) == cycles)

        var chosen = initial
        chosen.filters.descending = false
        chosen.filters.selected = [60, 8, 59, 1, 45, 7]
        chosen.filters.split = false
        chosen.filters.long = false
        chosen.filters.expanded = true
        chosen.filters.showCycles = true
        chosen.filters.legendPeriod = 59
        chosen.filters.dailyTop = 16
        chosen.filters.cycleTop = 37
        chosen.zoom = 14
        chosen.folded = true
        chosen.showTrace = false
        chosen.selectedRule = String(repeating: "a", count: 32)
        chosen.hours = 168
        chosen.locked = true
        chosen.topPeriod = 45
        chosen.rightEdge = at(-60)
        chosen.cursor = at(-120)
        let before = DiagramTimeline.Viewport(hours: 168, zoom: 4, rightEdge: at(-300), cursor: at(-480))
        chosen.beforeFocus = .init(filters: f, viewport: before, showTrace: true, topPeriod: 30)
        chosen.save(for: server, in: defaults)
        let restored = reopen()
        precondition(restored == chosen && restored.filters.visible == [1, 7, 8, 45, 59, 60])
        precondition(restored.filters.activeExtras == DiagramPeriods.cycles)
        var reversed = restored.filters
        reversed.sort(descending: true)
        precondition(reversed.selected == restored.filters.selected)
        precondition(reversed.legendPeriod == nil && reversed.dailyTop == nil && reversed.cycleTop == nil)
        precondition(DiagramPreferences.load(for: other, in: defaults) == initial)
        var chart = DiagramTimeline(preferences: restored)
        precondition(chart.historyNeeded(for: 96) == 168)
        chart.update(snapshot(15, hours: 168))
        precondition(chart.locked && chart.zoom == 14 && chart.cursor == at(-120))
        precondition(chart.visibleStart == at(-780) && chart.visibleEnd == at(-60))
        precondition(chart.historyNeeded(for: 96) == nil)

        chosen.filters.long = true
        chosen.filters.short = false
        chosen.filters.split = true
        chosen.filters.descending = true
        chosen.zoom = 24
        chosen.hours = 6
        chosen.selectedRule = nil
        chosen.locked = false
        chosen.topPeriod = nil
        chosen.rightEdge = nil
        chosen.cursor = nil
        chosen.beforeFocus = nil
        chosen.save(for: server, in: defaults)
        precondition(reopen() == chosen && reopen().filters.visible == [60, 59, 45, 8, 7, 1])

        // Keep valid choices even if a restored value is out of range.
        chosen.filters.selected = [-1, 0, 15, 61]
        chosen.topPeriod = 45
        chosen.filters.long = false
        chosen.zoom = 25
        chosen.hours = 169
        chosen.save(for: server, in: defaults)
        let repaired = reopen()
        precondition(repaired.filters.visible == [15] && repaired.filters.long && repaired.filters.short)
        precondition(repaired.topPeriod == nil)
        precondition(repaired.filters.legendPeriod == nil)
        precondition(repaired.zoom == 1 && repaired.hours == nil && repaired.folded)
        chosen.filters.selected = []
        chosen.zoom = 0
        chosen.hours = 5
        chosen.save(for: server, in: defaults)
        let empty = reopen()
        precondition(empty.filters.selected.isEmpty && empty.zoom == 1 && empty.hours == nil)
        chosen.filters.selected = [0, 61]
        chosen.save(for: server, in: defaults)
        precondition(reopen().filters.selected == Set(DiagramPeriods.base))
    }

    private static func restoredViewport() {
        var prefs = DiagramPreferences()
        prefs.hours = 24
        prefs.zoom = 4
        prefs.rightEdge = at(-120)
        prefs.cursor = at(-240)
        var axis = DiagramTimeline(preferences: prefs)
        precondition(axis.historyNeeded(for: 6) == 24)
        precondition(axis.historyNeeded(for: 24) == nil && axis.historyNeeded(for: 48) == nil)
        var fallback = axis
        fallback.followServerHours()
        fallback.update(snapshot(0, hours: 6))
        precondition(fallback.historyNeeded(for: 6) == nil && fallback.hours == 6)
        precondition(fallback.cursor == at(-240) && fallback.zoom == 4)

        // A wider server window must not stretch the remembered phone viewport.
        axis.update(snapshot(0, hours: 48, closes: [-1500, -240, -120, 0]))
        precondition(axis.hours == 24 && axis.start == at(-1440) && axis.zoom == 4)
        precondition(!axis.following && axis.visibleStart == at(-480) && axis.visibleEnd == at(-120))
        precondition(axis.cursor == at(-240) && axis.historyNeeded(for: 6) == nil)
        axis.update(snapshot(5, hours: 48))
        precondition(axis.visibleEnd == at(-120) && axis.cursor == at(-240))

        // A later poll cannot reapply preferences after the user changes the view.
        axis.seek(to: 1)
        axis.scale(to: 8)
        axis.cursor = at(0)
        axis.update(snapshot(10, hours: 48))
        precondition(axis.following && axis.zoom == 8 && axis.cursor == at(0))
        precondition(axis.visibleStart == at(-170) && axis.visibleEnd == at(10))

        // An expired saved cursor moves to the latest minute. Keep an absent cursor absent.
        var expired = DiagramTimeline(preferences: prefs)
        expired.update(snapshot(1440))
        precondition(expired.zoom == 4 && expired.following && expired.cursor == expired.end)
        precondition(expired.visibleStart == at(1080) && expired.visibleEnd == at(1440))
        var noCursor = prefs
        noCursor.cursor = nil
        var unpinned = DiagramTimeline(preferences: noCursor)
        unpinned.update(snapshot(1440))
        precondition(unpinned.cursor == nil && unpinned.visibleEnd == unpinned.end)

        // Even if only the cursor expired, the new endpoint must be visible.
        var oldCursor = prefs
        oldCursor.rightEdge = at(-1260)
        oldCursor.cursor = at(-1500)
        oldCursor.locked = true
        var frozen = DiagramTimeline(preferences: oldCursor)
        frozen.update(snapshot(0))
        precondition(frozen.locked && frozen.zoom == 4 && frozen.cursor == frozen.end)
        precondition(frozen.visibleEnd == at(0))
        frozen.update(snapshot(30))
        precondition(frozen.locked && frozen.end == at(0) && frozen.cursor == at(0))

        noCursor.locked = true
        var frozenUnpinned = DiagramTimeline(preferences: noCursor)
        frozenUnpinned.update(snapshot(1440))
        precondition(frozenUnpinned.locked && frozenUnpinned.cursor == nil)

        prefs.rightEdge = nil
        var live = DiagramTimeline(preferences: prefs)
        live.update(snapshot(0))
        precondition(live.following && live.cursor == at(-240))
        precondition(live.rememberedEdge == at(0))
        prefs.rightEdge = live.rememberedEdge
        var pinned = DiagramTimeline(preferences: prefs)
        pinned.update(snapshot(180))
        precondition(pinned.visibleEnd == at(0) && pinned.cursor == at(-240))
        live.cursor = nil
        live.update(snapshot(180))
        precondition(live.visibleEnd == at(180) && live.cursor == nil && live.rememberedEdge == nil)
    }

    private static func restoredLock() {
        var prefs = DiagramPreferences()
        prefs.hours = 24
        prefs.locked = true
        prefs.zoom = 4
        prefs.rightEdge = at(-60)
        prefs.cursor = at(-120)
        var axis = DiagramTimeline(preferences: prefs)
        axis.update(snapshot(0, closes: [-120]))
        precondition(axis.locked && axis.end == at(0) && axis.series[60]?.count == 1)
        axis.scale(to: 1)
        axis.seek(to: 1)
        axis.update(snapshot(60, closes: [-120, -60, 60]))
        precondition(axis.locked && axis.end == at(0) && axis.cursor == at(-120))
        precondition(axis.visibleStart == at(-420) && axis.visibleEnd == at(-60))
        precondition(axis.series[60]?.map(\.end) == [at(-120), at(-60)])
        axis.toggleLock()
        precondition(!axis.locked && axis.end == at(60) && axis.series[60]?.last?.end == at(60))
        axis.seek(to: 1)
        axis.update(snapshot(90))
        precondition(!axis.locked && axis.following && axis.visibleEnd == at(90) && axis.cursor == nil)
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

    private static func pinchAnchors() {
        var axis = DiagramTimeline()
        axis.update(snapshot(0))
        let anchor = at(-1080)
        axis.scale(to: 1.5, anchor: anchor, fraction: 0.25)
        precondition(axis.zoom == 1.5 && axis.visibleStart == at(-1320) && axis.visibleEnd == at(-360))
        axis.cursor = anchor
        axis.scale(to: 4, anchor: anchor, fraction: 0.5)
        precondition(axis.visibleStart == at(-1260) && axis.visibleEnd == at(-900))
        precondition(axis.cursor == anchor)
        let pinned = axis.viewport
        axis.toggleLock()
        axis.scale(to: 6, anchor: at(-1200), fraction: 0.1)
        precondition(axis.viewport == pinned)
        axis.toggleLock()
        axis.scale(to: 32, anchor: axis.start, fraction: 0.5)
        precondition(axis.zoom == 24 && axis.visibleStart == axis.start)
        axis.scale(to: 3, anchor: axis.end, fraction: 0.5)
        precondition(axis.visibleEnd == axis.end && axis.following)
        axis.scale(to: 0.75, anchor: anchor, fraction: 0.25)
        precondition(axis.zoom == 1 && axis.visibleStart == axis.start && axis.following)
        print("Horizontal pinch anchor, fractional zoom, lock and time boundaries passed")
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
        precondition(axis.visibleEnd == at(720) && axis.cursor == axis.end && axis.zoom == 8)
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
