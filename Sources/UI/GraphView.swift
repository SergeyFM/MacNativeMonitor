import AppKit

// MARK: - GraphView: multi-series live chart (v0.3)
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
    private let capacity: Int
    private let fixedMax: Double?          // nil = auto-scale per series
    private let secondsPerSample: () -> Double

    init(capacity: Int = History.capacity, fixedMax: Double? = nil,
         secondsPerSample: @escaping () -> Double = { SettingsStore.shared.settings.refreshInterval }) {
        self.capacity = capacity
        self.fixedMax = fixedMax
        self.secondsPerSample = secondsPerSample
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setSeries(_ s: [Series]) {
        series = s.map { var copy = $0
            if copy.values.count > capacity { copy.values = Array(copy.values.suffix(capacity)) }
            return copy }
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    // MARK: drawing

    private static let gridAlpha: CGFloat = 0.10   // "very light" grid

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
        let windowSeconds = Double(max(1, capacity - 1)) * sps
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
        let dx = plot.width / CGFloat(max(1, capacity - 1))   // FIXED step: left-anchored

        func point(_ s: Series, _ i: Int, _ maxV: Double) -> NSPoint {
            let x = plot.minX + CGFloat(i) * dx
            let v = min(max(0, s.values[i]), maxV)
            let y = plot.maxY - CGFloat(v / maxV) * plot.height
            return NSPoint(x: x, y: y)
        }

        for (si, s) in series.enumerated() {
            guard !s.values.isEmpty else { continue }
            let maxV = maxVs[si]
            let n = s.values.count

            // Area fill only for a single series (multi-series stays lines so
            // every series remains readable).
            if series.count == 1 {
                let fill = NSBezierPath()
                fill.move(to: NSPoint(x: plot.minX, y: plot.maxY))
                for i in 0..<n { fill.line(to: point(s, i, maxV)) }
                fill.line(to: NSPoint(x: plot.minX + CGFloat(n - 1) * dx, y: plot.maxY))
                fill.close()
                s.color.withAlphaComponent(0.16).setFill()
                fill.fill()
            }

            let line = NSBezierPath()
            line.lineWidth = 1.5
            line.lineJoinStyle = .round
            for i in 0..<n {
                let p = point(s, i, maxV)
                if i == 0 { line.move(to: p) } else { line.line(to: p) }
            }
            s.color.setStroke()
            line.stroke()

            // "Now" dot at the newest sample.
            let last = point(s, n - 1, maxV)
            s.color.setFill()
            NSBezierPath(ovalIn: NSRect(x: last.x - 2, y: last.y - 2, width: 4, height: 4)).fill()
        }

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
        let barW = max(2, slot - 2)
        for i in 0..<n {
            let pct = min(100, max(0, levels[i])) / 100
            let x = CGFloat(i) * slot + (slot - barW) / 2
            let fullH = bounds.height - 2
            let h = CGFloat(pct) * fullH
            let rect = NSRect(x: x, y: bounds.height - 1 - h, width: barW, height: max(1, h))
            Self.color(for: levels[i]).withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
        }
    }
}