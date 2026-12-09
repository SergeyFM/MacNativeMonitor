#!/usr/bin/env swift
// tools/make_icon.swift — renders the Mac Native Monitor app icon + media logo.
//
// Usage:  swift tools/make_icon.swift <outDir>
//         iconutil -c icns <outDir>/appicon.iconset -o <outDir>/AppIcon.icns
//
// Design: dark graphite squircle, very light grid, two rising polylines
// (green = CPU, cyan = memory/net) with a glowing "now" dot — the app's own
// motif. Everything scales from one normalized point set so 16 px and
// 1024 px stay recognizably the same icon; grid + glow drop out below
// 100/128 px and the polyline simplifies below 64 px.
//
// Outputs (all PNG, sRGB, straight alpha):
//   <outDir>/appicon.iconset/icon_*.png   (10 sizes for iconutil)
//   <outDir>/logo-1024.png  logo-512.png  favicon-256.png   (media use)
//   <outDir>/logo.svg                                  (vector, media use)

import AppKit

// MARK: - design data

/// Normalized plot rectangle inside the icon (fractions of the canvas).
private let plotX0: CGFloat = 0.13, plotX1: CGFloat = 0.87
private let plotY0: CGFloat = 0.15, plotY1: CGFloat = 0.83

/// Green "CPU" trace — bottom-left to top-right with jitter.
private let cpuPoints: [(CGFloat, CGFloat)] = [
    (0.02, 0.22), (0.14, 0.36), (0.24, 0.28), (0.36, 0.50), (0.47, 0.42),
    (0.58, 0.64), (0.70, 0.56), (0.80, 0.72), (0.90, 0.68), (0.98, 0.86),
]
/// Cyan "memory/net" trace — lower, calmer.
private let memPoints: [(CGFloat, CGFloat)] = [
    (0.02, 0.12), (0.16, 0.20), (0.30, 0.16), (0.44, 0.28), (0.58, 0.24),
    (0.72, 0.36), (0.86, 0.32), (0.98, 0.44),
]

private let cpuColor = NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1)   // #30d158
private let memColor = NSColor(srgbRed: 0.39, green: 0.82, blue: 1.00, alpha: 1)   // #64d2ff
private let bgColorTop = NSColor(srgbRed: 0.165, green: 0.175, blue: 0.225, alpha: 1)
private let bgColorBottom = NSColor(srgbRed: 0.055, green: 0.065, blue: 0.095, alpha: 1)

/// Map normalized (0..1, y-up) plot coordinates to canvas points.
private func mapPoint(_ p: (CGFloat, CGFloat), _ s: CGFloat) -> NSPoint {
    NSPoint(x: (plotX0 + p.0 * (plotX1 - plotX0)) * s,
            y: (plotY0 + p.1 * (plotY1 - plotY0)) * s)
}

/// Drop every other interior point so tiny icons don't turn to mush.
private func simplify(_ pts: [(CGFloat, CGFloat)]) -> [(CGFloat, CGFloat)] {
    guard pts.count > 4 else { return pts }
    var out: [(CGFloat, CGFloat)] = [pts[0]]
    for i in stride(from: 1, to: pts.count - 1, by: 2) { out.append(pts[i]) }
    out.append(pts[pts.count - 1])
    return out
}

// MARK: - rendering

private func drawIcon(size s: CGFloat) {
    let scale = s / 1024.0
    let radius = s * 0.2237   // macOS icon corner proportion

    // Background squircle with a subtle vertical gradient.
    let bg = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: s, height: s),
                          xRadius: radius, yRadius: radius)
    if let grad = NSGradient(colors: [bgColorTop, bgColorBottom]) {
        grad.draw(in: bg, angle: -90)
    } else {
        bgColorBottom.setFill(); bg.fill()
    }
    // Hairline inner border for definition on light desktops.
    NSColor(white: 1, alpha: 0.10).setStroke()
    let border = NSBezierPath(roundedRect: NSRect(x: scale, y: scale,
                                                  width: s - 2 * scale, height: s - 2 * scale),
                              xRadius: radius - scale, yRadius: radius - scale)
    border.lineWidth = max(1, 2 * scale)
    border.stroke()

    // Very light grid (large sizes only).
    if s >= 100 {
        NSColor(white: 1, alpha: 0.07).setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = max(1, 2 * scale)
        for i in 1...4 {
            let y = (plotY0 + CGFloat(i) / 5 * (plotY1 - plotY0)) * s
            grid.move(to: NSPoint(x: plotX0 * s, y: y))
            grid.line(to: NSPoint(x: plotX1 * s, y: y))
        }
        for i in 1...5 {
            let x = (plotX0 + CGFloat(i) / 6 * (plotX1 - plotX0)) * s
            grid.move(to: NSPoint(x: x, y: plotY0 * s))
            grid.line(to: NSPoint(x: x, y: plotY1 * s))
        }
        grid.stroke()
    }

    // Traces.
    let small = s < 64
    let lineW = max(2.5, 30 * scale)
    func strokeTrace(_ pts: [(CGFloat, CGFloat)], _ color: NSColor) {
        let use = small ? simplify(pts) : pts
        let path = NSBezierPath()
        path.lineWidth = lineW
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        for (i, p) in use.enumerated() {
            let q = mapPoint(p, s)
            if i == 0 { path.move(to: q) } else { path.line(to: q) }
        }
        if s >= 128 {   // glow
            NSGraphicsContext.current?.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = color.withAlphaComponent(0.55)
            shadow.shadowBlurRadius = 20 * scale
            shadow.shadowOffset = .zero
            shadow.set()
        }
        color.setStroke()
        path.stroke()
        if s >= 128 { NSGraphicsContext.current?.restoreGraphicsState() }
    }
    strokeTrace(memPoints, memColor)
    strokeTrace(cpuPoints, cpuColor)

    // Glowing "now" dot at the end of the green trace.
    let tip = mapPoint(cpuPoints[cpuPoints.count - 1], s)
    if !small {
        cpuColor.withAlphaComponent(0.30).setFill()
        NSBezierPath(ovalIn: NSRect(x: tip.x - 30 * scale, y: tip.y - 30 * scale,
                                    width: 60 * scale, height: 60 * scale)).fill()
    }
    NSColor.white.setFill()
    NSBezierPath(ovalIn: NSRect(x: tip.x - 13 * scale, y: tip.y - 13 * scale,
                                width: 26 * scale, height: 26 * scale)).fill()
}

