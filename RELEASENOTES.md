# v0.15.0 — Memory Errors & System Errors widgets, log-scan sampler

**v0.15.0** — two new indicators: *Memory Errors* (what the platform really
exposes about ECC and memory faults) and *System Errors* (unified-log
health), plus a `host_statistics64` count fix and built-in defaults that
mirror the maintainer's live configuration.

![Error cards](https://raw.githubusercontent.com/SergeyFM/MacNativeMonitor/main/screenshots/main-window-errors.png)
![Settings — 13 indicator rows](https://raw.githubusercontent.com/SergeyFM/MacNativeMonitor/main/screenshots/settings.png)

## What's new in v0.15.0

### Memory Errors widget — the ECC research
- Surfaces probed on M2 Ultra (mac14,14): **SMC** (no ECC keys among
  `ECC0/ECC1/EC0/EC1/MEME/…`), **IORegistry** (only the platform boot flag
  `l2-ecc-correctable-panic` — L2 cache, not DRAM), **IOReport** (the
  "AMC Stats" `DCS RAS`/`DCS CAS` channels delta at tens of thousands per
  second at idle: they are DRAM row/column *command* counters, not errors),
  `sysctl`, `nvram` and `system_profiler SPMemoryDataType` (type +
  manufacturer only). Verdict: **Apple Silicon exposes no ECC error
  counters**.
- The card therefore reports what exists instead of a fake zero. What other
  projects read is macOS's private **memory-error ledger**: `voltry-mac`
  queries `/private/var/db/mmaintenanced/memory_errors.db` (table
  `ecc_errors_v2`) through `sudo -u _mmaintenanced sqlite3`. The app
  adopts the same recipe — `sudo -n` + `sqlite3 -readonly -json`, falling
  back to the platform report when the db is unreachable — so on a clean
  machine it reads `macOS memory error log: 0 corrected · 0 uncorrected
  errors`, plus a memory-error counter from the unified log.
- On Intel Macs, whose `SPMemoryDataType` carries per-module ECC error
  tables, the sampler parses them and shows corrected / uncorrected counts.

### System Errors widget — unified-log health
- Error entries carry `messageType 16` (level "E"), faults `17` (level "F")
  — verified by a 24 h census (1.62 M E / 12.8 K F entries).
- A full 24 h scan times out, so `Sources/Modules/Errors.swift` scans
  **incrementally**: `log show` over 15 s slices, a synchronous first scan
  with a 15-minute pre-roll at launch, and a 60 s window that weights each
  slice by its overlap with the window (the pre-roll never lands wholly
  inside it).
- Rows: `Errors 60 s: N · Faults 60 s: M`, the newest message, and totals
  including the pre-roll.
- The little list button next to the card title opens the **error-list
  window**: a live table of the retained entries (30 000-entry ring; Time /
  Level / Process / Message) with a **source filter** — "All" plus every
  process seen in the ring, sorted by count. The filter selection survives
  the per-scan count changes (matched by process, not by title).
- **Timeframe filter** next to it — last 10 min / last hour / last 24 h /
  all — because a 10-minute cut on this machine is ~13 K of the ~28 K
  retained entries at idle noise levels.
- **Hover bubbles on every column header**: what Time is, what Level means
  (`E` = error, `messageType 16`; `F` = fault, `17` — a kernel-level
  failure), what Process is, and that Message expands on click. AppKit's
  `NSTableHeaderCell` has no tooltip property, so the header view swaps its
  own tooltip per hovered column.
- **Click a row to expand its message** over multiple lines (the ring keeps
  full text; only the table truncates), click again to collapse.
- **Globe button at the right of every row** opens that message as a Google
  search in the default browser — for "what does this error even mean"
  without leaving the table.

### host_statistics64 count fix
- The memory sampler passed the SDK struct stride (104 `integer_t`) as the
  `host_statistics64` buffer count; the kernel expects
  `HOST_VM_INFO64_COUNT` (62 on macOS 26) and logged an E-level warning
  **every tick** — "count is larger than expected … likely a bug in
  MacNativeMonitor". The System Errors widget was counting its own bug;
  the count is now 62 and the spam is gone.

### Defaults mirror the maintainer's configuration
- Built-in defaults (appearance, refresh interval, graph window, window
  size, widget order, status-bar flags) compile in from his `settings.json`
  and are re-synced at every release prep; `settings-example.json` in this
  archive is his live configuration, 13 indicators included.
- The two new widgets append to the widget catalog, so existing settings
  files pick them up automatically on next load.

## Compatibility
Apple Silicon Macs, macOS 13+. Built with Command Line Tools only
(`swiftc`, no Xcode project). Menu-bar mode: the app keeps running with the
window closed.

## Asset
`MacNativeMonitor-v0.15.0.zip` — SHA-256 published on the release page.