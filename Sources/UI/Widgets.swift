import AppKit

// MARK: - Widget system
//
// Every panel in the main window is a MonitorWidget: it builds its own card
// (header + content) and updates itself from a Sample. The host view
// controller (MainViewController) assembles the visible widgets listed in
// Settings, so widgets can be shown/hidden, reordered, and (later) arranged
// into named window profiles without touching widget code.

protocol MonitorWidget: AnyObject {
    /// Stable id referenced by WidgetConfig / settings export files.
    var id: String { get }
    var title: String { get }
    /// Injected by the host before makeCard(); nil until the sampler exists.
    var history: History? { get set }
    /// Build the card view (called once by the host).
    func makeCard() -> NSView
    /// Push one sample into the widget (main thread, once per tick).
    func apply(_ s: Sample)
}

extension MonitorWidget {
    var history: History? {
        get { nil }
        set { }
    }
}

// MARK: - Shared card UI helpers (ported from the original monolithic UI)

enum WidgetUI {
    /// Returns (card stack, content box). Widgets add rows into the box.
    static func card(_ title: String) -> (NSStackView, NSStackView) {
        let card = NSStackView()
        card.orientation = .vertical
        card.alignment = .width
        card.spacing = 2
        // Constraint-based so the parent stack's .width alignment can stretch
        // it (frame-based arranged subviews get stale/shrink-wrapped layout).
        card.translatesAutoresizingMaskIntoConstraints = false
        let header = NSTextField(labelWithString: title.uppercased())
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        header.usesSingleLineMode = true
        header.translatesAutoresizingMaskIntoConstraints = false
        card.addArrangedSubview(header)
        let box = NSStackView()
        box.orientation = .vertical
        box.alignment = .width
        box.spacing = 2
        box.translatesAutoresizingMaskIntoConstraints = false
        card.addArrangedSubview(box)
        return (card, box)
    }

    static func valueRow(_ parent: NSStackView, text: String = "—") -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        l.textColor = .labelColor
        l.usesSingleLineMode = true
        l.lineBreakMode = .byTruncatingTail
        l.maximumNumberOfLines = 1
        // Allow truncation at narrow window widths instead of forcing the
        // window (or scroll content) to grow to the text's intrinsic width.
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        parent.addArrangedSubview(l)
        return l
    }

    static func smallRow(_ parent: NSStackView, text: String = "—") -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        l.textColor = .secondaryLabelColor
        l.usesSingleLineMode = true
        l.lineBreakMode = .byTruncatingTail
        l.maximumNumberOfLines = 1
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        parent.addArrangedSubview(l)
        return l
    }

    /// Small secondary text row that wraps onto up to two lines instead of
    /// truncating. The DISKS segment legend (6 chips × name+size ≈ 105 chars)
    /// exceeds one card-width line at 10 pt and must stay fully readable.
    static func smallRowWrapped(_ parent: NSStackView, text: String = "—") -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        l.textColor = .secondaryLabelColor
        l.usesSingleLineMode = false
        l.lineBreakMode = .byWordWrapping
        l.maximumNumberOfLines = 2
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        l.setContentHuggingPriority(.defaultLow, for: .horizontal)
        parent.addArrangedSubview(l)
        return l
    }

    static func graph(_ parent: NSStackView, height: CGFloat,
                      fixedMax: Double? = nil) -> GraphView {
        let g = GraphView(fixedMax: fixedMax)
        g.translatesAutoresizingMaskIntoConstraints = false
        g.heightAnchor.constraint(equalToConstant: height).isActive = true
        parent.addArrangedSubview(g)
        return g
    }

    /// v0.11: BarView row for a vertical stack — fixed height, low horizontal
    /// hugging so NSStackView stretches it to the stack's width (the same
    /// trick valueRow/smallRow rely on).
    static func bar(_ parent: NSStackView, height: CGFloat = 10) -> BarView {
        let b = BarView()
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: height).isActive = true
        b.setContentHuggingPriority(.defaultLow, for: .horizontal)
        parent.addArrangedSubview(b)
        return b
    }

    static func spacer(height: CGFloat = 8) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }

    /// Deterministic full-width layout: for every VERTICAL stack in the tree,
    /// pin each arranged subview to the stack's leading+trailing edges with
    /// required constraints. NSStackView's own `.width` alignment proved
    /// unreliable (subviews shrink-wrapped to content and trailing-aligned),
    /// so width is enforced explicitly instead. Horizontal stacks are left
    /// alone — their arranged subviews keep intrinsic sizes / fillEqually.
    static func forceWidths(in view: NSView, hInset: CGFloat = 0) {
        if let s = view as? NSStackView, s.orientation == .vertical {
            for arranged in s.arrangedSubviews {
                arranged.translatesAutoresizingMaskIntoConstraints = false
                arranged.leadingAnchor.constraint(equalTo: s.leadingAnchor, constant: hInset).isActive = true
                arranged.trailingAnchor.constraint(equalTo: s.trailingAnchor, constant: -hInset).isActive = true
            }
        }
        for sub in view.subviews { forceWidths(in: sub, hInset: hInset) }
    }

    /// v0.7: re-apply forceWidths' edge pins to a row that was detached and
    /// re-inserted (↑/↓ move, drag reorder, or a saved-order block relocate).
    /// removeFromSuperview() destroys the pins forceWidths installed, so a
    /// moved row otherwise floats at the stack's raw left edge instead of
    /// hInset — the row lands ~20pt left of its neighbours.
    static func repinWidths(_ row: NSView, in stack: NSStackView, hInset: CGFloat = 0) {
        row.translatesAutoresizingMaskIntoConstraints = false
        row.leadingAnchor.constraint(equalTo: stack.leadingAnchor, constant: hInset).isActive = true
        row.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -hInset).isActive = true
    }
}

