# Roadmap to a stable 30 fps — Victory Royale on RX 9060 XT / R7 5700X3D / 32 GB

Status 2026-11-27. Baseline and switch sweep are done; the tuned configuration is the launcher's
default. This document is the plan from 19 fps to 30, with the numbers the overnight runs measured.

## Priority correction (2026-11-27, late)

The game must look as good as it can without ray tracing: shaders and textures of everything must
compile and render completely. Performance must not be bought with picture quality.

Order of work: **(1) shader/texture completeness and image correctness, (2) stability and memory,
(3) frame rate.** The 30 fps target is on the quality-preserving configuration.

Consequences:

- The six pipelines that still crash AMD's compiler are used: fix them, do not only skip them.
- The 311 dropped draws a frame are a quality bug first; census them by reason.
- The 186k descriptor-store records the patched stores miss (ghosting/flicker) are a priority.
- `FFX_SCALE` cuts and levels-on-demand are out. Series S+FSR vs Series X native 1080p is decided
  by the picture once the frame budget allows, not by fps alone.
- Quality-neutral optimizations (fewer indirect calls, cheaper translation of the same commands)
  remain in scope.

## 1. Where we are

Hardware: RX 9060 XT 16 GB, Ryzen 7 5700X3D (8 cores / 16 threads), 32 GB DDR4.
Title: GTA 6 Xbox dump, Series S profile + PC FSR 4.1.2 (720p → 1080p), 1080p output.

Tuned configuration (now `play-royale.ps1` defaults):

```
Series S + FSR 4.1.2
ports: DESCRIPTORS, CONSTANTS, GUARD, JOURNAL
CARD_BUFFERS_MIN_MB=1  UP_QUEUE=1  JOIN_BARRIERS=1
THIN_THREADS=8  LAND/UNDER/VIEW_THREADS=4  BAD_RETRY=0
```

Measured (world, matched scenes):

| scene | fps | p50 | p95 | submit | card busy | commit | system RAM |
|---|---|---|---|---|---|---|---|
| 5–7k draws | 20.1 | 48.5 ms | ~65 ms | 40 ms | ~66% | 23.6 GB | 31.4 GB |
| 7.4k draws (10-min) | 19.0 | 48.4 ms | 65.6 ms | 40.5 ms | 69% | 25.3 GB | 32.3 GB |
| 9–11k draws | 15.3 | 64.8 ms | ~73 ms | 39 ms | ~65% | 24 GB | 31.3 GB |

The target is 33.3 ms (the title's own 30 fps interval) with p95 ≤ ~40 ms so it feels stable.

## 2. The frame budget today

The frame is a chain, not a sum. The three long poles:

| stage | now | target | notes |
|---|---|---|---|
| List translation (8 threads) | ≈300–375 ms CPU/frame → 38–47 ms wall | ≤28 ms | 66k calls at 5.6 µs each; 8 beats 10 threads (SMT) |
| Submitting thread | 40.5 ms | ≤25 ms | refresh 10.0, lists' other steps 11.8, write watch 6.9, snapshots 3.6, card copies 2.7, title bytes 2.5, send 1.4 |
| Card | ≈33 ms (69% busy) | ≤31 ms | not the limit now; becomes one at 30 fps |
| Title/other | ≈8 ms | ≈8 ms | |

The card stands idle 14–16 ms a frame while the submitting thread works. If submit drops below the
card's time, the card sets the frame; overlap and card time then decide 30 fps.

Rejected on measurement (do not repeat without a new reason):

- `LEVELS_ON_DEMAND=1`: commit +3.4 GB, VRAM +3.4 GB (past the 80% budget), 12.9 fps.
- `PORT_CBV=1`: 3.5 fps, 253 ms stalls (not recompiles; cause unknown).
- `ASK_EARLY=5` as implemented: duplicates the ask; submit's 6.9 ms did not move.
- `THIN_THREADS=10`: worse than 8.
- `FFX_SCALE=0.5`: neutral while CPU-bound (retest once submit < 33 ms).
- Raising title priorities: neutral.

## 3. Workstreams

Each task has an expected gain, a risk, and a way to verify. Every change goes behind a switch and
is A/B'd with the harness at matched draw buckets; only then does it become a default.

### A. Translation throughput (largest single lever, 38–47 ms wall → ≤28)

- **A1. Op census (small, low risk).** Add counters to `translate()` in
  `crates/victory-gpu/src/list/thin.rs`: calls and time per op code, behind
  `VICTORY_OP_CENSUS=1`, printed on the frame line. No sampler; no title watchdog risk.
  Exit: the top 10 ops by CPU time are known.
- **A2. No-op elision (medium, medium risk).** Skip state calls that repeat the previous value
  (pipeline, root signature, descriptor heaps, viewports, scissors, vertex/index buffers) when the
  calls are consecutive. Gain depends on A1; estimate 15–30% of calls → 6–12 ms wall.
  Verify: identical picture in a captured frame, p50 down at matched draws.
- **A3. Split one submission's preparation over two threads (medium-high, the fork author's own
  next step).** The preparation chain (refresh, descriptors, heap pass) is on one thread; split the
  independent halves. Target: submit −5–8 ms.
