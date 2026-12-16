# v0.17.0 — graphs that scroll like a chart recorder

**v0.17.0** — the graph-motion campaign (v0.16j → v0.16u) plus the status
line's final stability round: continuous sub-tick scrolling at every
timeframe, a monotonic absolute-position scroll that only ever moves left,
catch-up head easing with a bold last-value dot, bucket-averaged density on
long timeframes, the "now clearance" setting, and a constant-width
space-separated status line. Docs and screenshots refreshed to match.

![Main window](https://raw.githubusercontent.com/SergeyFM/MacNativeMonitor/main/screenshots/main-window.png)

## What's new in v0.17.0

### Graphs — motion spec
- **Continuous scroll**: a sub-tick phase extrapolates the head along its
  trend between samples; once full, the body slides left at exactly one
  sample per tick. Verified at every timeframe and refresh interval:
  frame-pair correlation shows leftward translation on every pair, none
  rightward, none static.
- **Monotonic by construction**: scroll = (samplePos + phase − (cap−1))·dx
  on an absolute sample position, low-passed (τ ≈ 0.12 s). A first-order
  filter of a monotonic signal is monotonic — the right-then-left jitter
  (a sawtooth target under the filter) is gone, and points carry the same
  absolute index so head, curve, dot and hover never disagree.
- **Catch-up, not teleport**: a sample that disagrees with the trend eases
  the newest segment from predicted to real over ~1.5 ticks, re-anchored
  each tick so chained corrections chain; a bold white-halo dot marks the
  true sample (Settings ▸ Last-value dots).
- **Density**: long timeframes bucket-average to ~2.5 pts/px (94 → 2.47
  measured on a 6 h ring); the exact newest sample is always the head.

### Settings (schema 11)
- **Now clearance (pt)** — 0…64, default 40: only the "now" head pulls in,
  the card border stays put.
- **Long-timeframe points** (on), **Smooth graphs** (on), **Last-value
  dots** (on) — all apply live.
- 12 timeframe presets, 15 s … 24 h, over a 180 000-sample ring.

### Status line
- Constant-width fields padded to each format's worst case (invisible
  spacer attachments): 466 px on 12/12 ticks while every value churns;
  R/W pairs space-separated, no slash.

## Verification
- `./build.sh` exit 0; `--selftest` exit 0.
- Frame-pair correlation + load-bump edge tracking: leftward-only motion.
- Settings rows verified on screen (toggle A/B: 4 vs 6 dot pixels).
- Screenshots re-shot on v0.17.0 (main window light + dark, menubar item,
  status menu, settings top + sensors); settings-example.json byte-identical
  to the live config.

---

# v0.16.0 — the status line becomes a real instrument

**v0.16.0** — eight rounds of menu-bar rework (v0.16 → v0.16h): the same data
contract as the cards, monochrome SF Symbols in a condensed tabular-numeral
font, per-symbol vertical centering, brief descriptions per indicator, and a
power readout that finally agrees with the POWER card.

![Menu-bar status item](https://raw.githubusercontent.com/SergeyFM/MacNativeMonitor/main/screenshots/menubar-item.png)

## What's new in v0.16.0

### Status line — same contract as the cards
- **Disks** leads with the boot volume's free space, then read/write rates;
  **Network** is a globe plus a simple `R/W` pair; **Memory Bandwidth** is a
  read/write pair instead of a summed total (the sum hid the direction).
- **Rolling-average smoothing** (Settings ▸ General ▸ Status smoothing,
  0–30 s, schema 7): every menu-bar value passes a ring of the last N
  samples, so single-sample spikes stop flickering the line.
- **Power = the POWER card headline** (v0.16h): SMC `PDTR` wall total first,
  chip rails as fallback. The status part used to lead with the IOReport
  chip aggregate, so the menu bar read ~62 W while the card read ~101 W on
  the same tick; both surfaces now agree (verified at idle: 20 W vs 19.7 W).

### Compact, stable, centered
- Constant-width right-aligned fields + one uniform gutter: the line no
  longer slides left/right when a value changes digit count.
- **Monochrome SF Symbols** — `bolt.fill`, `cpu`, `display`, `thermometer`,
  `fanblades`, `network`, `memorychip`, `gauge.with.needle`, `internaldrive`
  (the accepted small-size menu-bar set), template-tinted like the rest of
  the bar; emoji kept as per-widget fallback.
- **AvenirNextCondensed-Medium** — tabular digits (0/1/9 equal advance),
  ~25 % narrower than the monospaced system face. Line width 806 → 434 px.
- **Per-symbol vertical centering** (v0.16f/g): each symbol's alpha bounding
  box is measured at runtime and offset so its ink center lands on the
  digits' midline; the text rides the bar's middle via a per-run
  `baselineOffset`. The status-button cell pins the baseline, so these two
  attributes are the only levers — verified by dark-pixel band probes.
- **Dock-tile reopen** — clicking the Dock tile with the window closed
  brings the window back.

### Brief descriptions (schema 8)
- Every widget carries a one-line `brief` plus a long `desc`. The brief is
  the gray label on each Settings row and the hover tooltip in the main
  window; `desc` remains the fallback. The ⓘ button edits both in a rebuilt
  sheet with a real 3-line description box.

### Where the v0.15 notes went
The Memory Errors / System Errors release notes stay in the git history and
in the condensed "What's new in v0.15" block of README.md; this file tracks
the current release, as before.

## Compatibility
Apple Silicon Macs, macOS 13+. Built with Command Line Tools only
(`swiftc`, no Xcode project). Menu-bar mode: the app keeps running with the
window closed.

## Asset
`MacNativeMonitor-v0.16.0.zip` — SHA-256 published on the release page.