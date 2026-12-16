import AppKit

// MARK: - GraphTicker: shared 30 fps redraw driver (v0.4)
//
// Smooth scrolling needs repaints BETWEEN sampler ticks. One shared timer
// drives every visible GraphView; views register when they enter a window
// and unregister when they leave, so a hidden or closed window costs
// nothing. The timer only runs while at least one registered view is in a
// visible window.
// Temporary trace switch (MNM_TRACE=1) for the smoothness investigation.
enum TraceEnv {
    static let on = ProcessInfo.processInfo.environment["MNM_TRACE"] != nil
    static var last = Date()
}

final class GraphTicker {
    static let shared = GraphTicker()
    private let table = NSHashTable<GraphView>.weakObjects()
    private var timer: Timer?

    func add(_ view: GraphView) {
        table.add(view)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak table] _ in
            guard let table else { return }
            for v in table.allObjects where v.window?.isVisible == true {
                v.needsDisplay = true
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func remove(_ view: GraphView) {
        table.remove(view)
        if table.count == 0 {
            timer?.invalidate()
            timer = nil
        }
    }
}

// MARK: - GraphHoverCoordinator: crosshair synchronized across ALL graphs (v0.6)
//
// Hovering any graph draws the same vertical guide on every graph (Grafana's
// shared-crosshair behavior). The hovered moment is stored as a 0...1
// fraction of the plot width — every graph shows the same time window, so
// one fraction maps to the same moment on all of them regardless of card
// width. Views register here in viewDidMoveToWindow; each draw() reads the
// fraction and marks its own series at that time. The 30 fps GraphTicker
// already repaints everything; notify() just makes changes instant.
final class GraphHoverCoordinator {
    static let shared = GraphHoverCoordinator()
    private let table = NSHashTable<GraphView>.weakObjects()
    private weak var owner: GraphView?
    /// Hovered moment as a fraction of the plot width (0...1); nil = no hover.
    private(set) var fraction: CGFloat?

    func add(_ view: GraphView) { table.add(view) }

    func remove(_ view: GraphView) {
        table.remove(view)
        if owner === view {
            owner = nil
            fraction = nil
            notify()
        }
    }

    func set(_ view: GraphView, _ f: CGFloat) {
        owner = view
        fraction = min(1, max(0, f))
        notify()
    }

    func clearIfOwner(_ view: GraphView) {
        guard owner === view else { return }
        owner = nil
        fraction = nil
        notify()
    }

    private func notify() {
        for v in table.allObjects where v.window?.isVisible == true {
            v.needsDisplay = true
        }
    }
}

// MARK: - GraphView: multi-series live chart (v0.3, smooth-scrolling v0.4)
//
// Design goals, all user-visible:
//  - several series on one chart, each in its own color, each auto-scaled
//    independently, so series of very different magnitude (e.g. net rx vs
//    tx, chip vs GPU power) all stay visible;
//  - x axis = time (relative: "-2m … now"), y axis = values; both drawn as
//    tick labels over a very light grid that does not disturb viewing;
//  - data is anchored to the LEFT at a fixed per-sample step: when the app
//    starts, the line grows from the left edge instead of stretching across
//    the whole chart (the old chart divided by the current sample count, so
//    early data spanned the full width);
//  - v0.4 smoothness: once the buffer is full the whole chart slides left
//    by a fraction of one sample step between ticks (30 fps ticker), and
//    while the buffer is still filling the newest segment grows into place
//    instead of teleporting — no more 5 Hz stepping at the 0.2 s interval;
//  - v0.4 timeframe: the visible sample count is derived live from
//    Settings.graphWindowSeconds, so the timeframe dropdown affects every
//    graph without rebuilding anything;
//  - v0.8: the in-plot legend row was REMOVED — it duplicated the card's
//    value row; per-series current values now appear only in hover chips;
//  - v0.16j: no stutter at any timeframe — the body scroll uses the
//    UNCLAMPED interval fraction (a late sampler tick used to freeze the
//    line for the whole overflow), and the newest segment is extrapolated
//    along its own trend to the plot's right edge between samples, so the
//    head keeps moving and corrects itself when the next value lands; the
//    plot also stops 24 pt short of the card border (was 6).
final class GraphView: NSView {
    /// v0.13: the fixed height constraint from WidgetUI.graph(...), kept so
    /// the main window can adapt graph heights to the viewport.
    var heightConstraint: NSLayoutConstraint?

    struct Series {
        var name: String
        var color: NSColor
        var values: [Double]
        /// Current-value text for hover chips, e.g. "12.3 MB/s".
        var format: (Double) -> String
        /// Compact text for y-axis ticks, e.g. "1.2M".
        var axisFormat: (Double) -> String
    }