// Fan colors for the overlay graph (v0.3): one distinct color per fan index,
// so every fan stays visible when several are plotted on one chart.
enum FanPalette {
    static let colors: [NSColor] = [.systemBlue, .systemOrange, .systemPurple, .systemTeal,
                                    .systemPink, .systemYellow, .systemGreen, .systemRed]
    static func color(_ index: Int) -> NSColor { colors[index % colors.count] }
}

/// v0.11: horizontal capacity/pressure bar (NOT a graph — the user asked for
/// a plain indicator that shows what fills it). Rounded track + colored
/// segments, each `frac` of the full width, clipped to the track. The Memory
/// card uses it for the pressure row; the Disks card uses it for per-volume
/// capacity with one segment per APFS volume.
final class BarView: NSView {
    var segs: [(frac: Double, color: NSColor)] = [] {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let h = bounds.height
        guard h > 1, bounds.width > 1 else { return }
        let track = NSBezierPath(roundedRect: bounds, xRadius: h / 2, yRadius: h / 2)
        NSColor.quaternaryLabelColor.setFill()
        track.fill()
        guard !segs.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        var x: CGFloat = 0
        for (i, s) in segs.enumerated() {
            let w = CGFloat(max(0, min(1, s.frac))) * bounds.width
            if w > 0 {
                // +0.5 pt overlap: adjacent segments would otherwise show an
                // antialiasing hairline at the seam; the next segment paints
                // over the overlap, so the visible result is seamless.
                let rect = NSRect(x: x, y: 0,
                                  width: w + (i < segs.count - 1 ? 0.5 : 0), height: h)
                s.color.setFill()
                NSBezierPath(rect: rect).fill()
            }
            x += w
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}

// MARK: - Widgets

final class SystemWidget: MonitorWidget {
    let id = "system"
    let title = "System"
    var history: History?
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box, text: SystemInfo.chipName)
        WidgetUI.smallRow(box, text: "\(SystemInfo.model) · macOS \(SystemInfo.osVersion) · \(SystemInfo.physicalCores) cores · \(Fmt.gb(Double(SystemInfo.totalMemory))) RAM")
        WidgetUI.smallRow(box, text: "up \(Fmt.uptime(Double(SystemInfo.bootSeconds)))")
        return card
    }

