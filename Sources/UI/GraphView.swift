import AppKit

// Minimal live line/area chart: ring buffer of Double, auto-scaled, drawn
// with NSBezierPath. One instance per metric series (iStat-style sparklines
// but readable at 60-80 pt height).
final class GraphView: NSView {
    private var data: [Double] = []
    private var capacity: Int = 120          // ~2 minutes at 1 Hz
    private var fixedMax: Double?            // nil = auto-scale
    private let strokeColor: NSColor
    private let fillColor: NSColor
    private var floorValue: Double = 0

    init(color: NSColor, capacity: Int = 120, fixedMax: Double? = nil, floorValue: Double = 0) {
        self.strokeColor = color
        self.fillColor = color.withAlphaComponent(0.18)
        self.capacity = capacity
        self.fixedMax = fixedMax
        self.floorValue = floorValue
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setData(_ xs: [Double]) {
        data = xs.count > capacity ? Array(xs.suffix(capacity)) : xs
        needsDisplay = true
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let bounds = self.bounds
        guard bounds.width > 2, bounds.height > 2 else { return }

        // background
        NSColor(calibratedWhite: 0.5, alpha: 0.06).setFill()
        bounds.fill()

        guard !data.isEmpty else { return }
        let maxV = fixedMax ?? max(data.max() ?? 0, floorValue) * 1.15
        guard maxV > 0 else { return }

        let n = data.count
        let dx = bounds.width / Double(max(1, n - 1))
        let h = bounds.height

        func point(_ i: Int) -> NSPoint {
            let x = Double(i) * dx
            let v = min(data[i], maxV)
            let y = h - CGFloat(v / maxV) * (h - 2) - 1
            return NSPoint(x: x, y: y)
        }

        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: h))
        for i in 0..<n { path.line(to: point(i)) }
        path.line(to: NSPoint(x: Double(n - 1) * dx, y: h))
        path.close()
        fillColor.setFill()
        path.fill()

        let line = NSBezierPath()
        line.lineWidth = 1.5
        for i in 0..<n {
            let p = point(i)
            if i == 0 { line.move(to: p) } else { line.line(to: p) }
        }
        strokeColor.setStroke()
        line.stroke()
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