    private var series: [Series] = []
    private var fixedMax: Double?          // nil = auto-scale per series
    private let secondsPerSample: () -> Double
    /// When the most recent setSeries() arrived — the animation clock (v0.4).
    private var lastTick = Date()
    /// v0.16s: the DISPLAYED scroll offset, a first-order low-pass of the
    /// target (phase × dx). A jittery tick rate makes the raw target stall
    /// (phase clamps) then hop (index shift with phase < 1); filtering turns
    /// both into deceleration/acceleration, so the body never jumps.
    private var scrollShown: CGFloat? = nil
    private var lastDraw = Date()
    /// v0.16t: ABSOLUTE sample position (index of the newest sample, ever).
    /// The windowed count resets at cap, which made the scroll target a
    /// sawtooth (ramp, collapse, ramp): the low-pass then eased RIGHT on
    /// every tick before the new ramp pushed LEFT — the visible jitter. With
    /// the absolute position the target only ever grows: scroll =
    /// (samplePos + phase − (cap−1))·dx, continuous across ticks.
    private var samplePos: Double = -1
    /// v0.16t fix: window-relative indices (0…cap−1) have to be lifted onto
    /// the same absolute coordinate the scroll uses, or the whole curve sits
    /// `overflow · dx` left of the head (the "empty right half" bug). Set
    /// once per draw: cap−1 ↔ samplePos when full, 0 while filling.
    private var pointIndexOffset: Int = 0
    /// v0.16p: measured tick period (EMA) — the phase between ticks advances
    /// at the REAL sampler rate, not the configured one, so late/early ticks
    /// keep the scroll continuous instead of snapping back.
    private var tickPeriod: Double = 0
    /// v0.16r: per-series head easing. When a new sample disagrees with the
    /// trend the tip predicted, the head eases from the predicted value to the
    /// real one over ~80 % of a tick instead of snapping: `headFrom` = the tip
    /// value at the last draw, `headTo` = the new sample, `headShown` = the
    /// tip value currently on screen (fed back as the next `from`).
    private var headFrom: [Double] = []
    private var headTo: [Double] = []
    private var headStart: [Date] = []
    private var headShown: [Double] = []
    /// v0.16l: settings changes (padding, smoothing, averaging, timeframe)
    /// repaint immediately instead of waiting for the next sampler tick.
    private var settingsObserver: Any?

    // v0.6: the plot's horizontal insets are shared with PerCoreView so the
    // per-core bars line up vertically with the graphs above/below them, and
    // so nothing (chips, labels) is ever drawn past the right edge.
    /// v0.16m: padding = the clearance between the last value (the head) and
    /// the plot's right edge / card border — and the ONLY place it applies.
    /// (v0.16l added it to all four insets, which just shrank every graph.)
    static var padding: CGFloat {
        CGFloat(max(0, min(64, SettingsStore.shared.settings.graphPadding)))
    }
    static let plotLeftMargin: CGFloat = 36
    /// v0.16j: the plot stops well before the card border — the newest value
    /// (and the "now" head) used to end 6 pt from the edge and read as
    /// touching it. This is the GRAPH BOX border: v0.16o the clearance
    /// setting pulls only the "now" head in from it, the box never moves.
    static let plotRightMargin: CGFloat = 24
    /// v0.16o: how far the "now" head (tip, now line, newest sample, time
    /// ticks) stops short of the graph box's right border — creating the
    /// space between the last value and the box.
    static var headGap: CGFloat {
        CGFloat(max(0, min(64, SettingsStore.shared.settings.graphPadding)))
    }

    /// The plotting area (excludes the y-axis label gutter and x-axis strip).
    private var plotRect: NSRect {
        NSRect(x: Self.plotLeftMargin, y: 3,
               width: bounds.width - Self.plotLeftMargin - Self.plotRightMargin,
               height: bounds.height - 14 - 3)
    }