    func apply(_ s: Sample) {
        // v0.5: OS-level thermal pressure (ProcessInfo) next to the static
        // machine description — complements the raw sensor temperatures.
        let thermal = ["nominal", "fair", "serious", "critical"]
        let idx = min(max(Int(s.thermalState), 0), thermal.count - 1)
        value.stringValue = "\(SystemInfo.chipName) · \(SystemInfo.physicalCores) cores · thermal \(thermal[idx])"
    }
}

final class CPUWidget: MonitorWidget {
    let id = "cpu"
    let title = "CPU"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!
    private var perCore: PerCoreView!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        graph = WidgetUI.graph(box, height: 84, fixedMax: 100)
        perCore = PerCoreView()
        perCore.translatesAutoresizingMaskIntoConstraints = false
        perCore.heightAnchor.constraint(equalToConstant: 51).isActive = true
        box.addArrangedSubview(perCore)
        return card
    }

    func apply(_ s: Sample) {
        if let c = s.cpu {
            value.stringValue = String(format: "Total %.1f%%  (%d cores)", c.totalPct, c.coreCount)
            perCore.setLevels(c.corePct)
        }
        graph.setSeries([
            .init(name: "CPU", color: .systemGreen, values: history?.cpuPct ?? [],
                  format: { String(format: "%.0f%%", $0) },
                  axisFormat: { String(format: "%.0f", $0) }),
        ])
    }
}

final class MemoryWidget: MonitorWidget {
    let id = "memory"
    let title = "Memory"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!
    private var detail: NSTextField!
    // v0.11: dedicated rows for the "add Memory Pressure, Compressed, Swap
    // Used" request — a horizontal pressure indicator row and a Swap row.
    private var pressureRow: NSStackView!
    private var pressureBar: BarView!
    private var pressureState: NSTextField!
    private var swapRow: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        graph = WidgetUI.graph(box, height: 84, fixedMax: 100)
        // v0.11: [Pressure] [bar] [state]. Bar fill = available-memory
        // fraction (kern.memorystatus_level, XNU's "available %" gauge);
        // color + state text = kern.memorystatus_vm_pressure_level
        // (1 Normal / 2 Warning / 4 Critical — the Activity Monitor signal).
        pressureRow = NSStackView()
        pressureRow.orientation = .horizontal
        pressureRow.spacing = 6
        pressureRow.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: "Pressure")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.setContentHuggingPriority(.required, for: .horizontal)
        pressureBar = BarView()
        pressureBar.translatesAutoresizingMaskIntoConstraints = false
        pressureBar.heightAnchor.constraint(equalToConstant: 10).isActive = true
        pressureBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pressureState = NSTextField(labelWithString: "—")
        pressureState.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        pressureState.setContentHuggingPriority(.required, for: .horizontal)
        pressureRow.addArrangedSubview(label)
        pressureRow.addArrangedSubview(pressureBar)
        pressureRow.addArrangedSubview(pressureState)
        box.addArrangedSubview(pressureRow)
        // Pin AFTER insertion: repinWidths activates constraints, and the two
        // views must share a common ancestor by then (NSGenericException
        // otherwise, swallowed by AppKit and silently truncating launch).
        WidgetUI.repinWidths(pressureRow, in: box)
        detail = WidgetUI.smallRow(box)
        swapRow = WidgetUI.smallRow(box)
        return card
    }

    func apply(_ s: Sample) {
        if let m = s.mem {
            value.stringValue = String(format: "Used %.1f / %.0f GB (%.1f%%)",
                                          Double(m.usedBytes) / 1e9, Double(m.totalBytes) / 1e9, m.usedPct)
            detail.stringValue = String(format: "Wired %.1f GB · Compressed %.1f GB",
                                        Double(m.wiredBytes) / 1e9, Double(m.compressedBytes) / 1e9)
            // v0.11: dedicated Swap Used row (hidden when no swap is configured).
            if m.swapTotalBytes > 0 {
                swapRow.isHidden = false
                swapRow.stringValue = String(format: "Swap used %.1f / %.1f GB",
                                             Double(m.swapUsedBytes) / 1e9, Double(m.swapTotalBytes) / 1e9)
            } else {
                swapRow.isHidden = true
            }
            // v0.11: pressure indicator row (state from the sysctl; bar fill
            // = available %). Hidden only if the sysctls are unavailable.
            if let lvl = m.pressureLevel {
                pressureRow.isHidden = false
                let state: String
                let color: NSColor
                switch lvl {
                case 1:
                    state = "Normal"; color = .systemGreen
                case 2:
                    state = "Warning"; color = .systemYellow
                default:
                    state = "Critical"; color = .systemRed   // 4, and anything above
                }
                pressureState.stringValue = state
                pressureState.textColor = color
                let avail = Double(m.statusLevel ?? 0) / 100
                pressureBar.segs = [(frac: max(0, min(1, avail)), color: color)]
                pressureBar.toolTip = String(format:
                    "Memory pressure: %@ (kern.memorystatus_vm_pressure_level)\nBar fill = available memory: %.0f%% (kern.memorystatus_level)",
                    state, avail * 100)
            } else {
                pressureRow.isHidden = true
            }
        }
        graph.setSeries([
            .init(name: "RAM", color: .systemBlue, values: history?.memPct ?? [],
                  format: { String(format: "%.0f%%", $0) },
                  axisFormat: { String(format: "%.0f", $0) }),
        ])
    }
}

