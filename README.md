# Mac Native Monitor

<img src="img/logo-512.png" alt="Mac Native Monitor" width="128">

A native macOS system monitor for Apple Silicon Macs. It shows what your machine
is actually doing — CPU, GPU, memory, temperatures, fans, per-rail power draw,
disk and network traffic — in one resizable window and an optional menu-bar
readout. **No sudo, no kernel extensions, no Electron, no Xcode project** —
just pure AppKit and the same private Apple frameworks the big third-party
monitors use, compiled with a single `swiftc` command.

![Main window](screenshots/main-window.png)

![Menu-bar status item](screenshots/menubar-item.png)

![Status-item right-click menu](screenshots/status-menu.png)

## What it is for

Activity Monitor tells you *which app* is busy. Mac Native Monitor tells you
*what the hardware is doing*: how hard the CPU and GPU work, how much power the
chip is pulling right now (per rail: CPU / GPU / DRAM / ANE), how hot things
run, whether the fans are keeping up, and how much network and disk traffic
flows — sampled every second, drawn as live graphs, and exportable as a single
settings file. Everything works without sudo because every metric comes from a
sudoless API (see [RESEARCH.md](RESEARCH.md) for the exact recipe of each one).

## Features (v0.16.0)

| Section | Data | Source API (sudoless) |
|---|---|---|
| System | chip, model, macOS, cores, RAM, uptime, **thermal pressure state** | `sysctl`, `ProcessInfo` |
| CPU | total + per-core utilization %, **P/E cluster grouping**, live graph, per-core bars **with % digits**, **per-cluster + GPU frequency chart (MHz)** | `host_statistics64` / `host_processor_info`, IOReport Core Perf States × `voltage-states*` DVFS tables |
| Memory | used/wired/compressed/purgeable in **GiB**, **pressure bar with Normal/Warning/Critical state**, compressed + swap-used rows, live graph | `host_statistics64`, `sysctl vm.*`, `kern.memorystatus_*` |
| GPU | **GPU MHz readout with utilization %**, frequency graph in **absolute MHz**, memory in use/allocated (GiB), two live graphs | IOKit `AGXAccelerator` → `PerformanceStatistics`, IOReport GPU Perf States |
| Temperatures | CPU/GPU sensor names + °C, **SSD (NAND) temperature**, CPU/GPU series on one graph | IOHID temperature sensors (0xff00/5) |
| Fans | every fan's RPM on **one multi-color graph** + min/max limits | AppleSMC (`F<i>Ac` keys) |
| Power | **total system draw as the headline (SMC `PDTR`)** + chip/CPU/GPU/DRAM/DCS/ANE/GPU-SRAM watts, multi-rail graph with a teal Total series | IOReport "Energy Model" deltas, AppleSMC (`PDTR`) |
| Memory Bandwidth | read/write GB/s across all memory channels, live graph | IOReport AMC counters |
| Disks | **one labeled row per volume (name · used/total · % + capacity bar)** — the boot APFS container's bar splits into its contents (Data/System/VM/Preboot/Recovery/Update), read/write rates overlaid on one graph | `diskutil apfs list -plist` (sudoless), `statfs`, IOBlockStorageDriver statistics |
| Network | rx/tx rates overlaid on one graph + 64-bit totals | `sysctl net.route` / IFMIB counters |
| Processes | count, top CPU (**10 s average**, list refreshes every 5 s), top memory | `libproc` |
| Memory Errors | **macOS memory-error ledger** (`memory_errors.db`: correctable/uncorrected counts) + unified-log memory-error entries | `sudo sqlite3 /private/var/db/mmaintenanced/memory_errors.db`, `system_profiler SPMemoryDataType` |
| System Errors | unified-log **E/F counts** (60 s window + totals), newest message, and a **filterable error-list window** (source + timeframe filters, hover-tipped columns, expandable rows, per-row web search) | `log show` in incremental slices |

What's new in v0.16:

- **Status line rebuilt end to end** — the menu-bar readout is now the same
  data contract as the cards:
  - *Disks* leads with the boot volume's free space, then read/write rates;
    *Network* is a globe plus a simple `R W` pair; *Memory Bandwidth* is a
    read/write pair instead of a summed total (the sum hid the direction).
    Pairs are space-separated since v0.16i — no slash.
  - Every value passes a rolling-average ring (Settings ▸ General ▸ Status
    smoothing, 0–30 s, schema 7), so single-sample spikes stop flickering
    the menu bar.
  - *Power* shows the same headline as the POWER card — SMC `PDTR` wall
    total, chip rails as fallback — so the two surfaces agree on every
    tick (they used to show different numbers: chip vs wall).