    init(fixedMax: Double? = nil,
         secondsPerSample: @escaping () -> Double = { SettingsStore.shared.settings.refreshInterval }) {
        self.fixedMax = fixedMax
        self.secondsPerSample = secondsPerSample
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// v0.12: switch between per-series autoscale (nil) and one shared
    /// absolute scale — the frequency chart needs all clock series on the
    /// same axis. No-op when unchanged.
    func setFixedMax(_ m: Double?) {
        guard m != fixedMax else { return }
        fixedMax = m
        needsDisplay = true
    }

    /// v0.4: samples the chart displays, read live from settings so the
    /// timeframe dropdown affects every graph (same formula as History.capacity).
    private var windowSamples: Int {
        let sps = max(0.05, secondsPerSample())
        let want = Int(ceil(SettingsStore.shared.settings.graphWindowSeconds / sps))
        return min(History.maxSamples, max(8, want))
    }

    func setSeries(_ s: [Series]) {
        let cap = windowSamples
        series = s.map { var copy = $0
            if copy.values.count > cap { copy.values = Array(copy.values.suffix(cap)) }
            return copy }
        // Called once per sampler tick: restart the animation clock even when
        // values are unchanged, so flat signals keep scrolling instead of
        // freezing at the last frame.
        // v0.16p: accept a tick only once its interval has elapsed (>= 90 %).
        // A late tick resets the phase to 0 while the body has already reached
        // the shift boundary — continuous. An EARLY tick leaves the clock
        // alone, so the phase keeps running and the buffer shift stays
        // continuous too. v0.16n's overshoot carry re-anchored to `now`,
        // which snapped the line back on the next on-time tick.
        let now = Date()
        let elapsed = now.timeIntervalSince(lastTick)
        // v0.16r: start the head easing for every series: `from` = the tip
        // value shown at the last draw, `to` = the new sample.
        for (si, s) in series.enumerated() {
            guard let nv = s.values.last else { continue }
            if headShown.count <= si {
                headFrom.append(nv); headTo.append(nv)
                headStart.append(now); headShown.append(nv)
            } else {
                headFrom[si] = headShown[si]
                headTo[si] = nv
                headStart[si] = now
            }
        }
        let configured = max(0.05, secondsPerSample())
        let period = max(0.05, tickPeriod > 0 ? tickPeriod : configured)
        // v0.16s: the gate uses the CONFIGURED rate, never the EMA. With the
        // EMA in the gate it self-locked: accepted intervals of 1.0 s pushed
        // the EMA to its clamp, the gate then rejected every 0.5 s call, and
        // the phase stalled at its clamp half of every second — the leftward
        // jumps at full scroll. The EMA now only feeds the phase denominator.
        if elapsed >= configured * 0.9 {
            // v0.16p: seed/refresh the measured period, but never trust a
            // first interval that spans a long gap (startup, hidden view) —
            // seeding the EMA with 60 s once froze the phase forever.
            // v0.16s: the gate uses the CONFIGURED rate, never the EMA, and
            // the EMA leans HARD (60 %) on the measured interval so the
            // phase denominator tracks the real tick rate within a tick or
            // two. With the old 30 % lean plus a 1.6×-configured clamp the
            // EMA lagged behind a rate change (0.5 s → 1 s under load), the
            // phase clamped at 1.05 early in every interval and the body
            // stalled before each hop — the leftward jumps at full scroll.
            if tickPeriod > 0 {
                tickPeriod = tickPeriod * 0.4 + elapsed * 0.6
            } else if elapsed < configured * 3 {
                tickPeriod = elapsed
            } else {
                tickPeriod = configured
            }
            tickPeriod = min(max(tickPeriod, configured * 0.5), configured * 4)
            lastTick = now
            // v0.16t: advance the absolute sample position with the tick.
            if samplePos < 0 {
                samplePos = Double(series.first?.values.count ?? 1) - 1
            } else {
                samplePos += 1
            }
            if TraceEnv.on {
                FileHandle.standardError.write(
                    "setSeries view=\(ObjectIdentifier(self).hashValue % 1000) n=\(series.count) period=\(String(format: "%.3f", tickPeriod)) elapsed=\(String(format: "%.3f", elapsed))\n".data(using: .utf8)!)
            }
        }
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            lastTick = Date()   // resync: a view that was off-screen must not
                                // animate a jump for the time it was hidden
            GraphTicker.shared.add(self)
            GraphHoverCoordinator.shared.add(self)
            if settingsObserver == nil {
                settingsObserver = NotificationCenter.default.addObserver(
                    forName: .settingsDidChange, object: nil, queue: .main) { [weak self] _ in
                    self?.needsDisplay = true
                }
            }
        } else {
            GraphTicker.shared.remove(self)
            GraphHoverCoordinator.shared.remove(self)
        }
    }

    override var isFlipped: Bool { true }

    // MARK: hover crosshair (v0.6 — synchronized across all graphs)
    //
    // The hovered moment is a fraction of the plot width owned by
    // GraphHoverCoordinator: every registered graph reads it in draw() and
    // draws the guide + value chips at that moment (Grafana's shared
    // crosshair). Per-view state would only ever highlight the hovered one.

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let plot = plotRect
        guard plot.width > 20 else { return }
        let headW = max(4, plot.width - Self.headGap)
        if p.x >= plot.minX && p.x <= plot.maxX {
            let f = (p.x - plot.minX) / headW
            if let cur = GraphHoverCoordinator.shared.fraction, abs(cur - f) > 0.0005 {
                GraphHoverCoordinator.shared.set(self, f)
            } else if GraphHoverCoordinator.shared.fraction == nil {
                GraphHoverCoordinator.shared.set(self, f)
            }
        } else {
            GraphHoverCoordinator.shared.clearIfOwner(self)
        }
    }

    override func mouseExited(with event: NSEvent) {
        GraphHoverCoordinator.shared.clearIfOwner(self)
    }

    // MARK: drawing

    private static let gridAlpha: CGFloat = 0.10   // "very light" grid

    /// Smooth-step easing for the newest segment growing into place (v0.4).
    private static func easeOutCubic(_ t: Double) -> Double {
        let u = 1 - t
        return 1 - u * u * u
    }