final class GPUWidget: MonitorWidget {
    let id = "gpu"
    let title = "GPU"
    var history: History?
    private var utilGraph: GraphView!
    private var memGraph: GraphView!
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        // v0.3: GPU utilization graph (like the CPU one) + memory graph,
        // each on its own row.
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        utilGraph = WidgetUI.graph(box, height: 84, fixedMax: 100)
        memGraph = WidgetUI.graph(box, height: 84, fixedMax: 100)
        return card
    }

    func apply(_ s: Sample) {
        if let g = s.gpu {
            let util = g.utilPct.map { String(format: "%.0f%%", $0) } ?? "—"
            value.stringValue = String(format: "GPU %@ · Memory: %.1f GB in use / %.1f GB allocated",
                                        util, Double(g.inUseBytes) / 1e9, Double(g.allocBytes) / 1e9)
        }
        let pctFormat = { String(format: "%.0f%%", $0) }
        let intFormat = { String(format: "%.0f", $0) }
        utilGraph.setSeries([
            .init(name: "GPU", color: .systemPurple, values: history?.gpuUtilPct ?? [],
                  format: pctFormat, axisFormat: intFormat),
        ])
        memGraph.setSeries([
            .init(name: "MEM", color: .systemPink, values: history?.gpuMemPct ?? [],
                  format: pctFormat, axisFormat: intFormat),
        ])
    }
}

final class TempWidget: MonitorWidget {
    let id = "temps"
    let title = "Temperatures"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        graph = WidgetUI.graph(box, height: 84)
        return card
    }

    func apply(_ s: Sample) {
        if let t = s.temp {
            var parts: [String] = []
            if let v = t.cpuAvg { parts.append(String(format: "CPU %.1f°C avg", v)) }
            if let v = t.cpuMax { parts.append(String(format: "%.1f°C max", v)) }
            if let v = t.gpuAvg { parts.append(String(format: "· GPU %.1f°C", v)) }
            value.stringValue = parts.isEmpty ? "no sensors found" : parts.joined(separator: " ")
        }
        // CPU + GPU series overlaid (v0.3). A series is only drawn once the
        // sampler has produced readings for it, so an empty GPU channel does
        // not invent a flat line.
        let degFormat = { String(format: "%.0f°", $0) }
        let intFormat = { String(format: "%.0f", $0) }
        var series: [GraphView.Series] = []
        let cpu = history?.tempCPU ?? []
        let gpu = history?.tempGPU ?? []
        if cpu.contains(where: { $0 > 0 }) {
            series.append(.init(name: "CPU", color: .systemOrange, values: cpu,
                                format: degFormat, axisFormat: intFormat))
        }
        if gpu.contains(where: { $0 > 0 }) {
            series.append(.init(name: "GPU", color: .systemPink, values: gpu,
                                format: degFormat, axisFormat: intFormat))
        }
        graph.setSeries(series)
    }
}