- **A4. Reuse translations for unchanged streams (high risk, high reward).** If a list's recorded
  stream is byte-identical to its previous one, skip translation. World lists change most frames,
  but UI/static passes repeat. Needs an exact stream hash and lifetime rules for host commands.
  Only after A1–A3.

### B. Submitting thread (40.5 → ≤25 ms)

- **B1. Refresh flushes (10.0 ms; 5,280 of 6,521 entries known to copy nothing).** Split the flush
  so an all-empty batch skips the kernel round-trip, and batch the non-empty ranges. Target −4–5 ms.
- **B2. Write watch (6.9 ms).** The ask runs on the submit thread for the submission's ranges.
  `ASK_EARLY` pre-asked only ≥2 MiB pieces from its own thread and duplicated work. Redesign: ask
  the ranges known at planning on the aside thread, once, and have the submit thread only collect.
  Target −4 ms.
- **B3. Snapshots (3.6 ms).** CardBuffers1 already moved ≥1 MiB compares to the card. Try 512 KiB
  threshold and measure card cost; target −1.5 ms.
- **B4. Lists' other steps (11.8 ms).** Instrument the sub-steps (descriptor records, heap pass,
  sending, planning) and cut the top one; target −3–4 ms.

### C. Card and overlap (≈33 ms → ≤31, and hide submit behind it)

- **C1. Overlap.** If submit ≤28, the card becomes the frame. Submit earlier (the line already
  prepares ahead), split submissions, and keep uploads on the copy queue. Target: card idle
  < 8 ms while the submit thread works.
- **C2. FSR/card quality.** Retest `FFX_SCALE=0.5` and FSR presets once CPU-bound is gone; the card
  needs ≤31 ms at 30 fps. Measure the upscaler's own GPU time first.
- **C3. Draw count.** 5–11k draws; no cheap cut is known. This is where the fork's renderer ports
  (fewer watched copies, fewer passes) eventually matter.

### D. Memory and stability (32 GB is the hard limit)

- **D1. Window copies held by lists/heap: ~2.9 GB.** Add `VICTORY_WINDOW_SWEEP=<frames>`: let go of
  copies no list/heap pass used for N frames. Target commit −2 GB. Risk: re-copies; A/B the frame
  time and the picture.
- **D2. Host textures 5.5 GB.** Levels-on-demand regressed; instead try a budgeted eviction of host
  copies not used recently (`VICTORY_TEXTURE_KEEP_MB`). Higher risk; only after D1.
- **D3. Host-list/driver memory (1,875 lists in a short run).** Expose a pool cap
  (`VICTORY_LIST_POOL_MOST`) and port the 7900's prelude pool (pool of allocator+list pairs; 2,080
  made → 369 per run there). Target: fewer driver allocations, less command memory.