    private func drawText(_ text: String, at point: NSPoint, font: NSFont,
                          color: NSColor, alignRightTo: CGFloat? = nil) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attrs)
        var p = point
        if let right = alignRightTo { p.x = right - size.width }
        (text as NSString).draw(at: p, withAttributes: attrs)
    }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds
        guard bounds.width > 60, bounds.height > 28 else { return }

        // Layout: y-axis value labels on the left, x-axis time labels below.
        let plot = plotRect
        guard plot.width > 20, plot.height > 12 else { return }

        // Plot background.
        NSColor(calibratedWhite: 0.5, alpha: 0.06).setFill()
        plot.fill()

        // v0.16o: the data/now head stops `headGap` short of the box border;
        // the box (background, axes, y labels) keeps its full width — only
        // the "now" point pulls back, making the space.
        let head = NSRect(x: plot.minX, y: plot.minY,
                          width: max(4, plot.width - Self.headGap), height: plot.height)

        let sps = max(0.05, secondsPerSample())
        let cap = windowSamples
        let windowSeconds = Double(max(1, cap - 1)) * sps
        let tickFont = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular)
        let tickColor = NSColor.tertiaryLabelColor
        let gridColor = NSColor.tertiaryLabelColor.withAlphaComponent(Self.gridAlpha)

        // Per-series scale (fixed, or autoscaled with 15% headroom).
        var maxVs: [Double] = []
        for s in series {
            var m = fixedMax ?? (s.values.max() ?? 0) * 1.15
            if !(m > 0) { m = 1 }   // empty/flat data: keep a sane scale
            maxVs.append(m)
        }

        // --- grid + axis tick labels ---
        let yTickCount = plot.height >= 52 ? 4 : (plot.height >= 30 ? 3 : 2)
        let primaryFormat = series.first?.axisFormat ?? { String(format: "%.0f", $0) }
        let yMax = maxVs.first ?? 100   // axis labels follow the first series' scale
        for t in 0..<yTickCount {
            let frac = Double(t) / Double(max(1, yTickCount - 1))   // 0 bottom … 1 top
            let y = (plot.maxY - CGFloat(frac) * plot.height).rounded() + 0.5
            gridColor.setStroke()
            let hLine = NSBezierPath()
            hLine.lineWidth = 1
            hLine.move(to: NSPoint(x: plot.minX, y: y))
            hLine.line(to: NSPoint(x: plot.maxX, y: y))
            hLine.stroke()
            drawText(primaryFormat(yMax * frac), at: NSPoint(x: 0, y: y - 4), font: tickFont,
                     color: tickColor, alignRightTo: plot.minX - 4)
        }

        let xTickCount = plot.width >= 320 ? 5 : 3
        for t in 0..<xTickCount {
            let frac = Double(t) / Double(max(1, xTickCount - 1))   // 0 left … 1 right
            let x = (head.minX + CGFloat(frac) * head.width).rounded() + 0.5
            gridColor.setStroke()
            let vLine = NSBezierPath()
            vLine.lineWidth = 1
            vLine.move(to: NSPoint(x: x, y: plot.minY))
            vLine.line(to: NSPoint(x: x, y: plot.maxY))
            vLine.stroke()
            let label = Self.timeLabel((1 - frac) * windowSeconds)
            let size = (label as NSString).size(withAttributes: [.font: tickFont])
            // Keep edge labels inside the view: first left-aligned, last right-aligned.
            var tx = x - size.width / 2
            if t == 0 { tx = plot.minX }
            if t == xTickCount - 1 { tx = head.maxX - size.width }
            drawText(label, at: NSPoint(x: tx, y: plot.maxY + 3), font: tickFont, color: tickColor)
        }

        // Axis lines (left + bottom), slightly stronger than the grid.
        NSColor.tertiaryLabelColor.withAlphaComponent(0.45).setStroke()
        let axes = NSBezierPath()
        axes.lineWidth = 1
        axes.move(to: NSPoint(x: plot.minX - 0.5, y: plot.minY))
        axes.line(to: NSPoint(x: plot.minX - 0.5, y: plot.maxY + 0.5))
        axes.line(to: NSPoint(x: plot.maxX, y: plot.maxY + 0.5))
        axes.stroke()

        // --- series ---
        guard !series.isEmpty else { return }
        let dx = head.width / CGFloat(max(1, cap - 1))   // FIXED step: left-anchored

        // v0.4 smooth scrolling: `frac` is the fraction of the current sample
        // interval elapsed since the last tick. Once the buffer is full, the
        // whole chart slides left by frac*dx between ticks. Continuity: at
        // frac=1 the offset is exactly dx, and when the next sample arrives
        // every index shifts down by one while frac resets to 0 — the line
        // never jumps. While the buffer is still filling (frac used for the
        // newest-segment growth animation below) there is no scroll offset.
        //
        // v0.16j: the BODY scroll uses `fracRaw`, the UNCLAMPED interval
        // fraction (capped at 2). Clamping at 1 froze the line for the whole
        // overflow whenever the sampler tick arrived late (a busy main
        // thread) — the visible stutter. Unclamped, the body simply keeps
        // sliding left until the tick shifts the buffer, at any timeframe.
        let elapsed = Date().timeIntervalSince(lastTick)
        // v0.16l: "Smooth graphs" OFF = classic stepped rendering — the line
        // moves only on sampler ticks; no inter-sample scroll, no trend tip,
        // no newest-segment growth animation.
        let smooth = SettingsStore.shared.settings.smoothGraphs
        // v0.16p: the phase advances at the MEASURED tick rate.
        let period = max(0.05, min(tickPeriod > 0 ? tickPeriod : sps, sps * 4))
        // v0.16q: ONE continuous sample position drives everything —
        // s = (n−1) + phase. The scroll offset (full phase) and the tip
        // (fill phase) both derive from it, so a tick (n+1, phase→0) moves
        // s by (1 − phase) ∈ [−0.05, +0.1] samples and the curve stays
        // monotonic in BOTH phases. The old split jumped back twice: the
        // growth animation collapsed the newest point onto the previous one
        // at every tick (fill phase), and the full-phase scroll only reset
        // continuously when a tick was accepted at phase exactly 1.
        let phase = smooth ? min(1.05, max(0.0, elapsed / period)) : 0
        if TraceEnv.on && Date().timeIntervalSince(TraceEnv.last) > 0.5 {
            TraceEnv.last = Date()
            var extra = ""
            if headFrom.count > 0 {
                extra = " from=\(String(format: "%.1f", headFrom[0])) to=\(String(format: "%.1f", headTo[0])) shown=\(String(format: "%.1f", headShown[0])) age=\(String(format: "%.2f", Date().timeIntervalSince(headStart[0])))"
            }
            FileHandle.standardError.write(
                "trace view=\(ObjectIdentifier(self).hashValue % 1000) n=\(series.count) tickPeriod=\(String(format: "%.3f", tickPeriod)) elapsed=\(String(format: "%.3f", elapsed)) phase=\(String(format: "%.3f", phase))\(extra)\n".data(using: .utf8)!)
        }

        // v0.16s: low-pass the scroll toward its target (τ ≈ 0.12 s).
        // v0.16t: the target is the ABSOLUTE position (never resets at cap),
        // so it is monotonic and the filter has no sawtooth to chase.
        let n0 = series.first?.values.count ?? 0
        if samplePos >= 0, Double(n0) < min(Double(cap), samplePos + 1) {
            samplePos = Double(n0 - 1)   // resync: window change, sampler reset
        }
        let scrollTarget: CGFloat =
            (n0 >= cap && samplePos >= 0)
            ? CGFloat(samplePos + phase - Double(cap - 1)) * dx : 0
        pointIndexOffset = (n0 >= cap && samplePos >= 0)
            ? Int(samplePos) - (cap - 1) : 0
        let nowD = Date()
        let dtD = min(0.5, max(0.0, nowD.timeIntervalSince(lastDraw)))
        lastDraw = nowD
        if scrollShown == nil { scrollShown = scrollTarget }
        let lf = CGFloat(1.0 - exp(-Double(dtD) / 0.12))
        scrollShown = scrollShown! + (scrollTarget - scrollShown!) * lf

        func point(_ s: Series, _ i: Int, _ maxV: Double, scroll: CGFloat) -> NSPoint {
            pointV(s, i, s.values[i], maxV, scroll: scroll)
        }
        func pointV(_ s: Series, _ i: Int, _ v0: Double, _ maxV: Double,
                    scroll: CGFloat) -> NSPoint {
            let x = plot.minX + CGFloat(i + pointIndexOffset) * dx - scroll
            let v = min(max(0, v0), maxV)
            let y = plot.maxY - CGFloat(v / maxV) * plot.height
            return NSPoint(x: x, y: y)
        }

        // Clip so the sliding-out oldest points and the y-axis labels never
        // overlap while scrolling.
        NSGraphicsContext.current?.saveGraphicsState()
        NSBezierPath(rect: plot).addClip()

        for (si, s) in series.enumerated() {
            guard !s.values.isEmpty else { continue }
            let maxV = maxVs[si]
            let n = s.values.count
            let full = n >= cap
            // v0.16q: the scroll IS the phase once the buffer is full.
            let scroll = scrollShown ?? (full ? CGFloat(phase) * dx : 0)

            // v0.16r: the head value on screen. k = 1 once the ease finished
            // (≈1.5 ticks, so the correction visibly lingers), meaning a
            // sample that agrees with the trend animates nothing while a big
            // disagreement glides; each tick re-anchors `from` to the value
            // currently shown, so consecutive corrections chain smoothly.
            let dur = max(0.2, period * 1.5)
            let k = (smooth && headStart.count > si)
                ? Self.easeOutCubic(min(1.0, max(0.0,
                    Date().timeIntervalSince(headStart[si]) / dur)))
                : 1.0
            let headV = (smooth && headFrom.count > si)
                ? headFrom[si] + (headTo[si] - headFrom[si]) * k
                : s.values[n - 1]

            // Points to draw; while filling, the newest point animates from
            // the previous point's position into place (grows over the first
            // 60% of the interval, then rests until the next sample).
            var pts: [NSPoint] = []
            // v0.7 decimate, v0.16k bucket-AVERAGE: on long timeframes the
            // ring holds far more samples than the plot has pixels (6 h @
            // 0.5 s = 43 200 points across ~460 px) and a raw polyline
            // degenerates into a noise band. Averaging buckets down to ~2.5
            // points per pixel keeps the line readable; the Settings ▸
            // General checkbox turns it off (raw samples, old behavior).
            // The exact newest sample is always the final point, so the
            // head — and the trend extrapolation built on it — stay true.
            let target = max(64, Int(plot.width * 2.5))
            let avg = SettingsStore.shared.settings.graphAvgPoints && n > target
            if !avg {
                pts.reserveCapacity(n)
                for i in 0..<n { pts.append(point(s, i, maxV, scroll: scroll)) }
            } else {
                let step = Int(ceil(Double(n) / Double(target)))
                pts.reserveCapacity(n / step + 2)
                var i = 0
                var lastCenter = -1
                while i < n {
                    let j = min(n, i + step)
                    var sum = 0.0
                    for k in i..<j { sum += s.values[k] }
                    let center = (i + j - 1) / 2
                    pts.append(pointV(s, center, sum / Double(j - i), maxV, scroll: scroll))
                    lastCenter = center
                    i = j
                }
                if lastCenter != n - 1 { pts.append(point(s, n - 1, maxV, scroll: scroll)) }
            }
            // v0.16q: the fill-phase growth animation is gone — the tip
            // riding the continuous position (below) IS the growth, and
            // collapsing the newest point onto the previous one at every
            // tick was the fill-phase jump back.

            // v0.16r: while the head eases, the newest sample's point sits at
            // the eased value — the correction becomes a short glide.
            if k < 1.0, !pts.isEmpty {
                let hy = plot.maxY - CGFloat(min(max(0, headV), maxV) / maxV) * plot.height
                pts[pts.count - 1].y = hy
            }

            // v0.16j: the line never waits for the next sample. The newest
            // segment is extended along its OWN trend out to the plot's right
            // edge ("now"), so the head keeps advancing between ticks at every
            // timeframe; when the next sample lands, the extrapolation is
            // replaced by the real value — the curve corrects itself.
            let lastV = s.values[n - 1]
            let slopeV = n >= 2 ? s.values[n - 1] - s.values[n - 2] : 0
            let tipX: CGFloat
            let tipV: Double
            if smooth {
                // The tip rides s = (n−1) + phase: while filling it slides
                // from the previous sample toward the next position; once
                // the buffer is full the scroll cancels it and the tip rests
                // pinned at head.maxX ("now"). Its value eases from the
                // predicted head to the real sample (v0.16r).
                tipX = min(head.maxX,
                           plot.minX + CGFloat(samplePos + phase) * dx - scroll)
                tipV = min(max(0, headV + slopeV * phase), maxV)
                if headShown.count > si { headShown[si] = tipV }
            } else {
                tipX = pts[pts.count - 1].x   // head rests on the last sample
                tipV = lastV
            }
            pts.append(NSPoint(x: tipX,
                               y: plot.maxY - CGFloat(tipV / maxV) * plot.height))

            // Area fill only for a single series (multi-series stays lines so
            // every series remains readable).
            if series.count == 1 {
                let fill = NSBezierPath()
                fill.move(to: NSPoint(x: plot.minX, y: plot.maxY))
                for p in pts { fill.line(to: p) }
                fill.line(to: NSPoint(x: pts[pts.count - 1].x, y: plot.maxY))
                fill.close()
                s.color.withAlphaComponent(0.16).setFill()
                fill.fill()
            }

            let line = NSBezierPath()
            line.lineWidth = 1.5
            line.lineJoinStyle = .round
            for (i, p) in pts.enumerated() {
                if i == 0 { line.move(to: p) } else { line.line(to: p) }
            }
            s.color.setStroke()
            line.stroke()

            // "Now" dot at the newest sample.
            let last = pts[pts.count - 1]
            s.color.setFill()
            NSBezierPath(ovalIn: NSRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)).fill()

            // v0.16r: BOLD target dot at the true newest sample (white halo +
            // solid core). It lands the instant the sample does; the line's
            // head eases toward it over the tick, so a value that disagrees
            // with the trend reads as the curve catching up to the marker
            // instead of the line teleporting. Settings → "Last-value dots".
            if SettingsStore.shared.settings.showHeadDots {
                let tx = plot.minX + CGFloat(samplePos) * dx - scroll
                let ty = plot.maxY
                    - CGFloat(min(max(0, s.values[n - 1]), maxV) / maxV) * plot.height
                NSColor(calibratedWhite: 1.0, alpha: 0.9).setFill()
                NSBezierPath(ovalIn: NSRect(x: tx - 4.25, y: ty - 4.25, width: 8.5, height: 8.5)).fill()
                s.color.setFill()
                NSBezierPath(ovalIn: NSRect(x: tx - 3, y: ty - 3, width: 6, height: 6)).fill()
            }
        }

        NSGraphicsContext.current?.restoreGraphicsState()

        // v0.8: the old legend row ("• CPU 13 %") duplicated the value row
        // above every graph, so it is gone — current values live in the
        // card's value row; per-series values on demand in the hover chips.

        // --- hover crosshair (v0.6, Grafana shared-crosshair): vertical
        // guide + marker dot + value chip where it crosses each series' line.
        // Driven by GraphHoverCoordinator, so hovering ANY graph draws the
        // guide on ALL of them at the same moment. Drawn last so it sits
        // above the lines.
        if let hf = GraphHoverCoordinator.shared.fraction {
            let headW = max(4, plot.width - Self.headGap)
            let hx = plot.minX + hf * headW
            let guideX = hx.rounded() + 0.5
            NSColor.secondaryLabelColor.withAlphaComponent(0.5).setStroke()
            let guide = NSBezierPath()
            guide.lineWidth = 1
            guide.move(to: NSPoint(x: guideX, y: plot.minY))
            guide.line(to: NSPoint(x: guideX, y: plot.maxY))
            guide.stroke()

            struct Chip { var y: CGFloat; var text: String }
            var chips: [Chip] = []
            for (si, s) in series.enumerated() {
                let n = s.values.count
                guard n > 0 else { continue }
                let maxV = maxVs[si]
                let full = n >= cap
                let scroll = scrollShown ?? (full ? CGFloat(phase) * dx : 0)
                // Nearest sample index at the hovered x (inverse of point()).
                let raw = (hx - plot.minX + scroll) / dx - Double(pointIndexOffset)
                let idx = min(n - 1, max(0, Int(raw.rounded())))
                let v = s.values[idx]
                let px = plot.minX + CGFloat(idx + pointIndexOffset) * dx - scroll
                let py = plot.maxY - CGFloat(min(max(0, v), maxV) / maxV) * plot.height
                s.color.setFill()
                NSBezierPath(ovalIn: NSRect(x: px - 2.5, y: py - 2.5, width: 5, height: 5)).fill()
                chips.append(Chip(y: py, text: s.format(v)))
            }

            if !chips.isEmpty {
                let chipFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
                let chipH: CGFloat = 15
                chips.sort { $0.y < $1.y }
                // Push overlapping chips apart so two series never overprint.
                for i in 1..<chips.count where chips[i].y - chips[i - 1].y < chipH + 2 {
                    chips[i].y = chips[i - 1].y + chipH + 2
                }
                for chip in chips {
                    let attrs: [NSAttributedString.Key: Any] = [.font: chipFont, .foregroundColor: NSColor.labelColor]
                    let tw = (chip.text as NSString).size(withAttributes: attrs).width
                    var tx = hx + 8
                    if tx + tw + 8 > plot.maxX { tx = hx - 8 - tw - 8 }   // flip near right edge
                    tx = max(plot.minX + 1, min(tx, plot.maxX - tw - 9))
                    let cy = min(max(chip.y - chipH / 2, plot.minY + 1), plot.maxY - chipH - 1)
                    let bg = NSRect(x: tx - 4, y: cy, width: tw + 8, height: chipH)
                    NSColor.windowBackgroundColor.withAlphaComponent(0.92).setFill()
                    NSBezierPath(roundedRect: bg, xRadius: 3, yRadius: 3).fill()
                    let border = NSBezierPath(roundedRect: bg.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
                    border.lineWidth = 1
                    NSColor.tertiaryLabelColor.withAlphaComponent(0.55).setStroke()
                    border.stroke()
                    drawText(chip.text, at: NSPoint(x: tx, y: cy + 2), font: chipFont, color: NSColor.labelColor)
                }
            }
        }
    }

    /// Relative time label for the x axis: "now", "45s", "2m", "1.5m", "3h"
    /// (v0.16o: back from local wall-clock time — relative offsets read
    /// better against the scrolling window).
    static func timeLabel(_ seconds: Double) -> String {
        if seconds < 0.5 { return "now" }
        if seconds < 60 { return String(format: "%.0fs", seconds) }
        let minutes = seconds / 60
        if minutes < 60 {
            return minutes == minutes.rounded()
                ? String(format: "%.0fm", minutes)
                : String(format: "%.1fm", minutes)
        }
        let hours = seconds / 3600
        return hours == hours.rounded() ? String(format: "%.0fh", hours)
                                        : String(format: "%.1fh", hours)
    }
}