final class FanWidget: MonitorWidget {
    let id = "fans"
    let title = "Fans"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        // v0.3: all fans on ONE graph, each in its own color (FanPalette),
        // independently scaled so slow and fast fans both stay visible.
        graph = WidgetUI.graph(box, height: 84)
        return card
    }

    func apply(_ s: Sample) {
        if let f = s.fans, !f.isEmpty {
            value.stringValue = f.map { String(format: "Fan%d %.0f RPM", $0.index, $0.currentRPM) }
                .joined(separator: " · ")
        } else {
            value.stringValue = "no fan sensors"
        }
        let series: [GraphView.Series] = (history?.fanRPM ?? []).enumerated().map { (i, values) in
            .init(name: "Fan\(i)", color: FanPalette.color(i), values: values,
                  format: { String(format: "%.0f", $0) },
                  axisFormat: { v in v >= 10000 ? String(format: "%.0fK", v / 1000)
                                                 : String(format: "%.0f", v) })
        }
        graph.setSeries(series)
    }
}

final class PowerWidget: MonitorWidget {
    let id = "power"
    let title = "Power"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!
    private var detail: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        // v0.3: chip/CPU/GPU rails overlaid on one graph, one color each.
        graph = WidgetUI.graph(box, height: 84)
        // v0.5: the per-rail breakdown moved to its own dynamic row so the
        // value row stays short ("Chip X.X W") and always shows a number —
        // the old combined string was long enough to truncate it away at
        // narrow window widths.
        detail = WidgetUI.smallRow(box)
        WidgetUI.smallRow(box, text: "Energy Model rails (IOReport, sudoless)")
        return card
    }

    func apply(_ s: Sample) {
        if let p = s.power {
            // v0.11: headline leads with TOTAL system draw (SMC PDTR — wall
            // power, higher than the chip rails because it includes
            // conversion losses); the chip aggregate follows when available
            // (sum of live rails when the aggregate channel is missing).
            let chipVal: Double
            if let c = p.chipWatts { chipVal = c }
            else { chipVal = [p.cpuWatts, p.gpuWatts, p.aneWatts, p.ramWatts,
                              p.dcsWatts, p.gpuSramWatts].compactMap { $0 }.reduce(0, +) }
            if let wall = p.dcInWatts {
                value.stringValue = chipVal > 0.005
                    ? String(format: "Total %.1f W · Chip %.1f W", wall, chipVal)
                    : String(format: "Total %.1f W", wall)
            } else {
                value.stringValue = chipVal > 0.005 ? String(format: "Chip %.1f W", chipVal) : "—"
            }
            // Per-rail breakdown on the dynamic detail row. v0.11: the Wall
            // figure moved into the headline (it is the Total now).
            var rails: [String] = []
            if let v = p.cpuWatts { rails.append(String(format: "CPU %.1f", v)) }
            if let v = p.gpuWatts { rails.append(String(format: "GPU %.1f", v)) }
            if let v = p.ramWatts, v > 0.005 { rails.append(String(format: "DRAM %.1f", v)) }
            if let v = p.dcsWatts, v > 0.005 { rails.append(String(format: "DCS %.1f", v)) }
            if let v = p.aneWatts, v > 0.005 { rails.append(String(format: "ANE %.1f", v)) }
            if let v = p.gpuSramWatts, v > 0.005 { rails.append(String(format: "GPU SRAM %.1f", v)) }
            rails.append(String(format: "[%d ch]", p.channelCount))
            detail.stringValue = rails.joined(separator: " · ")
        }
        // Only plot rails that have produced readings (a dead channel does
        // not invent a flat zero line).
        let wattFormat = { String(format: "%.1f", $0) }
        let intFormat = { String(format: "%.0f", $0) }
        func live(_ name: String, _ color: NSColor, _ values: [Double]) -> GraphView.Series? {
            values.contains(where: { $0 > 0.01 })
                ? .init(name: name, color: color, values: values, format: wattFormat, axisFormat: intFormat)
                : nil
        }
        var series: [GraphView.Series] = []
        // v0.11: "Total" = whole-Mac wall draw (SMC PDTR) as its own series.
        if let x = live("Total", .systemTeal, history?.wallWatts ?? []) { series.append(x) }
        if let x = live("Chip", .systemYellow, history?.chipWatts ?? []) { series.append(x) }
        if let x = live("CPU", .systemGreen, history?.cpuWatts ?? []) { series.append(x) }
        if let x = live("GPU", .systemPurple, history?.gpuWatts ?? []) { series.append(x) }
        graph.setSeries(series)
    }
}