- **Brief description per indicator** (schema 8) — each of the 13 widgets
  carries a one-line `brief` plus a long `desc`; the brief is the gray label
  on every Settings row and the hover tooltip in the main window. The ⓘ
  button edits both in a rebuilt sheet (3-line description box).
- **Monochrome SF Symbols + a condensed tabular-numeral font** — the emoji
  set was replaced by the generally accepted menu-bar icon set (`bolt.fill`,
  `cpu`, `display`, `thermometer`, `fanblades`, `network`, `memorychip`,
  `gauge.with.needle`, `internaldrive`), template-tinted like the rest of
  the menu bar, in AvenirNextCondensed-Medium (tabular digits, ~25 %
  narrower than the monospaced system face). The line fell 806 → 434 px;
  fields stay constant-width — v0.16i pads each field with an invisible
  spacer attachment up to its format's worst-case width, so the line holds
  one pixel width while every value churns — and icons sit flush against
  their values.
- **Vertical centering, measured per symbol** — each SF Symbol's ink box is
  measured at runtime and offset so the symbol's center lands on the
  digits' midline; the text is lifted with a per-run `baselineOffset`.
- **Dock-tile reopen** — clicking the Dock tile with the window closed
  brings the window back (it used to activate windowless).

What's new in v0.15 (condensed — full notes in
[RELEASENOTES.md](RELEASENOTES.md) history):

- **Memory Errors & System Errors widgets** — the macOS memory-error ledger
  (`memory_errors.db`: correctable/uncorrected) plus an incremental
  unified-log scanner (E/F counts, 60 s overlap-weighted window) with a
  filterable error-list window (source + timeframe filters, hover-tipped
  columns, expandable rows, per-row web search).
- **`host_statistics64` count fix** — the kernel was warned every tick about
  the SDK struct stride; the System Errors widget was counting its own bug.
- **Built-in defaults mirror the maintainer's live configuration**,
  re-synced at every release.

![Settings window](screenshots/settings.png)

![Settings — sensor model & DVFS keys](screenshots/settings-sensors.png)

![Memory Errors & System Errors cards](screenshots/main-window-errors.png)

![Error-list window: timeframe filter set to "Last 10 min", expanded row, per-row web-search buttons](screenshots/errors-list.png)

## Build & run

Requires only the Command Line Tools (`xcode-select --install`), macOS 13+
on Apple Silicon.

```bash
./build.sh                 # → build/MacNativeMonitor.app (ad-hoc signed)
open build/MacNativeMonitor.app
```

Headless verification (prints one JSON sample, exit 0 = OK):

```bash
./build/MacNativeMonitor.app/Contents/MacOS/MacNativeMonitor --selftest
```

The app has no icon-less daemon: it runs as a regular windowed app plus a
menu-bar status item — a left click on the item opens or re-focuses the
window, a right click shows a small Settings… / About / Quit menu. Every
indicator enabled under Settings ▸ Widgets contributes one fixed-width
icon+value part to that item; rate parts read as space-separated `R W`
pairs (v0.16); a rolling-average window (Settings ▸ General ▸ Status
smoothing) smooths every value so single-sample spikes stop flickering the
menu bar. The power part is
the POWER card's headline (SMC `PDTR` wall total), so menu bar and card never
disagree. Since v0.16e the parts are monochrome **SF Symbols** (`bolt.fill`,
`cpu`, `display`, `thermometer`, `fanblades`, `network`, `memorychip`,
`gauge.with.needle`, `internaldrive` — the generally accepted small-size icon
set) in a condensed tabular-numeral font; each symbol's ink box is measured
and offset so it centers on the digits' midline, the icon sits flush against
its value, widgets join with a uniform gutter, and the text rides the bar's
vertical middle — compact, evenly spaced, and never sliding when a value
changes digit count.
Configuration lives in
`~/Library/Application Support/MacNativeMonitor/settings.json` and can be
exported/imported as a single JSON file (Settings ▸ Export…/Import…). The file
carries sensor addresses and keys — temperature sensor-name patterns, fan SMC
key formats, the GPU utilization key — so a configuration tuned for one Mac
model can be shipped to another.