// Per-core CPU bar strip: one vertical bar per core, height = utilization.
// Colored green → yellow → red by load (iStat Menus convention).
// v0.12: optional cluster grouping — setGroups() draws one captioned section
// per cluster (widths proportional to core counts, gaps between); setLevels()
// keeps the classic single-strip behavior.

/// One captioned section of the per-core strip (v0.12).
struct CoreGroup {
    var label: String
    var levels: [Double]   // 0...100 per core
}

final class PerCoreView: NSView {
    private var levels: [Double] = []   // 0...100 per core
    private var labels: [String] = []   // optional per-core caption
    private var groups: [CoreGroup]?    // v0.12: cluster sections

    override var isFlipped: Bool { true }

    func setLevels(_ xs: [Double], labels: [String] = []) {
        levels = xs
        self.labels = labels
        groups = nil
        needsDisplay = true
    }

    /// v0.12: grouped mode — one section per cluster with its caption above
    /// the bars. Empty groups are ignored; all-empty falls back to nothing.
    func setGroups(_ gs: [CoreGroup]) {
        groups = gs.isEmpty ? nil : gs
        needsDisplay = true
    }

    private static func color(for pct: Double) -> NSColor {
        if pct < 50 { return NSColor.systemGreen }
        if pct < 80 { return NSColor.systemYellow }
        return NSColor.systemRed
    }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds
        guard bounds.width > 4 else { return }
        // v0.6: align with the graph plot area above/below (the same left /
        // right insets GraphView uses) so the bars read as the same width as
        // the graphs around them, and the last core's number stays inside
        // the plot's right edge instead of running past it.
        let area = NSRect(x: GraphView.plotLeftMargin, y: 0,
                          width: max(1, bounds.width - GraphView.plotLeftMargin - GraphView.plotRightMargin),
                          height: bounds.height)
        guard area.width > 4 else { return }
        NSColor(calibratedWhite: 0.5, alpha: 0.06).setFill()
        area.fill()