final class DiskWidget: MonitorWidget {
    let id = "disks"
    let title = "Disks"
    var history: History?
    private var value: NSTextField!
    private var barsBox: NSStackView!
    private var graph: GraphView!
    private var io: NSTextField!
    // v0.11: the capacity bars are rebuilt only when the volume set changes
    // (the user mounts/unmounts disk images frequently); otherwise the
    // existing bars refresh in place, looked up by mount point.
    private var builtSignature = ""
    private var barsByMount: [String: BarView] = [:]

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)
        // v0.11: per-volume horizontal capacity indicators (NOT a graph —
        // the user asked for a plain "how much space" bar that shows what
        // fills it). The boot container gets one colored segment per APFS
        // volume; any other volume gets a single used-fraction block.
        barsBox = NSStackView()
        barsBox.orientation = .vertical
        barsBox.alignment = .width
        barsBox.spacing = 3
        barsBox.translatesAutoresizingMaskIntoConstraints = false
        box.addArrangedSubview(barsBox)
        // v0.3: read + write overlaid on one graph (green/orange).
        graph = WidgetUI.graph(box, height: 72)
        io = WidgetUI.smallRow(box)
        return card
    }

    func apply(_ s: Sample) {
        var ioParts: [String] = []
        if let d = s.disk {
            if !d.volumes.isEmpty {
                value.stringValue = d.volumes.map { v in
                    String(format: "%@ %.0f/%.0f GB (%.0f%%)", v.name,
                           Double(v.total - v.available) / 1e9, Double(v.total) / 1e9, v.usedPct)
                }.joined(separator: " · ")
            }
            rebuildBarsIfNeeded(d.volumes)
            if let r = d.readRate, let w = d.writeRate {
                ioParts.append(String(format: "I/O  ↓ read %@ · ↑ write %@", Fmt.rate(r), Fmt.rate(w)))
            }
        }
        // v0.5: SSD (NAND) temperature — stored-thermal state matters under
        // sustained IO; the temperature sampler captures it separately.
        if let t = s.temp?.ssdTempC {
            ioParts.append(String(format: "SSD %.0f °C", t))
        }
        io.stringValue = ioParts.joined(separator: "  ·  ")
        graph.setSeries([
            .init(name: "Read", color: .systemGreen, values: history?.diskRead ?? [],
                  format: Fmt.rate, axisFormat: Fmt.compact),
            .init(name: "Write", color: .systemOrange, values: history?.diskWrite ?? [],
                  format: Fmt.rate, axisFormat: Fmt.compact),
        ])
    }

    // MARK: v0.11 — horizontal capacity indicators

    /// Rebuild the bar rows only when the volume set changed (mount/unmount,
    /// resize, or the apfs cache producing a new breakdown); otherwise just
    /// refresh the existing bars' segment fractions in place.
    private func rebuildBarsIfNeeded(_ vols: [VolumeGroup]) {
        let signature = vols.map { v in
            v.mountPoint + "|" + v.name + "|" + String(v.total) + "|" + String(v.available) + "|"
                + v.segments.map { "\($0.name):\($0.bytes)" }.joined(separator: ",")
        }.joined(separator: " ;; ")
        if signature == builtSignature {
            for v in vols {
                if let bar = barsByMount[v.mountPoint] {
                    setBarSegments(bar, for: v)
                }
            }
            return
        }
        builtSignature = signature
        barsByMount.removeAll()
        for sub in barsBox.arrangedSubviews {
            barsBox.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        for v in vols {
            let bar = WidgetUI.bar(barsBox)
            // forceWidths ran before the first sample (barsBox was empty
            // then), so pin the dynamic rows to the stack's edges manually.
            WidgetUI.repinWidths(bar, in: barsBox)
            bar.toolTip = String(format: "%@ (%@): %@ used of %@ (%.0f%%)",
                                 v.name, v.mountPoint,
                                 Fmt.bytes(Double(v.usedBytes)), Fmt.bytes(Double(v.total)), v.usedPct)
            setBarSegments(bar, for: v)
            barsByMount[v.mountPoint] = bar
            if v.segments.count >= 2 {
                let legend = WidgetUI.smallRowWrapped(barsBox)
                WidgetUI.repinWidths(legend, in: barsBox)
                legend.attributedStringValue = legendText(v.segments)
            }
        }
    }

    /// Boot container with a volume breakdown → one colored segment per APFS
    /// volume (its share of the container's TOTAL — the free space is the
    /// empty part of the track); any other volume → a single block covering
    /// its used fraction.
    private func setBarSegments(_ bar: BarView, for v: VolumeGroup) {
        let total = Double(max(1, v.total))
        if v.segments.count >= 2 {
            bar.segs = v.segments.map { (frac: Double($0.bytes) / total, color: Self.segmentColor($0.name)) }
        } else {
            bar.segs = [(frac: Double(v.usedBytes) / total, color: .systemBlue)]
        }
    }

    /// Stable color per APFS volume role — the legend chips reuse it.
    private static func segmentColor(_ name: String) -> NSColor {
        switch name {
        case "System": return .systemBlue
        case "Data": return .systemGreen
        case "VM": return .systemOrange
        case "Preboot": return .systemPurple
        case "Recovery": return .systemPink
        case "Update": return .systemYellow
        default: return .systemGray
        }
    }

    /// "■ Data 660.0 GB · ■ System 11.8 GB · ■ VM 9.0 GB …" — colored chip +
    /// human-readable size per segment (same color as the bar segment).
    private func legendText(_ segs: [VolumeSegment]) -> NSAttributedString {
        let dimFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let dim: [NSAttributedString.Key: Any] = [
            .font: dimFont, .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let out = NSMutableAttributedString()
        for (i, seg) in segs.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: "  ·  ", attributes: dim)) }
            out.append(NSAttributedString(string: "■ ", attributes: [
                .font: dimFont, .foregroundColor: Self.segmentColor(seg.name),
            ]))
            out.append(NSAttributedString(
                string: "\(seg.name) \(Fmt.bytes(Double(seg.bytes)))", attributes: dim))
        }
        return out
    }
}

