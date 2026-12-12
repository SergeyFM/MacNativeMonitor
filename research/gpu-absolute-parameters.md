# GPU absolute parameters — research (2026-01-12, M2 Ultra / macOS 26.7.1)

Question: can the GPU indicator show absolute parameters (frequencies etc.), not only percentages?
Method: IOReport channel census (9903 channels), GPU Stats/GFX/PMP-AGX/SoC-Stats delta+absolute
sampling, AGXAccelerator PerformanceStatistics dump, sustained Metal compute load (mnm-metalburn).
Probes: /tmp/mnm-gpu-research{,2,3,4}.swift, outputs /tmp/mnm-gpu-research.out, /tmp/mnm-gpu-load*.out, /tmp/mnm-gpu-abs.out.

## 1. Already in the app (v0.12)
- **GPU MHz** — GPUPH perf-state residency × voltage-states9 table (Frequency.swift). Shown in the
  GPU value row AND as the purple series of the CPU-card frequency chart (freqGMHz history exists).
- GPU mem in-use/allocated GB, GPU W (Energy Model rail), GPU °C (TEMPS), Device Utilization %.

## 2. Zero-cost: same AGXAccelerator "PerformanceStatistics" dict (MRGPUBytes already reads it)
- **Renderer Utilization %**, **Tiler Utilization %** — per-engine busy. Under sustained compute
  load all three (Device/Renderer/Tiler) read 100% — they behave like "engine had work this
  interval", so they diverge only under mixed/light load. Worth a row/tooltip, not a rewrite.
- **TiledSceneBytes** (590 KB idle → 885 KB under load), **SplitSceneCount** (0),
  **Allocated PB Size** (32.6→36.4 MB parameter buffer), **In use system memory (driver)** (0).

## 3. IOReport "GPU Stats" group (235 channels; NEW subscription needed)
- **GPUPH / AFRSTATE / BSTGPUPH** — residency per P-state of THREE domains (main GPU, AFR,
  boost controller). Idle/medium load → P5; sustained compute → **P8** (100% of window).
  P-state index is itself an absolute ("P8 · 1338 MHz").
- **PWRCTRL / AFRCTRL** — power-controller state: PERF idle, **PRFBOOST** under load; also
  throttle states (PPMLIMIT, CLTMLIMI, DEADLINE…) — "why is the GPU at this frequency".
- **PMU_RC** — per-cluster throttle + electromigration reason codes (GPU0-7_TH/EMT, AFR0/1, FAB)
  — ALL ZERO on this Mac Studio (no throttling); interesting on hot laptops.
- **UT Engagement** (centi-% histogram per perf state) + **GPU UT AggD Stats**
  (Min/Max/Sum/Count per state) — core-engagement data; fired once at P6 during testing.
  Potential "N of 76 cores engaged" — VERIFY under sustained graphics load before promising.
- **Context Switch Latencies** — TA/3D/CL histograms, buckets <100µs…≥40ms, cumulative events
  (CL bucket0 = 29.4M — compute switches almost always <100µs); 1-s deltas work too.
- **vChannel Selection/Usage** — GTP/FRG/CDM engine scheduling events + per-queue usage
  (which Metal client is using the GPU; Channel 0 vs 1).
- **GPUDVDH** (DVD-request % buckets; pinned 100% here), **GPU_PPM** (power target = 100% of
  max GPU power), Spill Buffer Usage (KiB histogram), Active/Idle Time Histograms,
  GPU Off Abort Counter, GPU Discrete Power Zone.
- **Temperature** — 124 channels (Tg8a/Tg10a/Tg11a/Tg12a/Tg26a/Tg27a/Tg28a/Tg40a…
  Latest/Sum/Min/Max) — GPU thermal sensors (app already shows gpuMax from another source).

## 4. PMP/AGX subgroup (same IOReport machinery as Bandwidth.swift)
- **Mem Latency** — GPU memory access latency histogram, 64-cycle buckets (64…4096).
  Live nonzero at idle (e.g. 192Cyc=12, 256Cyc=63, 320Cyc=10 per second) → weighted mean
  ≈ 230-260 cyc; an absolute "GPU memory latency" number.
- **#Mem Trans** — transaction-size histogram (16…1024 B buckets; 16=226, 32=9, 48=10 /s at
  idle) → mean transaction size.

## 5. Low value / deep end
- SoC Stats MGPU tickers (DIE_0/1_MGPU0-3 × ADCLK/DITHR/EXT_TRG0-2, 24Mticks): ACT=0 in EVERY
  run — event-specific triggers, not occupancy. Skip.
- Metal raw counters (ioreg: GPURawCounterBundleName=AGXGPURawCounterBundle,
  MetalStatisticsName=AGXMetalStatisticsExternalG14D) — per-core counters via Metal API;
  most detail, heaviest plumbing. Only if UT Engagement disappoints.
- GFX group: IOP "Running" ≈ 100% always — no information.

## 6. Implementation tiers (if greenlit)
1. **Tier 1 (minutes)** — extend MRGPUBytes/GpuSample with Renderer/Tiler %, TiledSceneBytes,
   PB Size → GPU card row or tooltip. Same dict, no new subscription.
2. **Tier 2 (~1 h)** — subscribe "GPU Stats": state row "P8 · PRFBOOST · 1338 MHz", optionally
   UT-Engagement core count + CL context-switch stats. Mirrors Power.swift subscription pattern.
3. **Tier 3 (cheap once Tier 2 exists)** — PMP/AGX: weighted-mean memory latency (cyc) and
   mean transaction size (B) as absolute values.
4. UI note: GPU-MHz time series already sampled+plotted (purple, CPU card) — moving/duplicating
   it onto the GPU card is pure UI work.