        if let groups {
            drawGroups(groups, in: area)
        } else if !levels.isEmpty {
            drawSection(levels: levels, caption: nil, x: area.minX, width: area.width, area: area)
        }
    }

    /// One strip of bars inside [x, x+width]: optional caption above (grouped
    /// mode), bars, numeric readout below. Geometry mirrors the pre-v0.12
    /// single-strip code (caption nil ⇒ captionH = 0).
    private func drawSection(levels xs: [Double], caption: String?,
                             x: CGFloat, width: CGFloat, area: NSRect) {
        let n = xs.count
        guard n > 0, width > 4 else { return }
        let slot = width / CGFloat(n)
        // v0.5: numeric readout under every column (user request). Reserve a
        // bottom strip for 8 pt digits; bars scale into the remaining height.
        // Skipped when slots are too narrow to fit the digits cleanly.
        let labelH: CGFloat = slot >= 13 ? 12 : 0
        let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .medium)
        let captionH: CGFloat = caption != nil ? 11 : 0
        let barAreaH = area.height - labelH - captionH
        let barW = max(2, slot - 2)

        if let caption {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 8, weight: .semibold),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            let ts = (caption as NSString).size(withAttributes: attrs)
            // Centered over the section, clamped inside the plot area.
            let cx = min(max(x + (width - ts.width) / 2, area.minX), area.maxX - ts.width)
            (caption as NSString).draw(at: NSPoint(x: cx, y: 1), withAttributes: attrs)
        }

        for i in 0..<n {
            let pct = min(100, max(0, xs[i])) / 100
            let bx = x + CGFloat(i) * slot + (slot - barW) / 2
            let fullH = barAreaH - 2
            let h = CGFloat(pct) * fullH
            let rect = NSRect(x: bx, y: captionH + barAreaH - 1 - h,
                              width: barW, height: max(1, h))
            let c = Self.color(for: xs[i])
            c.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            if labelH > 0 {
                let text = String(format: "%.0f", xs[i])
                let attrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: c]
                let ts = (text as NSString).size(withAttributes: attrs)
                // v0.6: clamp inside the plot area so the last column's
                // digits are never cut off at the right edge.
                let lx = min(max(x + CGFloat(i) * slot + (slot - ts.width) / 2,
                                 area.minX), area.maxX - ts.width)
                (text as NSString).draw(at: NSPoint(x: lx,
                                                    y: captionH + barAreaH + (labelH - ts.height) / 2),
                                        withAttributes: attrs)
            }
        }
    }

    /// v0.12: sections side by side, widths proportional to core counts with
    /// 6 pt gaps; each keeps its own caption and per-core digits.
    private func drawGroups(_ groups: [CoreGroup], in area: NSRect) {
        let visible = groups.filter { !$0.levels.isEmpty }
        guard !visible.isEmpty else { return }
        let total = visible.reduce(0) { $0 + $1.levels.count }
        let gap: CGFloat = visible.count > 1 ? 6 : 0
        let usable = area.width - gap * CGFloat(visible.count - 1)
        guard usable > 4 else { return }
        var x = area.minX
        for g in visible {
            let w = usable * CGFloat(g.levels.count) / CGFloat(total)
            drawSection(levels: g.levels, caption: g.label, x: x, width: w, area: area)
            x += w + gap
        }
    }
}