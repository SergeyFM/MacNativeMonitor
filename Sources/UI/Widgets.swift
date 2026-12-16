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
    /// `headerAccessory` (v0.15) is placed right-aligned on the header row
    /// (the error-list button) — a spacer soaks the slack so the card's
    /// .width alignment keeps stretching it.
    static func card(_ title: String, headerAccessory: NSView? = nil) -> (NSStackView, NSStackView) {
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
        if let acc = headerAccessory {
            card.removeArrangedSubview(header)
            header.removeFromSuperview()
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 6
            row.translatesAutoresizingMaskIntoConstraints = false
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(header)
            row.addArrangedSubview(spacer)
            row.addArrangedSubview(acc)
            card.addArrangedSubview(row)
        }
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
        // v0.13: keep the constraint handle — MainViewController's
        // adaptGraphHeights() retargets it to fill the viewport.
        let hc = g.heightAnchor.constraint(equalToConstant: height)
        hc.isActive = true
        g.heightConstraint = hc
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
        // v0.13: GiB — a "64 GB" Mac has 64 GiB = 68.7 decimal GB; the old
        // decimal rendering rounded that to "69 GB RAM".
        WidgetUI.smallRow(box, text: "\(SystemInfo.model) · macOS \(SystemInfo.osVersion) · \(SystemInfo.physicalCores) cores · \(Fmt.gib(Double(SystemInfo.totalMemory), 0)) RAM")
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
    private var freqGraph: GraphView!
    private var value: NSTextField!
    private var perCore: PerCoreView!
    private var freqRow: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        graph = WidgetUI.graph(box, height: 84, fixedMax: 100)
        perCore = PerCoreView()
        perCore.translatesAutoresizingMaskIntoConstraints = false
        // v0.12: 63 = 51 + 12 for the cluster captions above the bars.
        perCore.heightAnchor.constraint(equalToConstant: 63).isActive = true
        box.addArrangedSubview(perCore)
        // v0.12: frequency chart — P/E cluster + GPU clocks on one shared
        // MHz axis (fixedMax set from the DVFS tables once known) — and the
        // current-values row below it.
        freqGraph = WidgetUI.graph(box, height: 84)
        freqRow = WidgetUI.smallRow(box)
        return card
    }

    func apply(_ s: Sample) {
        if let c = s.cpu {
            value.stringValue = String(format: "Total %.1f%%  (%d cores)", c.totalPct, c.coreCount)
            // v0.12: group the bars into clusters when the frequency sampler
            // knows the topology (host-core → P/E mapping); flat strip
            // otherwise. Section order follows the bar order (host cores).
            if let f = s.freq, f.coreClusters.count == c.corePct.count {
                var pLv: [Double] = [], eLv: [Double] = [], mLv: [Double] = []
                for (i, lv) in c.corePct.enumerated() {
                    switch f.coreClusters[i] {
                    case .p: pLv.append(lv)
                    case .e: eLv.append(lv)
                    case .m: mLv.append(lv)
                    }
                }
                var groups: [CoreGroup] = []
                if !eLv.isEmpty { groups.append(CoreGroup(label: "Efficiency ×\(eLv.count)", levels: eLv)) }
                if !mLv.isEmpty { groups.append(CoreGroup(label: "Medium ×\(mLv.count)", levels: mLv)) }
                if !pLv.isEmpty { groups.append(CoreGroup(label: "Performance ×\(pLv.count)", levels: pLv)) }
                perCore.setGroups(groups)
            } else {
                perCore.setLevels(c.corePct)
            }
        }
        graph.setSeries([
            .init(name: "CPU", color: .systemGreen, values: history?.cpuPct ?? [],
                  format: { String(format: "%.0f%%", $0) },
                  axisFormat: { String(format: "%.0f", $0) }),
        ])
        // v0.12: frequency chart + current-values row.
        let f = s.freq
        let mhzFormat = { String(format: "%.0f MHz", $0) }
        let mhzAxis = { String(format: "%.0f", $0) }
        freqGraph.setSeries([
            .init(name: "P-cluster", color: .systemGreen, values: history?.freqPMHz ?? [],
                  format: mhzFormat, axisFormat: mhzAxis),
            .init(name: "E-cluster", color: .systemOrange, values: history?.freqEMHz ?? [],
                  format: mhzFormat, axisFormat: mhzAxis),
            .init(name: "GPU", color: .systemPurple, values: history?.freqGMHz ?? [],
                  format: mhzFormat, axisFormat: mhzAxis),
        ])
        if let f {
            freqGraph.setFixedMax(max(f.pMaxMHz, f.eMaxMHz, f.gpuMaxMHz, 100) * 1.05)
        }
        var parts: [String] = []
        if let v = f?.pMHz { parts.append(String(format: "P-cluster %.0f MHz", v)) }
        if let v = f?.eMHz { parts.append(String(format: "E-cluster %.0f MHz", v)) }
        if let v = f?.mMHz { parts.append(String(format: "M-cluster %.0f MHz", v)) }
        if let v = f?.gpuMHz { parts.append(String(format: "GPU %.0f MHz", v)) }
        freqRow.stringValue = parts.isEmpty ? "—" : parts.joined(separator: " · ")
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
        // v0.13: caption (user asked how this graph differs from the GPU
        // card's memory chart): system RAM, not VRAM.
        WidgetUI.smallRow(box, text: "System RAM used (%)")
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
            // v0.13: GiB, same reason as the SYSTEM card — the total must
            // read "64 GB", not "69 GB".
            value.stringValue = String(format: "Used %@ / %@ (%.1f%%)",
                                          Fmt.gib(Double(m.usedBytes)), Fmt.gib(Double(m.totalBytes), 0), m.usedPct)
            detail.stringValue = String(format: "Wired %@ · Compressed %@",
                                        Fmt.gib(Double(m.wiredBytes)), Fmt.gib(Double(m.compressedBytes)))
            // v0.11: dedicated Swap Used row (hidden when no swap is configured).
            if m.swapTotalBytes > 0 {
                swapRow.isHidden = false
                swapRow.stringValue = String(format: "Swap used %@ / %@",
                                             Fmt.gib(Double(m.swapUsedBytes)), Fmt.gib(Double(m.swapTotalBytes)))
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
    private var freqGraph: GraphView!
    private var memGraph: GraphView!
    private var value: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        // v0.3: GPU graphs + memory graph, each on its own row.
        // v0.14: the first chart plots the ABSOLUTE GPU clock (MHz) — the
        // utilization % stays in the value row above (user request: no
        // percentage on the graph, frequency belongs there). The axis is
        // pinned to the DVFS table's top state once the sampler knows it;
        // auto-scaled until then.
        value = WidgetUI.valueRow(box)          // v0.6: data line first, graph after
        freqGraph = WidgetUI.graph(box, height: 84)
        WidgetUI.smallRow(box, text: "GPU frequency (MHz)")
        memGraph = WidgetUI.graph(box, height: 84, fixedMax: 100)
        WidgetUI.smallRow(box, text: "GPU memory (VRAM) in use — % of allocated")
        return card
    }

    func apply(_ s: Sample) {
        // v0.13: the value row leads with the absolute GPU clock and puts
        // utilization in parentheses; v0.14 keeps that (the graph dropped
        // its percentage series — the MHz curve replaced it).
        if let g = s.gpu {
            let util = g.utilPct.map { String(format: "%.0f%%", $0) } ?? "—"
            let freqText = s.freq?.gpuMHz.map { String(format: "%.0f MHz (%@)", $0, util) } ?? util
            value.stringValue = String(format: "GPU %@ · Memory: %@ in use / %@ allocated",
                                        freqText, Fmt.gib(Double(g.inUseBytes)), Fmt.gib(Double(g.allocBytes)))
        }
        // v0.14: frequency chart in MHz; y-axis pinned to the DVFS max state
        // (+5% headroom) so idle and boost clocks stay comparable across
        // timeframes.
        var freqSeries: [GraphView.Series] = []
        if let gm = history?.freqGMHz, !gm.isEmpty {
            if let f = s.freq, f.gpuMaxMHz > 0 {
                freqGraph.setFixedMax(f.gpuMaxMHz * 1.05)
            }
            freqSeries = [.init(name: "GPU", color: .systemPurple, values: gm,
                                format: { String(format: "%.0f MHz", $0) },
                                axisFormat: { String(format: "%.0f", $0) })]
        }
        freqGraph.setSeries(freqSeries)
        let pctFormat = { String(format: "%.0f%%", $0) }
        let intFormat = { String(format: "%.0f", $0) }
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
    private var barsBox: NSStackView!
    private var graph: GraphView!
    private var io: NSTextField!
    private var emptyRow: NSTextField!
    // v0.13: the bars are rebuilt only when the volume SET changes (mount/
    // unmount); sizes and segment fractions refresh in place via rowsByMount,
    // so a disk-image mount/unmount no longer reshapes the card every 60 s
    // cache refresh.
    private var builtSignature = ""
    private var rowsByMount: [String: VolumeRow] = [:]

    /// One row per volume: [name] [capacity bar] [used/total · pct].
    /// v0.13: the name + size make each bar self-explanatory (the user asked
    /// what the bars mean — previously they were unlabeled, with the summary
    /// truncated in one line above). The color legend under the boot bar
    /// still explains the APFS segments.
    private final class VolumeRow {
        let stack: NSStackView
        let nameLabel: NSTextField
        let sizeLabel: NSTextField
        let bar: BarView
        var legend: NSTextField?

        init(volume: VolumeGroup) {
            stack = NSStackView()
            stack.orientation = .horizontal
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            nameLabel = NSTextField(labelWithString: volume.name)
            nameLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            nameLabel.textColor = .labelColor
            nameLabel.usesSingleLineMode = true
            nameLabel.lineBreakMode = .byTruncatingTail
            nameLabel.maximumNumberOfLines = 1
            nameLabel.widthAnchor.constraint(equalToConstant: 104).isActive = true
            nameLabel.setContentHuggingPriority(.required, for: .horizontal)
            sizeLabel = NSTextField(labelWithString: "")
            sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            sizeLabel.textColor = .secondaryLabelColor
            sizeLabel.alignment = .right
            sizeLabel.usesSingleLineMode = true
            sizeLabel.lineBreakMode = .byTruncatingHead
            sizeLabel.maximumNumberOfLines = 1
            sizeLabel.widthAnchor.constraint(equalToConstant: 118).isActive = true
            sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
            stack.addArrangedSubview(nameLabel)
            bar = WidgetUI.bar(stack)   // inserted after the name, fills the rest
            stack.addArrangedSubview(sizeLabel)
        }

        func update(_ v: VolumeGroup) {
            nameLabel.stringValue = v.name
            sizeLabel.stringValue = DiskWidget.sizeText(v)
            bar.toolTip = String(format: "%@ (%@): %@ used of %@ (%.0f%%)",
                                 v.name, v.mountPoint,
                                 Fmt.bytes(Double(v.usedBytes)), Fmt.bytes(Double(v.total)),
                                 v.usedPct)
            let total = Double(max(1, v.total))
            if v.segments.count >= 2 {
                bar.segs = v.segments.map { (frac: Double($0.bytes) / total,
                                             color: DiskWidget.segmentColor($0.name)) }
            } else {
                bar.segs = [(frac: Double(v.usedBytes) / total, color: .systemBlue)]
            }
            if let legend, v.segments.count >= 2 {
                legend.attributedStringValue = DiskWidget.legendText(v.segments)
            }
        }
    }

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        // v0.13: state what the bars mean in the window (user request).
        WidgetUI.smallRow(box, text: "One bar per volume · colors = APFS container contents")
        barsBox = NSStackView()
        barsBox.orientation = .vertical
        barsBox.alignment = .width
        barsBox.spacing = 5
        barsBox.translatesAutoresizingMaskIntoConstraints = false
        box.addArrangedSubview(barsBox)
        emptyRow = WidgetUI.smallRow(box, text: "no volumes found")
        emptyRow.isHidden = true
        // v0.3: read + write overlaid on one graph (green/orange).
        graph = WidgetUI.graph(box, height: 72)
        io = WidgetUI.smallRow(box)
        return card
    }

    func apply(_ s: Sample) {
        var ioParts: [String] = []
        if let d = s.disk {
            rebuildBarsIfNeeded(d.volumes)
            emptyRow.isHidden = !d.volumes.isEmpty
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

    /// Rebuild the bar rows only when the volume set changed (mount/unmount);
    /// the signature is the volume identity (mount + name + size) — sizes and
    /// segments refresh in place on every sample otherwise, so the card keeps
    /// a constant height across cache refreshes.
    private func rebuildBarsIfNeeded(_ vols: [VolumeGroup]) {
        var sigParts: [String] = []
        for v in vols {
            sigParts.append(v.mountPoint + "|" + v.name + "|" + String(v.total))
        }
        let signature = sigParts.joined(separator: ";;")
        if signature == builtSignature {
            for v in vols { rowsByMount[v.mountPoint]?.update(v) }
            return
        }
        builtSignature = signature
        rowsByMount.removeAll()
        for sub in barsBox.arrangedSubviews {
            barsBox.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        for v in vols {
            let row = VolumeRow(volume: v)
            // Insert BEFORE repinning: repinWidths activates constraints and
            // the views must share a common ancestor by then.
            barsBox.addArrangedSubview(row.stack)
            WidgetUI.repinWidths(row.stack, in: barsBox)
            row.update(v)
            rowsByMount[v.mountPoint] = row
            if v.segments.count >= 2 {
                let legend = WidgetUI.smallRowWrapped(barsBox)
                WidgetUI.repinWidths(legend, in: barsBox)
                legend.attributedStringValue = Self.legendText(v.segments)
                row.legend = legend
            }
        }
    }

    /// "814/995 GB · 82%" for big volumes, MB form for small ones (disk
    /// images round to 0/0 GB otherwise).
    static func sizeText(_ v: VolumeGroup) -> String {
        if Double(v.total) >= 1e10 {
            return String(format: "%.0f/%.0f GB · %.0f%%",
                          Double(v.total - v.available) / 1e9, Double(v.total) / 1e9, v.usedPct)
        }
        return String(format: "%.0f/%.0f MB · %.0f%%",
                      Double(v.total - v.available) / 1e6, Double(v.total) / 1e6, v.usedPct)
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
    private static func legendText(_ segs: [VolumeSegment]) -> NSAttributedString {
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

// v0.15: macOS errors — unified-log E/F entries via incremental log scans
// (see Modules/Errors.swift). Rows only, no graph: errors are sparse events,
// a flat zero line would say less than a counter.
final class SystemErrorsWidget: MonitorWidget {
    let id = "syserr"
    let title = "System Errors"
    var history: History?
    private var r1: NSTextField!
    private var r2: NSTextField!
    private var r3: NSTextField!

    func makeCard() -> NSView {
        // v0.15: little button after the title — opens the big error list
        // with a per-source filter (Sources/UI/ErrorsList.swift).
        let btn = NSButton()
        btn.isBordered = false
        btn.imagePosition = .imageOnly
        btn.image = NSImage(systemSymbolName: "list.bullet", accessibilityDescription: "Open error list")
        btn.contentTintColor = .secondaryLabelColor
        btn.toolTip = "Open the full error list with a source filter"
        btn.target = self
        btn.action = #selector(openErrorList)
        let (card, box) = WidgetUI.card(title, headerAccessory: btn)
        r1 = WidgetUI.valueRow(box)
        r2 = WidgetUI.valueRow(box)
        r3 = WidgetUI.smallRow(box)
        return card
    }

    @objc private func openErrorList() { ErrorsListController.shared.show() }

    func apply(_ s: Sample) {
        guard let l = s.logErr else {
            r1.stringValue = "—"
            r2.stringValue = "scanning the unified log…"
            r3.stringValue = ""
            return
        }
        SystemErrorsStore.shared.latest = l
        r1.stringValue = String(format: "Errors 60 s: %d · Faults 60 s: %d", l.errors60s, l.faults60s)
        r2.stringValue = "Last: " + (l.lastMessage.map { String($0.prefix(72)) } ?? "—")
        r3.stringValue = String(format: "Totals incl. 15 m pre-roll: %d E / %d F", l.totalErrors, l.totalFaults)
    }
}

// v0.15: memory errors — the platform ECC report (system_profiler, Intel
// Macs carry per-module error tables) plus the memory-error subset of the
// unified log. On Apple Silicon where no ECC counters exist the card says
// so instead of showing a fake zero.
final class MemoryErrorsWidget: MonitorWidget {
    let id = "memerr"
    let title = "Memory Errors"
    var history: History?
    private var r1: NSTextField!
    private var r2: NSTextField!

    func makeCard() -> NSView {
        let (card, box) = WidgetUI.card(title)
        r1 = WidgetUI.valueRow(box)
        r2 = WidgetUI.valueRow(box)
        WidgetUI.smallRow(box, text: "Surfaces: memory_errors.db ledger + system_profiler + unified log")
        return card
    }

    func apply(_ s: Sample) {
        if let e = s.ecc, !e.statusLine.isEmpty {
            r1.stringValue = e.statusLine
        } else {
            r1.stringValue = "reading the memory report…"
        }
        if let l = s.logErr {
            var line = "Memory errors in log: \(l.memErrors)"
            if let m = l.lastMemMessage { line += " · last: " + String(m.prefix(48)) }
            r2.stringValue = line
        } else {
            r2.stringValue = "—"
        }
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
        case "memerr": return MemoryErrorsWidget()
        case "syserr": return SystemErrorsWidget()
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

    /// v0.16d: status-bar form of `compact` — integer mantissas only, so
    /// every string is at most 4 characters ("999K", "316M", "2G", "466").
    /// The unit thresholds carry a half-digit margin so a value that would
    /// round to four digits promotes a unit instead of stretching the field.
    static func compactShort(_ b: Double) -> String {
        if b >= 999_500_000_000 { return String(format: "%.0fT", b / 1e12) }
        if b >= 999_500_000 { return String(format: "%.0fG", b / 1e9) }
        if b >= 999_500 { return String(format: "%.0fM", b / 1e6) }
        if b >= 999.5 { return String(format: "%.0fK", b / 1e3) }
        return String(format: "%.0f", b)
    }

    static func gb(_ b: Double) -> String {
        String(format: "%.0f GB", b / 1e9)
    }

    /// v0.13: binary gigabytes (GiB). Apple sells RAM in GiB — "64 GB" is
    /// 64 GiB = 68.7 decimal GB, so the old decimal rendering said "69 GB"
    /// on a 64 GB Mac. Fmt.gb stays decimal for disk volumes (their
    /// marketing unit).
    static func gib(_ b: Double, _ decimals: Int = 1) -> String {
        String(format: "%.\(decimals)f GB", b / (1024 * 1024 * 1024))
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