## Technical details

- **Language** — Swift (compiled directly with `swiftc` from the Command Line
  Tools; no Xcode project, no SPM, no third-party packages).
- **UI** — pure AppKit: `NSWindow` + custom widget cards, hand-drawn
  `NSView`-subclassed charts (`GraphView`) with grid, axes and legends;
  `NSToolbar` with icon-only items; `NSStatusItem` for the menu bar.
- **Sensor access** — a hand-written C shim (`Sources/include/shim.h`)
  declares the *private* Apple interfaces and is exposed to Swift through a
  `module.modulemap` (`import Shim`):
  - **IOReport** — "Energy Model" power rails (417 delta channels on M2
    Ultra), "Core Perf States" DVFS residency (cluster + GPU clocks), and
    the AMC memory-bandwidth counters;
  - **IOKit** — `AGXAccelerator` `PerformanceStatistics` (GPU memory +
    utilization), `IOBlockStorageDriver` disk I/O statistics;
  - **AppleSMC** (`IOConnectCallStructMethod`) — fan RPM/min/max and
    wall/adapter input power (`PDTR`), through one shared reader;
  - **IOHIDEventSystem** — temperature sensors (usage page 0xff00/5);
  - **sysctl / libproc / host_statistics64** — CPU ticks, RAM breakdown,
    network IFMIB counters, process table.
- **Architecture** — one file per sampler (`Sources/Modules/*.swift`)
  returning plain value structs; `Sampler.swift` orchestrates ticks on a
  background queue and owns the rolling time-based history (buffer sized to
  the configured graph timeframe, hard memory cap); `Sources/UI/` is pure
  AppKit; widgets are built from a registry so they can be shown/hidden/
  reordered from Settings. Two-sample deltas compute watts/rates; the first
  tick only primes baselines.
- **Settings** — one versioned JSON document (`schemaVersion`), tolerant
  decode (unknown/missing keys fall back to defaults), validated export/import.
- **Errors** — `Sources/Modules/Errors.swift`: an incremental unified-log
  scanner (`log show` slices, overlap-weighted 60 s window, synchronous
  first scan) plus a `system_profiler` ECC-report parser; both degrade to an
  honest "not exposed" line where the platform carries no counters.
