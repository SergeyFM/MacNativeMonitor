# Mac Native Monitor v0.11.0

**Memory pressure with Normal/Warning/Critical state, compressed + swap-used
rows; a segmented disk-space indicator showing what fills the APFS container;
click-to-open status item with a right-click menu; total system power draw as
the Power headline plus a Total graph series.**

Native macOS system monitor for Apple Silicon — pure AppKit + private Apple
frameworks, no sudo, no Xcode. Built with `swiftc` + Command Line Tools.

![Main window](screenshots/main-window.png)

## What's new in v0.11.0

### Memory: pressure, compressed and swap
- The Memory card now carries a **pressure bar**: its fill is the
  available-memory fraction (`kern.memorystatus_level`), its color follows
  the Activity Monitor state signal (`kern.memorystatus_vm_pressure_level`:
  1 = Normal green, 2 = Warning yellow, 4 = Critical red) with the state
  word next to it.
- **Compressed** memory stays a first-class detail readout; a new **Swap
  used x / y GB** row appears whenever the machine has a swapfile
  (`vm.swapusage`), hidden when there is none.
- `--selftest` exposes `pressureLevel`, `statusLevel`, `compressedGB`,
  `swapUsedGB`, `swapTotalGB`.

### Disks: what actually fills the disk
- Not another graph — a **segmented horizontal indicator** of the boot APFS
  container: Data / System / VM / Preboot / Recovery / Update, each segment
  in its own color, with a size legend underneath (two-line wrapped so every
  chip stays readable).
- The boot container is matched **by capacity** (`CapacityCeiling` equals
  the `statfs` total exactly), so no device-path join is needed; segments
  come from sudoless `diskutil apfs list -plist`, cached 60 s on a utility
  queue (the user's small volumes — Keka/MacPacker/oMLX — come and go).
  Unmounted volumes (Recovery) still count: segment sums match container
  used. Small mounted volumes render as their own single-color bars.
- Graceful degradation: no `diskutil` → single used-block bar, no legend.

### Status item: click to open
- **Left click** on the menu-bar readout opens — or re-focuses — the main
  window (`makeKeyAndOrderFront` + app activate). No Show/Hide menu item
  anywhere.
- **Right click** pops a small menu: Settings… (⌘,) / About / Quit (⌘Q).
  Quit keeps a nil target and travels the responder chain.

### Total system power
- The Power card headline now leads with the **whole-machine draw** from SMC
  `PDTR`: "Total 30.7 W · Chip 10.6 W". The graph gains a teal **Total**
  series (history field `wallWatts`) next to the per-rail ones; detail rows
  keep the rail breakdown.

### Fixes
- **Close-and-reopen no longer crashes** — `NSWindow.isReleasedWhenClosed`
  defaults to true, so the red-button close deallocated the sole-owned
  window and the status-item reopen dereferenced freed memory (EXC_BAD_ACCESS
  in `statusItemClicked`, caught under lldb). Fixed with
  `isReleasedWhenClosed = false`; regression-tested: close → reopen → alive.
- Launch-time NSGenericException ("no common ancestor") from a widget row
  being width-pinned before being inserted into its stack — insertion now
  precedes the repin.
- Disk legend truncated on one line → word-wrapped two-line legend.

## Install

```bash
unzip MacNativeMonitor-v0.11.0.zip
open MacNativeMonitor.app
```

Requires macOS 13+ on Apple Silicon. Ad-hoc signed (no Developer ID); if
Gatekeeper complains, right-click ▸ Open once.

## Verified on

- Mac14,14 (M2 Ultra, 24 cores, 64 GB), macOS 26.7.1
- `--selftest` exits 0: pressureLevel 1 (Normal), statusLevel 29 %,
  compressed 0.93 GB, swap 9.09 / 9.66 GB; boot volume 994.7 GB with six
  APFS segments (Data 789.9, System 12.6, VM 9.7, Preboot 7.7, Recovery 1.3,
  Update 0.03 GB) summing to container used; `power.dcInW` 28.6 W,
  `chipW` 17.1 W, 417 Energy Model channels
- Light and dark rendering verified by screenshot + vision pass: pressure bar
  and state text, disk segments + six-chip legend, "Total … W · Chip … W"
  headline and the teal Total trace (`screenshots/main-window-dark.png`)
- Status item exercised live: left click opens/focuses the window (also
  after a close — no crash); right-click menu shows Settings… / About /
  Quit (`screenshots/status-menu.png`); each menu item verified — Settings
  opens the Settings window, About opens the about panel, Quit terminates
  cleanly (`applicationShouldTerminate → YES` in the unified log)

## Files

| File | Purpose |
|---|---|
| `MacNativeMonitor-v0.11.0.zip` | the app bundle (version 0.11.0, build 7) |
| `settings-example.json` | example exported configuration (schema 5: sensor keys, 11 widgets + status-bar flags + per-widget descriptions, appearance, window size) |
| `README.md` / `README.html` | user documentation (HTML regenerated from Markdown by `tools/readme_html.py`) |
| `img/logo-512.png` | logo referenced by the README/HTML |
| `screenshots/` | main window (light + dark), menu-bar item, right-click menu, settings window |
| `RELEASENOTES.md` | this file |

SHA-256 (zip): 9f51cb4c1c0da10c03ba8df38d2edd026c725e306a8e03e864452fcc2f109279