final class NetworkWidget: MonitorWidget {
    let id = "network"
    let title = "Network"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        // v0.3: rx + tx on ONE graph (blue/orange), one graph per row so
        // bursts line up in time with the other widgets' charts.
        graph = WidgetUI.graph(box, height: 84)
        WidgetUI.smallRow(box, text: "↓ receive · ↑ transmit (physical interfaces)")
        return card
    }

    func apply(_ s: Sample) {
        if let n = s.net {
            value.stringValue = String(format: "↓ %@ · ↑ %@   (total ↓ %@ · ↑ %@)",
                                          Fmt.rate(n.rxBytesPerSec), Fmt.rate(n.txBytesPerSec),
                                          Fmt.bytes(Double(n.totalRx)), Fmt.bytes(Double(n.totalTx)))
        }
        graph.setSeries([
            .init(name: "↓ RX", color: .systemBlue, values: history?.netRx ?? [],
                  format: Fmt.rate, axisFormat: Fmt.compact),
            .init(name: "↑ TX", color: .systemOrange, values: history?.netTx ?? [],
                  format: Fmt.rate, axisFormat: Fmt.compact),
        ])
    }
}

final class ProcessWidget: MonitorWidget {
    let id = "processes"
    let title = "Processes"
    var history: History?
    private var cpuValue: NSTextField!
    private var memValue: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        cpuValue = WidgetUI.smallRow(box, text: "top CPU: —")
        memValue = WidgetUI.smallRow(box, text: "top MEM: —")
        // v0.4: make the new cadence visible so the calmer list is not
        // mistaken for a frozen one.
        WidgetUI.smallRow(box, text: "CPU = 10 s average · list refreshes every 5 s")
        return card
    }

    func apply(_ s: Sample) {
        if let pr = s.procs {
            if !pr.topCPU.isEmpty {
                cpuValue.stringValue = "top CPU: " + pr.topCPU.map {
                    String(format: "%@(%d) %.0f%%", $0.name, Int($0.pid), $0.cpuPct)
                }.joined(separator: ", ")
            }
            if !pr.topMemory.isEmpty {
                memValue.stringValue = "top MEM: " + pr.topMemory.map {
                    String(format: "%@(%d) %@", $0.name, Int($0.pid), Fmt.bytes(Double($0.rss)))
                }.joined(separator: ", ")
            }
        }
    }
}