- **D4. Long-run check.** 30–60 minute run: commit flat, no title crash, p95 holds. The 10-minute
  run held 25.3 GB with no error; the profiling run crashed the title at 95% memory load, so the
  ceiling is real.

### E. Shaders and dropped draws (311 a frame)

- **E1. Six compiler-crash pipelines.** Reproducible by index:
  `victory warm --these <n>`. Dump their DXIL (`VICTORY_EMIT_DUMP`), find the construct AMD's
  compiler rejects, and add a translation workaround (the fork already carries getDimensions fixes).
- **E2. Census the 311 dropped draws by reason.** Separate "pipeline not ready" from "refused
  shader" from RT/merged containers. The 5 RT passes and 198 merged containers are unused; the
  rest may hide a makeable pipeline.
- **E3. Ray tracing stays off.** Not on the 30 fps path.

### F. Loading and test hygiene

- Cold-cache world load is 1–3 min because 32 GB of RAM is in use; warm-cache ~60 s. Keep the
  harness's world detection; do not count loading in comparisons.
- Screening: 2-minute worlds, matched draw buckets; confirmation: 10 minutes; keep `results.csv`.

## 4. Phases and exit criteria

| phase | work | exit criterion |
|---|---|---|
| 0 (done) | harness, switch sweep, shader blacklist fix, tuned defaults | 12.7 → 19–20 fps; submit 66.5 → 40.5 ms; 10-min stable |
| 1a (now, quality) | Fix the six compiler-crash pipelines; census the 311 dropped draws by reason; patch the missing descriptor stores; review captured frames | no used shader missing; no ghosting/flicker in captures; dropped draws only from unused RT/containers |
| 1b (perf) | A1 op census (done; indirect draws ≈140 ms/frame); indirect batching; B1 refresh skip; B2 write-watch redesign; B3 snapshot threshold | p50 ≤ 42 ms at 7k draws (≈22 fps); submit ≤ 34 ms |
| 2 | A2 no-op elision; A3 split preparation; B4 list sub-steps | p50 ≤ 36 ms at 5–7k (≈25–27 fps); submit ≤ 28 ms |
| 3 | C1 overlap; C2 card tuning; D1 window sweep; D4 30-min run | **30 fps at 5–7k for 30 min, p95 ≤ 40 ms**; commit ≤ 23 GB |
| 4 (stretch) | A4 stream reuse; renderer ports to cut passes; E1/E2 | 30 fps at 9–11k draws |

Realistic order of outcomes: phase 1–2 should reach ~25 fps at 5–7k; phase 3 makes 30 fps there
with stable p95; 9–11k draws at 30 fps needs phase 4 renderer work and is not guaranteed on this
CPU.

## 5. First three tasks, precisely

1. **Op census** in `translate()` (`list/thin.rs`): per-op count and total µs per frame, switch
   `VICTORY_OP_CENSUS=1`, printed with the existing frame line. Run 2 minutes at 5–7k draws.
2. **Refresh flush split**: count flushes whose ranges are all known-empty (the log already counts
   them), skip the kernel round-trip for those, keep the non-empty path unchanged.
   Switch `VICTORY_REFRESH_SKIP_EMPTY=0` to fall back. A/B at matched draws.
3. **Write-watch redesign**: compute the submission's refresh ranges at planning, hand them to the
   existing aside thread once, and have the submit thread collect the results after its other
   steps. Do not add a second asker; `ASK_EARLY` showed duplication does not help. Switch
   `VICTORY_ASK_ASIDE=0` to fall back.

## 6. Measurement protocol (keep it honest)

- Build diag into the fork's `target` (the environment variable `CARGO_TARGET_DIR` points elsewhere;
  set it explicitly to `victory-royale\target`).
- Screening runs: `night-royale.ps1 -Name <name> -Minutes 2 -NoCapture [-More ...]`.
- Compare at matched draws (5–7k, 7–9k, 9–11k) using medians, not averages; ignore differences
  under ~1 ms.
- Confirm any winner with a 10-minute run and a captured frame for visual regressions.
- Never `cargo fmt` crate-wide; tests like CI; every behavior change behind a switch.
