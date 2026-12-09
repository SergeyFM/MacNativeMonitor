# Mac Native Monitor v0.4.0

**Two-column layout at wide widths, graph timeframe dropdown, smooth 30 Hz
graph scrolling, 10 s-average process list, save-only persistence with an
unsaved-changes prompt, and a generated app icon.**

Native macOS system monitor for Apple Silicon — pure AppKit + private Apple
frameworks, no sudo, no Xcode. Built with `swiftc` + Command Line Tools.

![Main window](screenshots/main-window.png)

## What's new in v0.4.0

### Two columns when the window is wide
- Once the content area is at least **820 pt** wide, widget cards pack into
  **two height-balanced columns** (greedy packing, catalog order preserved
  within each column); narrowing the window falls back to one full-width
  column. Verified live: 1150 pt-wide window shows both columns.

### Graph timeframe dropdown
- Settings ▸ General ▸ **Graph timeframe** (30 s, 1, 2, 5, 15, 30 min, 1 h)
  sets the visible time window of **every** graph at once; X-axis labels
  rescale immediately (`now`, `45s`, `30s`, `15s`, … for a 1-minute window).
- The choice applies as soon as you pick it — no Save needed — and persists
  as `graphWindowSeconds` in `settings.json`.
- Sample buffers are now **time-based** (sized to the configured timeframe +
  refresh interval) with a hard memory cap, so a 1 h window at the 0.2 s
  interval stays bounded.

### Smooth graph scrolling
- A single shared **30 Hz repaint timer** slides the charts between sampler
  ticks, so motion stays fluid even at the 0.2 s refresh interval; the timer
  sleeps automatically when no graph is on screen.

### Process list: 10 s CPU averages
- The process table refreshes **once per 5 s** and the CPU column shows each
  process's **average utilization over the previous 10 s** (per-pid ring
  buffer), so transient spikes stop jittering the rankings. The cadence is
  made visible in the list footer: `CPU = 10 s average · list refreshes
  every 5 s`.

### Save semantics, hardened
- The **Save & Apply** button is now just **Save**.
- Closing the Settings window with unsaved changes asks **Save / Discard /
  Cancel** instead of silently dropping or silently keeping them.
- Controls with an immediate effect — per-widget **Status bar** checkboxes,
  appearance, graph timeframe, and the refresh interval once committed —
  apply and persist right away (and mark the form clean, so no bogus prompt
  appears). Everything else is written to disk **only** when you press Save.

### App icon
- Generated programmatically by `tools/make_icon.swift` into `img/`:
  `AppIcon.icns` (5 sizes), `AppIcon.iconset/` (10 PNGs), `logo-1024.png`,
  `logo-512.png`, `favicon-256.png`, `logo.svg`.
- Wired into the bundle via `CFBundleIconFile`/`CFBundleIconName` (build.sh
  copies `img/AppIcon.icns` into `Contents/Resources/`) and used as the
  README logo.

## Install

```bash
unzip MacNativeMonitor-v0.4.0.zip
open MacNativeMonitor.app
```

Requires macOS 13+ on Apple Silicon. Ad-hoc signed (no Developer ID); if
Gatekeeper complains, right-click ▸ Open once.

## Verified on

- Mac14,14 (M2 Ultra, 24 cores, 64 GB), macOS 26.7.1
- `--selftest` prints one JSON sample and exits 0 — includes
  `gpu.utilPct` (14 % under this session's load), 84 CPU temperature
  sensors, 2 fans, 417 Energy Model power channels, 392 processes
- Two-column layout verified by screenshot + OCR at a 1150 pt-wide window;
  single column below the 820 pt threshold
- Timeframe dropdown verified end-to-end: picking *1 minute* rescaled the
  axis labels to 45s/30s/15s and persisted `graphWindowSeconds: 60`;
  picking *2 minutes* persisted `120` immediately
- Save flow verified end-to-end: editing the refresh-interval field left
  `settings.json` untouched; pressing **Save** persisted the value and
  closed the window; closing with unsaved changes raised the
  Save/Discard/Cancel alert (Cancel kept the window and the edits);
  closing a clean window raised no prompt
- Status-bar checkbox verified to take effect immediately (menu-bar readout
  updated without Save)
- Process-list footer `CPU = 10 s average • list refreshes every 5 s`
  visible in the main-window screenshot

## Files

| File | Purpose |
|---|---|
| `MacNativeMonitor-v0.4.0.zip` | the app bundle (with `AppIcon.icns`) |
| `settings-example.json` | example exported configuration (sensor keys + widgets + menu-bar flags + appearance + `graphWindowSeconds`) |
| `README.md` / `README.html` | user documentation (HTML regenerated from Markdown by `tools/readme_html.py`) |
| `img/logo-512.png` | logo referenced by the README/HTML |
| `screenshots/` | main window (two-column), settings window, menu-bar item |
| `RELEASENOTES.md` | this file |

SHA-256: f758cfe062f86a4ddaec26ef01e67e51ebc3f0ce201ca14dd32242e648bc04b0