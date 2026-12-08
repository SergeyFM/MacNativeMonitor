# Mac Native Monitor v0.2.0

**Widget system, configurable settings, dark/light toggle, resizable window.**

Native macOS system monitor for Apple Silicon — pure AppKit + private Apple
frameworks, no sudo, no Xcode. Built with `swiftc` + Command Line Tools.

## What's new in v0.2.0

### Widgets
- Every metric group is now a self-contained **widget card**: system, CPU
  (total + per-core bars + graph), memory (pressure + graph), GPU,
  temperatures, fans, power rails, disks (capacity + I/O graph), network
  (rx/tx graphs), processes.
- Cards are rendered from a **registry** (`WidgetRegistry`) into the main
  window — the host contract is ready for future **window profiles**
  (named size/placement presets) without UI rework.
- Widget visibility/order is configurable in Settings.

### Settings — exportable & importable
- **Export… / Import…** moves the whole configuration as one JSON file
  (see `settings-example.json` in this folder).
- The file carries **sensor addresses and keys** — CPU/GPU temperature sensor
  name patterns, fan SMC key formats (`FNum`, `F%dAc`, `F%dMn`, `F%dMx`),
  fan value types — so a configuration tuned for one Mac model can be loaded
  on another and adjusted.
- Also included: widget list, refresh interval, appearance. Import is
  validated; bad files are rejected with an error, never crash. Reset to
  defaults restores the machine-detected baseline.
- Live file: `~/Library/Application Support/MacNativeMonitor/settings.json`.

### Appearance
- **Dark / Light / System** toggle in the window toolbar; the choice is saved
  to the settings file immediately and re-applied at launch.

### Resizable window
- Window resizes down to 380×480; widgets and graphs stretch/reflow to the
  window width with zero Auto Layout constraint conflicts (verified 380↔700 px).

## Install

```bash
unzip MacNativeMonitor-v0.2.0.zip
open MacNativeMonitor.app
```

Requires macOS 13+ on Apple Silicon. Ad-hoc signed (no Developer ID); if
Gatekeeper complains, right-click ▸ Open once.

## Verified on

- Mac14,14 (M2 Ultra, 24 cores, 64 GB), macOS 26.7.1
- Metrics cross-checked against `macmon` (ground truth) — see ../RESEARCH.md
- `--selftest` prints one JSON sample and exits 0

## Files

| File | Purpose |
|---|---|
| `MacNativeMonitor-v0.2.0.zip` | the app bundle |
| `settings-example.json` | example exported configuration (sensor keys + widgets + appearance) |
| `RELEASENOTES.md` | this file |
SHA-256: 9003ac4efb108b38ea46e33f2a5e143807e099e4104eef9be4c77128bdd9c21d
