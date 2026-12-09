import AppKit

// MARK: - GraphTicker: shared 30 fps redraw driver (v0.4)
//
// Smooth scrolling needs repaints BETWEEN sampler ticks. One shared timer
// drives every visible GraphView; views register when they enter a window
// and unregister when they leave, so a hidden or closed window costs
// nothing. The timer only runs while at least one registered view is in a
// visible window.
final class GraphTicker {
    static let shared = GraphTicker()
    private let table = NSHashTable<GraphView>.weakObjects()
    private var timer: Timer?

    func add(_ view: GraphView) {
        table.add(view)
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak table] _ in
            guard let table else { return }
            for case let v as GraphView in table.allObjects where v.window?.isVisible == true {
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
//  - legend (color dot + name + current value) top-right inside the plot.
final class GraphView: NSView {
    struct Series {
        var name: String
        var color: NSColor
        var values: [Double]
        /// Current-value text for the legend, e.g. "12.3 MB/s".
        var format: (Double) -> String
        /// Compact text for y-axis ticks, e.g. "1.2M".
        var axisFormat: (Double) -> String
    }

    private var series: [Series] = []
    private let fixedMax: Double?          // nil = auto-scale per series
    private let secondsPerSample: () -> Double
    /// When the most recent setSeries() arrived — the animation clock (v0.4).
    private var lastTick = Date()

    init(fixedMax: Double? = nil,
         secondsPerSample: @escaping () -> Double = { SettingsStore.shared.settings.refreshInterval }) {
        self.fixedMax = fixedMax
        self.secondsPerSample = secondsPerSample
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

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
        lastTick = Date()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            lastTick = Date()   // resync: a view that was off-screen must not
                                // animate a jump for the time it was hidden
            GraphTicker.shared.add(self)
        } else {
            GraphTicker.shared.remove(self)
        }
    }

    override var isFlipped: Bool { true }

    // MARK: hover crosshair (v0.5, Grafana-style)

    /// View-space x of the mouse while hovering the plot; nil = no hover.
    private var hoverX: CGFloat?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
                                       owner: self, userInfo: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if hoverX == nil || abs(hoverX! - p.x) > 0.5 {
            hoverX = p.x
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverX != nil {
            hoverX = nil
            needsDisplay = true
        }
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
        let leftMargin: CGFloat = 36
        let bottomMargin: CGFloat = 14
        let plot = NSRect(x: leftMargin, y: 3,
                          width: bounds.width - leftMargin - 6,
                          height: bounds.height - bottomMargin - 3)
        guard plot.width > 20, plot.height > 12 else { return }

        // Plot background.
        NSColor(calibratedWhite: 0.5, alpha: 0.06).setFill()
        plot.fill()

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
            let x = (plot.minX + CGFloat(frac) * plot.width).rounded() + 0.5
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
            if t == xTickCount - 1 { tx = plot.maxX - size.width }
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
        let dx = plot.width / CGFloat(max(1, cap - 1))   // FIXED step: left-anchored

        // v0.4 smooth scrolling: `frac` is the fraction of the current sample
        // interval elapsed since the last tick. Once the buffer is full, the
        // whole chart slides left by frac*dx between ticks. Continuity: at
        // frac=1 the offset is exactly dx, and when the next sample arrives
        // every index shifts down by one while frac resets to 0 — the line
        // never jumps. While the buffer is still filling (frac used for the
        // newest-segment growth animation below) there is no scroll offset.
        let elapsed = Date().timeIntervalSince(lastTick)
        let frac = min(1.0, max(0.0, elapsed / sps))

        func point(_ s: Series, _ i: Int, _ maxV: Double, scroll: CGFloat) -> NSPoint {
            let x = plot.minX + CGFloat(i) * dx - scroll
            let v = min(max(0, s.values[i]), maxV)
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
            let scroll = full ? CGFloat(frac) * dx : 0

            // Points to draw; while filling, the newest point animates from
            // the previous point's position into place (grows over the first
            // 60% of the interval, then rests until the next sample).
            var pts: [NSPoint] = []
            pts.reserveCapacity(n)
            for i in 0..<n { pts.append(point(s, i, maxV, scroll: scroll)) }
            if !full, n >= 2 {
                let e = Self.easeOutCubic(min(1.0, frac / 0.6))
                if e < 1.0 {
                    let a = pts[n - 2], b = pts[n - 1]
                    pts[n - 1] = NSPoint(x: a.x + (b.x - a.x) * CGFloat(e),
                                         y: a.y + (b.y - a.y) * CGFloat(e))
                }
            }

            // Area fill only for a single series (multi-series stays lines so
            // every series remains readable).
            if series.count == 1 {
                let fill = NSBezierPath()
                fill.move(to: NSPoint(x: plot.minX, y: plot.maxY))
                for p in pts { fill.line(to: p) }
                fill.line(to: NSPoint(x: pts[n - 1].x, y: plot.maxY))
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
            let last = pts[n - 1]
            s.color.setFill()
            NSBezierPath(ovalIn: NSRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)).fill()
        }

        NSGraphicsContext.current?.restoreGraphicsState()

        // --- legend (top-right): color dot + name + current value ---
        let legendFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)
        var items: [(String, NSColor)] = []
        for s in series where !s.values.isEmpty {
            items.append(("\(s.name) \(s.format(s.values[s.values.count - 1]))", s.color))
        }
        if !items.isEmpty {
            var totalWidth: CGFloat = 0
            var widths: [CGFloat] = []
            for (text, _) in items {
                let w = (text as NSString).size(withAttributes: [.font: legendFont]).width
                widths.append(w)
                totalWidth += w + 12   // dot + gap
            }
            totalWidth -= 12
            var x = plot.maxX - totalWidth - 2
            let yTop = plot.minY + 2
            for (idx, item) in items.enumerated() {
                let (text, color) = item
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: x, y: yTop + 3, width: 5, height: 5)).fill()
                drawText(text, at: NSPoint(x: x + 8, y: yTop), font: legendFont, color: color)
                x += widths[idx] + 12
            }
        }

        // --- hover crosshair (v0.5): vertical guide at the cursor x, marker
        // dot + value chip where it crosses each series' line. Drawn last so
        // it sits above lines and the legend.
        if let hx = hoverX, hx >= plot.minX, hx <= plot.maxX {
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
                let scroll = full ? CGFloat(frac) * dx : 0
                // Nearest sample index at the hovered x (inverse of point()).
                let idx = min(n - 1, max(0, Int(((hx - plot.minX + scroll) / dx).rounded())))
                let v = s.values[idx]
                let px = plot.minX + CGFloat(idx) * dx - scroll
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

    /// Relative time label for the x axis: "now", "45s", "2m", "1.5m", "3h".
    static func timeLabel(_ seconds: Double) -> String {
        if seconds < 0.5 { return "now" }
        if seconds < 60 { return String(format: "%.0fs", seconds) }
        let minutes = seconds / 60
        if minutes < 60 {
            return minutes == minutes.rounded()
                ? String(format: "%.0fm", minutes)
                : String(format: "%.1fm", minutes)
        }
        return String(format: "%.1fh", seconds / 3600)
    }
}

