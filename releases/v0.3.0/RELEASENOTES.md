# Mac Native Monitor v0.3.0

**Graphs for every metric, multi-series overlays, GPU utilization,
persisted window size, per-widget menu-bar indicators.**

Native macOS system monitor for Apple Silicon — pure AppKit + private Apple
frameworks, no sudo, no Xcode. Built with `swiftc` + Command Line Tools.

![Main window](screenshots/main-window.png)

## What's new in v0.3.0

### Every metric is a graph
- CPU, memory, GPU, temperatures, fans, power and disks now draw **live
  charts**: very light gridlines, labeled Y axis (values) and X axis (time —
  `now`, `30s`, `60s`, …), a color legend showing the current value, and a
  current-value dot at the leading edge.
- New samples grow **from the left** — the old behavior stretched the first
  samples across the whole chart width as one long line.

### Multi-series overlays (same chart, different colors)
- **Fans** — every blade on one chart in its own color.
- **Network** — ↓RX and ↑TX overlaid.
- **Disks** — read and write overlaid.
- **Power** — chip / CPU / GPU / DRAM / DCS rails overlaid (dead rails are
  skipped, not drawn as flat zero lines).
- Each series auto-scales **independently**, so a small signal never hides
  under a large one; one graph per widget line keeps everything comparable at
  the same moment in time.

### GPU utilization
- New GPU utilization graph next to GPU memory, read from the
  `AGXAccelerator` `PerformanceStatistics` key `Device Utilization %`
  (sudoless). Validated on M2 Ultra: 11 % at idle, 85 % under load.
- The key name is configurable in Settings ▸ Sensors ▸ *GPU utilization key*
  in case Apple renames it; an empty value hides the graph instead of faking 0.

### Window size is remembered
- The window size is saved to `settings.json` (debounced after resizing) and
  restored on the next launch, with a sanity minimum of 380×480.

### Menu-bar indicators — per-widget checkboxes
- Settings ▸ Widgets now has two checkboxes per widget: **Visible** (main
  window) and **Status bar** (menu-bar readout, e.g. `⚡11% ▦64G 🌡60° 43W`).
  Pick exactly which indicators appear in the macOS menu bar; defaults match
  v0.2 (CPU, memory, temperatures, power).

### Smaller toolbar
- Appearance and Settings are now compact **icon-only** toolbar buttons
  (tooltips on hover); labels removed.

### Settings compatibility
- `schemaVersion` 2. Old v0.2 `settings.json` files load as-is: missing
  fields fall back to machine-detected defaults (tolerant decode; unknown
  keys ignored). Export/import still moves the whole configuration as one
  JSON file (see `settings-example.json` in this folder).

## Install

```bash
unzip MacNativeMonitor-v0.3.0.zip
open MacNativeMonitor.app
```

Requires macOS 13+ on Apple Silicon. Ad-hoc signed (no Developer ID); if
Gatekeeper complains, right-click ▸ Open once.

## Verified on

- Mac14,14 (M2 Ultra, 24 cores, 64 GB), macOS 26.7.1
- `--selftest` prints one JSON sample and exits 0 — includes
  `gpu.utilPct` (11 % at idle on the test machine), fans (min 1000 /
  max 3500 RPM), power rails (417 Energy Model channels), 84 CPU
  temperature sensors
- Metrics cross-checked against `macmon` (ground truth) — see ../RESEARCH.md
- UI verified by screenshot + OCR: graphs, axes, legends, per-widget
  "Status bar" checkboxes, icon-only toolbar, menu-bar readout
- Window-size persistence verified end-to-end (resize → settings.json →
  restored on relaunch)

## Files

| File | Purpose |
|---|---|
| `MacNativeMonitor-v0.3.0.zip` | the app bundle |
| `settings-example.json` | example exported configuration (sensor keys + widgets + menu-bar flags + appearance) |
| `README.md` / `README.html` | user documentation (HTML regenerated from Markdown by `tools/readme_html.py`) |
| `screenshots/` | main window, settings window, menu-bar item |
| `RELEASENOTES.md` | this file |

SHA-256: 12fa25363150d98eb08071105eefc6bb0b682d4cae9dbafea58186a39474de6f