// v0.5: memory bandwidth — DRAM read/write traffic from the IOReport
// "AMC Stats | Perf Counters" DCS byte counters (delta'd per tick). Only
// exists on Apple Silicon with the group present; elsewhere sample() is nil
// and the card shows a placeholder instead of a fake flat line.
final class BandwidthWidget: MonitorWidget {
    let id = "bandwidth"
    let title = "Memory Bandwidth"
    var history: History?
    private var graph: GraphView!
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        graph = WidgetUI.graph(box, height: 84)
        WidgetUI.smallRow(box, text: "DRAM traffic via IOReport AMC counters (sudoless)")
        return card
    }

    func apply(_ s: Sample) {
        if let b = s.bw {
            value.stringValue = String(format: "Read %.1f GB/s · Write %.1f GB/s", b.readGBs, b.writeGBs)
        } else {
            value.stringValue = "no AMC bandwidth counters on this Mac"
        }
        let fmt = { String(format: "%.1fG", $0) }
        let intFmt = { String(format: "%.0f", $0) }
        graph.setSeries([
            .init(name: "RD", color: .systemBlue, values: history?.bwReadGB ?? [], format: fmt, axisFormat: intFmt),
            .init(name: "WR", color: .systemOrange, values: history?.bwWriteGB ?? [], format: fmt, axisFormat: intFmt),
        ])
    }
}

// MARK: - Registry

enum WidgetRegistry {
    static func make(_ id: String) -> MonitorWidget? {
        switch id {
        case "system": return SystemWidget()
        case "cpu": return CPUWidget()
        case "memory": return MemoryWidget()
        case "gpu": return GPUWidget()
        case "temps": return TempWidget()
        case "fans": return FanWidget()
        case "power": return PowerWidget()
        case "bandwidth": return BandwidthWidget()
        case "disks": return DiskWidget()
        case "network": return NetworkWidget()
        case "processes": return ProcessWidget()
        default: return nil
        }
    }
}

// MARK: - Shared view + formatting helpers

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

enum Fmt {
    static func bytes(_ b: Double) -> String {
        if b < 1024 { return String(format: "%.0f B", b) }
        let kb = b / 1024
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        let mb = kb / 1024
        if mb < 1024 { return String(format: "%.1f MB", mb) }
        let gb = mb / 1024
        if gb < 1024 { return String(format: "%.1f GB", gb) }
        return String(format: "%.2f TB", gb / 1024)
    }

    static func rate(_ bps: Double) -> String {
        bytes(bps) + "/s"
    }

    /// Compact form for graph axis ticks (v0.3): no unit suffixes, short
    /// enough to fit the y-axis margin (e.g. "1.2M", "850K", "42").
    static func compact(_ b: Double) -> String {
        if b >= 1e9 { return String(format: "%.1fG", b / 1e9) }
        if b >= 1e6 { return String(format: "%.1fM", b / 1e6) }
        if b >= 1e3 { return String(format: "%.0fK", b / 1e3) }
        return String(format: "%.0f", b)
    }

    static func gb(_ b: Double) -> String {
        String(format: "%.0f GB", b / 1e9)
    }

    static func uptime(_ bootEpoch: TimeInterval) -> String {
        let secs = max(0, Date().timeIntervalSince1970 - bootEpoch)
        let d = Int(secs) / 86400
        let h = (Int(secs) % 86400) / 3600
        let m = (Int(secs) % 3600) / 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        return "\(m)m"
    }
}