- **Verification** — `--selftest` prints one pretty-printed JSON sample of
  every sensor and exits 0; metrics were cross-checked against
  [macmon](https://github.com/vladkens/macmon) (see [RESEARCH.md](RESEARCH.md)).

## Roadmap

- [x] v0.1 — CPU/RAM/GPU-mem/temps/fans/power-rails/disks/net/processes, menu-bar readout, `--selftest`
- [x] v0.2 — widget system (registry-driven cards), settings JSON export/import, dark/light/system appearance, resizable window
- [x] v0.3 — graphs for every metric with axes/grid/legend, multi-series overlays (fans, net, disks, power rails), GPU utilization graph, persisted window size, per-widget menu-bar indicators, icon-only toolbar
- [x] v0.4 — two-column layout at wide widths, graph timeframe dropdown, smooth 30 Hz graph scrolling, 10 s-average process list (5 s refresh), Save-only persistence with unsaved-changes prompt, immediate-effect controls, generated app icon
- [x] v0.5 — Grafana-style hover crosshair with value chips, wall power (SMC `PDTR`) + SSD temperature + thermal-pressure state + memory-bandwidth indicators, full-fan status-bar readout with fixed-width fields, graphs 50 % taller, per-core digits, settings padding + tolerant decoding (schema 4)
- [x] v0.8 — Settings drag-reorder for widgets (applies live, Save to keep), crosshair synchronized across all graphs, 3 h / 6 h timeframes with retained history + decimation, toolbar controls persist immediately
- [x] v0.9 — status line: icons flush against values, CPU icon, Power indicator
- [x] v0.10 — editable indicator descriptions: ⓘ editor per widget row in Settings, persisted per widget (schema 5), shown as hover tooltips in the main window
- [x] v0.11 — memory pressure/compressed/swap rows, segmented disk-space indicator with legend, click-to-open status item with right-click menu, total system power draw + Total graph series
- [x] v0.12 — CPU P/E cluster grouping, per-cluster + GPU frequency chart (IOReport Core Perf States × `voltage-states*` DVFS tables), GPU MHz readout, DVFS keys in Settings (schema 6)
- [x] v0.13 — labeled per-volume disk rows, chart captions, GPU frequency-% series, adaptive graph heights (fill-the-window with caps + scroll fallback), GiB RAM, two-column stretch fix
- [x] v0.14 — GPU MHz-only graph (axis pinned to the DVFS max, % in the value row), compact unified toolbar + version in the window title, self-contained README.html, single clean release archive (app, README.html, RELEASENOTES.md, settings-example.json, SOURCE.md)
- [x] v0.15 — Memory Errors & System Errors widgets (memory_errors.db ledger + ECC surfaces probed; incremental unified-log scan with overlap-weighted 60 s window + error-list window: source & timeframe filters, hover-tipped columns, expandable rows, per-row web search), `host_statistics64` count fix, built-in defaults mirror the maintainer's live settings
- [x] v0.16 — status line: Disks indicator = boot-volume free space + read/write rates, Network = globe icon with a simple `R/W` pair, Memory Bandwidth = read/write pair instead of a summed total; rolling-average smoothing for every menu-bar value with a Settings ▸ General window popup (schema 7)
- [x] v0.16c — status-line polish: even inter-widget gutters, constant-width right-aligned fields (the line no longer slides when a value changes digit count), 🧠 Memory + 💨 Bandwidth icons, smaller menu-bar font
- [x] v0.16d — brief description per indicator (gray label on the Settings row, hover tooltip in the main window; ⓘ edits brief + long description, schema 8); compact status line (2-space gutter, 4-char integer-mantissa fields, ~15 % narrower); 💭 replaces the Memory brain icon
- [x] v0.16e — status line on monochrome SF Symbols with a condensed tabular-numeral font (line 434 px, icon flush against values); Dock-tile reopen brings the window back; ⓘ sheet rebuilt (3-line description box + brief field)
- [x] v0.16f/g — status-line vertical centering: per-run `baselineOffset` lifts the text to the bar's middle; every SF Symbol's ink box is measured at runtime and offset so the symbol's center lands on the digits' midline (the drive glyph used to ride low)
- [x] v0.16h — status-bar power shows the POWER card headline (SMC `PDTR` wall total, chip rails as fallback) — the two surfaces agree on every tick
- [x] v0.16i — status line never slides: every field pads to its worst-case width with an invisible spacer attachment (space- and digit-widths differ in the condensed face, so char-count padding moved widgets); R/W pairs lose the slash for a plain space
- [x] v0.16j — graphs: smooth head at every timeframe (unclamped body scroll — a late tick no longer freezes the line; newest segment extrapolated along its trend to "now" and corrected on arrival), plot stops 24 pt before the card border, toolbar timeframe stepper `[-] <value> [+]` with the preset title centered in a fixed-width slot (same list as the Settings dropdown)
- [x] v0.16k — toolbar control keeps the real dropdown between the −/+ buttons (`[-] <dropdown> [+]`, fixed-width slot); long timeframes bucket-average series points (~2.5 pts/px) so 15 m…6 h lines stay readable instead of turning into noise bands — Settings ▸ General "Average points" checkbox (on by default, schema 9); the exact newest sample always stays the drawn head
- [x] v0.16l — graph padding option (Settings ▸ General, pt), smooth-graphs on/off (off = classic stepped curve), 15 s / 12 h / 24 h timeframes (history ring raised to 180 000 samples so 24 h keeps real history), settings changes repaint graphs immediately
- [x] v0.16m — padding means the right-edge clearance only (gap between the last value and the card border, 0…64 pt, default 24) — v0.16l had added it to all four insets and shrank every graph; averaging hint drops the timeframe names
- [x] v0.16n — padding default 40 pt (24 read as "no effect"); scroll is now continuous across ticks (a late tick carried its overshoot into the new clock instead of snapping the line back); x-axis coordinates show the user's LOCAL wall-clock time ("19:21:46 … now", locale-aware; seconds shown up to 5 min windows)
- [x] v0.16o — x-axis back to relative time labels ("45s", "2m", "now"); the clearance setting renamed "Now clearance (pt)": the graph box border no longer moves — only the "now" head (tip, now line, newest sample, time ticks) pulls in, leaving the space inside the box
- [x] v0.16p — smooth scroll fixed for real: a measured tick-period EMA (seeded from the configured rate, never from a long startup gap) with a 90 % accept gate keeps the sub-tick phase continuous across late/early ticks; v0.16n's overshoot carry snapped the line back on the next on-time tick, and an EMA seeded with a 60 s first interval froze the phase completely
- [x] v0.16q — one continuous sample position s = (n−1) + phase drives scroll AND the tip: the fill-phase growth animation (which collapsed the newest point onto the previous one at every tick — the head jumped LEFT a full sample) is gone; the full-phase scroll is the phase itself, so the body only ever slides left (verified: tip monotonic right while filling, body shifts +2…+8 px left only, zero rightward jumps when full)
- [x] v0.16r — catch-up, not teleport: when a new sample disagrees with the trend, the head EASES from the predicted value to the real one over ~1.5 ticks (each tick re-anchors, so chained corrections stay smooth), and a bold white-halo dot marks the true newest sample the instant it lands; Settings → "Last-value dots" toggles the dot (on by default)
- [x] v0.16s — no more leftward jumps at full scroll: the tick gate uses the configured rate (the EMA self-locked at 1 s and stalled half of every second), the period EMA leans 60 % on the measured interval, and the displayed scroll is a first-order low-pass (τ ≈ 0.12 s) of phase × dx — stalls become decelerations, hops become accelerations (verified: every frame pair translates leftward +1…+8 px, none rightward)
- [x] v0.16t — kill the right-then-left jitter: the low-pass target was still a sawtooth (the windowed count resets at cap, so the target collapsed to 0 on every tick and the filter eased back right before the new ramp pushed left). The target is now the ABSOLUTE sample position (scroll = (samplePos + phase − (cap−1))·dx, monotonic forever), so a first-order filter of it can never move right; a load bump tracks purely leftward (326 → 275 px across frames)
- [x] v0.16u — fix the empty right half v0.16t introduced: absolute scroll needs absolute POINT indices too — window-relative 0…cap−1 indices left the whole curve sitting overflow·dx left of the head (flat pinned tail + empty right region). Points and the hover crosshair now carry the same offset (pointIndexOffset = samplePos − (cap−1) when full); data spans edge-to-edge again with the dots at "now", and the leftward scroll re-verifies (+4…+6 px per frame pair)
- [ ] next — battery, window profiles (named size/placement presets), per-process network, launch-at-login, signed + notarized releases, GPU absolute parameters (Renderer/Tiler utilization, P-state + throttle reasons, memory latency — researched in [research/gpu-absolute-parameters.md](research/gpu-absolute-parameters.md))

## Credits / prior art

Nothing here was invented from scratch — every sensor recipe was read in an
existing open-source monitor first, then ported (exact map in
[RESEARCH.md](RESEARCH.md)):

- [macmon](https://github.com/vladkens/macmon) (MIT) — IOReport Energy Model power rails, IFMIB 64-bit network counters, disk I/O statistics, CPU tick sampling, AGXAccelerator memory keys, chip/SoC detection
- [SwiftTempBar](https://github.com/sriecains/SwiftTempBar) (MIT) — SMC fan reader (`FNum`/`F<i>Ac`/`F<i>Mn`/`F<i>Max`, `fpe2` decoding), IOHID temperature sensor matching & name predicates
- [siligpu](https://github.com/hable/siligpu) — IOReport private header declarations used by the C shim
- [Stats](https://github.com/exelban/stats), [iStat Menus](https://bjango.com/mac/istatmenus/), [htop](https://htop.dev/), [nvtop](https://github.com/Syllo/nvtop) — metric lists & UX conventions

## Built with

- **Model:** Qwen4-35B-A3B-U-43GB (running locally via MLX on the target machine)
- **Harness:** [Hermes Agent](https://hermes-agent.nousresearch.com/docs) (Nous Research)
- **Machine:** Mac14,14 — Apple M2 Ultra, 24 cores, 64 GB, macOS 26.7

The whole app — samplers, C shim, UI, settings, build script, docs — was
designed and written by the model above through the Hermes Agent harness, with
each sensor recipe validated on real hardware against `macmon` output.

## License

MIT — see [LICENSE](LICENSE).
