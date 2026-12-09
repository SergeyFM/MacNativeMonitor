# Mac Native Monitor v0.5.0

**Grafana-style hover crosshair with value chips, four new indicators (wall
power, SSD temperature, thermal-pressure state, memory bandwidth), a
fixed-geometry status bar with full fan RPM, 50 % taller graphs, per-core
digits, and settings padding with tolerant config decoding.**

Native macOS system monitor for Apple Silicon — pure AppKit + private Apple
frameworks, no sudo, no Xcode. Built with `swiftc` + Command Line Tools.

![Main window](screenshots/main-window.png)

## What's new in v0.5.0

### Grafana-style hover crosshair
- Moving the mouse over **any** graph draws a vertical guide at the cursor
  with a marker dot where it crosses each series and a **value chip** showing
  what that series reads at that exact time (°C, %, GB/s, …).
- The crosshair renders above lines and legends, tracks the nearest sample
  in the visible time window, and disappears when the mouse leaves the
  graph. Verified with a differential pixel probe + screenshot
  (`screenshots/hover-crosshair.png`).

### Four new indicators
- **Wall / adapter input power** — SMC `PDTR` (the standard Apple-Silicon
  power-in key; `PSTR` is a mirror). Total system draw including conversion
  losses, so it reads higher than the sum of the chip rails. Shown in the
  Power card details and the status-bar power segment.
- **SSD (NAND) temperature** — the storage sensor that used to be excluded
  from the temperature list is now captured as a dedicated reading and shown
  on the Disks card (`ssdTempNamePatterns`, default `["NAND"]`).
- **Thermal-pressure state** — nominal / fair / serious / critical from
  `ProcessInfo.thermalState`, shown on the System card.
- **Memory bandwidth** — read/write GB/s across all memory channels from the
  IOReport **AMC** counters (255 channels on M2 Ultra), as its own widget
  with a live graph and an optional status-bar segment.

### Status bar, fixed geometry
- **All fans** are listed with **full RPM numbers** (no `K` abbreviation):
  `Fan0 1223 · Fan1 1226` style, never truncated.
- Every field is a **constant-width monospaced slot**, so the menu-bar item
  keeps a stable length while values tick (verified: item width unchanged
  across live updates with wildly different digit counts).
- The per-widget **Status bar** checkbox now only appears for widgets that
  can actually render in the menu bar — **System** and **Processes** have no
  checkbox at all.

### Main window
- The **Power card shows its numbers**: chip wattage in the card header and
  every rail (CPU/GPU/DRAM/DCS/ANE/GPU-SRAM) plus the wall-power reading in
  the detail line.
- **All graphs are 50 % taller** (56 → 84 pt plot area).
- The CPU **per-core bars carry their percentage digits** underneath, and
  the cores block spans the same width as the graphs.

### Settings
- **20 pt padding** between the form content and the window edges.
- **Tolerant config decoding** — settings files written by older versions
  keep loading; keys added since (e.g. `ssdTempNamePatterns`,
  `powerWallSMCKey`) fall back to their defaults instead of failing the
  file. Schema version bumped to **4**.
- New rows for the SSD temperature patterns and the wall-power SMC key.

## Install

```bash
unzip MacNativeMonitor-v0.5.0.zip
open MacNativeMonitor.app
```

Requires macOS 13+ on Apple Silicon. Ad-hoc signed (no Developer ID); if
Gatekeeper complains, right-click ▸ Open once.

## Verified on

- Mac14,14 (M2 Ultra, 24 cores, 64 GB), macOS 26.7.1
- `--selftest` prints one JSON sample and exits 0 — includes
  `system.thermalState` (0 = nominal), `power.dcInW` (32.9 W wall input via
  `PDTR`), `temp.ssdTempC` (42 °C), `bandwidth` (255 AMC channels,
  17.2 GB/s read at sample time), 2 fans at full RPM (1223/1226), 108 IOHID
  temperature sensors (84 classified CPU), 417 Energy Model power channels,
  391 processes
- Hover crosshair verified on CPU/temperature graphs: vertical guide at the
  cursor + per-series value chips, confirmed by differential pixel probe and
  screenshot; guide vanishes on mouse-exit
- Status bar: item width measured constant across live value changes; fans
  rendered at full RPM in `screenshots/menubar-item.png`
- Power card digits + wall-power reading visible in
  `screenshots/main-window.png`
- Tolerant decoding: a v0.4-era settings file (no `ssdTempNamePatterns` /
  `powerWallSMCKey` keys) loads and fills them with defaults

## Files

| File | Purpose |
|---|---|
| `MacNativeMonitor-v0.5.0.zip` | the app bundle (version 0.5.0, build 4) |
| `settings-example.json` | example exported configuration (schema 4: sensor keys incl. SSD patterns + wall-power key, 11 widgets + menu-bar flags, appearance, `graphWindowSeconds`) |
| `README.md` / `README.html` | user documentation (HTML regenerated from Markdown by `tools/readme_html.py`) |
| `img/logo-512.png` | logo referenced by the README/HTML |
| `screenshots/` | main window, settings window, menu-bar item, hover crosshair |
| `RELEASENOTES.md` | this file |
SHA-256: 922be0f58addf20948f53603c5c958935a8fda5569197fcecffc1080cd792777