private func renderPNG(size: Int, to url: URL) {
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else {
        fatalError("bitmap alloc failed")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    drawIcon(size: CGFloat(size))
    NSGraphicsContext.restoreGraphicsState()
    guard let data = rep.representation(using: .png, properties: [:]),
          (try? data.write(to: url)) != nil else {
        fatalError("write failed: \(url.path)")
    }
}

// MARK: - SVG (media use)

private func writeSVG(to url: URL) {
    func poly(_ pts: [(CGFloat, CGFloat)]) -> String {
        pts.map { p in
            let x = (plotX0 + p.0 * (plotX1 - plotX0)) * 1024
            let y = 1024 - (plotY0 + p.1 * (plotY1 - plotY0)) * 1024   // SVG y is down
            return String(format: "%.1f,%.1f", x, y)
        }.joined(separator: " ")
    }
    let tip = cpuPoints[cpuPoints.count - 1]
    let tipX = (plotX0 + tip.0 * (plotX1 - plotX0)) * 1024
    let tipY = 1024 - (plotY0 + tip.1 * (plotY1 - plotY0)) * 1024
    var grid = ""
    for i in 1...4 {
        let y = 1024 - (plotY0 + CGFloat(i) / 5 * (plotY1 - plotY0)) * 1024
        grid += String(format: "  <line x1=\"%.0f\" y1=\"%.0f\" x2=\"%.0f\" y2=\"%.0f\"/>\n",
                       plotX0 * 1024, y, plotX1 * 1024, y)
    }
    for i in 1...5 {
        let x = (plotX0 + CGFloat(i) / 6 * (plotX1 - plotX0)) * 1024
        grid += String(format: "  <line x1=\"%.0f\" y1=\"%.0f\" x2=\"%.0f\" y2=\"%.0f\"/>",
                       x, plotY0 * 1024, x, plotY1 * 1024) + "\n"
    }
    let svg = """
    <svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
      <defs>
        <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stop-color="#2a2c39"/>
          <stop offset="1" stop-color="#0e1018"/>
        </linearGradient>
      </defs>
      <rect width="1024" height="1024" rx="229" fill="url(#bg)"/>
      <rect x="2" y="2" width="1020" height="1020" rx="227" fill="none" stroke="#ffffff" stroke-opacity="0.10" stroke-width="2"/>
      <g stroke="#ffffff" stroke-opacity="0.07" stroke-width="2">
    \(grid)  </g>
      <polyline points="\(poly(memPoints))" fill="none" stroke="#64d2ff" stroke-width="30" stroke-linecap="round" stroke-linejoin="round"/>
      <polyline points="\(poly(cpuPoints))" fill="none" stroke="#30d158" stroke-width="30" stroke-linecap="round" stroke-linejoin="round"/>
      <circle cx="\(String(format: "%.0f", tipX))" cy="\(String(format: "%.0f", tipY))" r="30" fill="#30d158" opacity="0.30"/>
      <circle cx="\(String(format: "%.0f", tipX))" cy="\(String(format: "%.0f", tipY))" r="13" fill="#ffffff"/>
    </svg>
    """
    try? svg.write(to: url, atomically: true, encoding: .utf8)
}

// MARK: - main

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: swift make_icon.swift <outDir>\n".data(using: .utf8)!)
    exit(2)
}
let outDir = URL(fileURLWithPath: args[1], isDirectory: true)
let fm = FileManager.default
try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)
let iconset = outDir.appendingPathComponent("appicon.iconset")
try? fm.createDirectory(at: iconset, withIntermediateDirectories: true)

// iconutil requires exactly these names/sizes.
let iconsetSizes: [(String, Int)] = [
    ("icon_16x16.png", 16), ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32), ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128), ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256), ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512), ("icon_512x512@2x.png", 1024),
]
for (name, px) in iconsetSizes {
    renderPNG(size: px, to: iconset.appendingPathComponent(name))
}
renderPNG(size: 1024, to: outDir.appendingPathComponent("logo-1024.png"))
renderPNG(size: 512, to: outDir.appendingPathComponent("logo-512.png"))
renderPNG(size: 256, to: outDir.appendingPathComponent("favicon-256.png"))
writeSVG(to: outDir.appendingPathComponent("logo.svg"))
print("wrote iconset (\(iconsetSizes.count) png) + logo-1024/512 + favicon-256 + logo.svg to \(outDir.path)")