// Per-core CPU bar strip: one vertical bar per core, height = utilization.
// Colored green → yellow → red by load (iStat Menus convention).
final class PerCoreView: NSView {
    private var levels: [Double] = []   // 0...100 per core
    private var labels: [String] = []   // optional per-core caption

    override var isFlipped: Bool { true }

    func setLevels(_ xs: [Double], labels: [String] = []) {
        levels = xs
        self.labels = labels
        needsDisplay = true
    }

    private static func color(for pct: Double) -> NSColor {
        if pct < 50 { return NSColor.systemGreen }
        if pct < 80 { return NSColor.systemYellow }
        return NSColor.systemRed
    }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds
        guard bounds.width > 4, !levels.isEmpty else { return }
        NSColor(calibratedWhite: 0.5, alpha: 0.06).setFill()
        bounds.fill()

        let n = levels.count
        let slot = bounds.width / CGFloat(n)
        // v0.5: numeric readout under every column (user request). Reserve a
        // bottom strip for 8 pt digits; bars scale into the remaining height.
        // Skipped when slots are too narrow to fit the digits cleanly.
        let labelH: CGFloat = slot >= 13 ? 12 : 0
        let labelFont = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .medium)
        let barAreaH = bounds.height - labelH
        let barW = max(2, slot - 2)
        for i in 0..<n {
            let pct = min(100, max(0, levels[i])) / 100
            let x = CGFloat(i) * slot + (slot - barW) / 2
            let fullH = barAreaH - 2
            let h = CGFloat(pct) * fullH
            let rect = NSRect(x: x, y: barAreaH - 1 - h, width: barW, height: max(1, h))
            let c = Self.color(for: levels[i])
            c.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            if labelH > 0 {
                let text = String(format: "%.0f", levels[i])
                let attrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: c]
                let ts = (text as NSString).size(withAttributes: attrs)
                (text as NSString).draw(at: NSPoint(x: CGFloat(i) * slot + (slot - ts.width) / 2,
                                                    y: barAreaH + (labelH - ts.height) / 2),
                                        withAttributes: attrs)
            }
        }
    }
}