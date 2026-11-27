# User setup: Ryzen 7 5700X3D + RX 9060 XT (RDNA 4)

The test PC this launcher (`scripts\play-royale.ps1`) was tuned on, and the
settings it runs with.

## Hardware

- CPU: AMD Ryzen 7 5700X3D, 8 cores (x86-64-v3: AVX2, FMA, BMI1/2)
- RAM: 32 GB
- GPU: AMD Radeon RX 9060 XT, 16 GB (RDNA 4)
- OS: Windows 11, one 1920x1080 monitor
- Build: `cargo build --profile diag -p victory --features diagnostics`

## Run

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\play-royale.ps1 -Exe <path to game_scarlett_master.exe>
# with the PC FSR 4.1.2 upscaler (Series S, 720p -> 1080p):
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\play-royale.ps1 -Exe <path> -FsrSeriesS -Watch
```

`-FsrSeriesS` needs `amd_fidelityfx_upscaler_dx12.dll` (AMD FidelityFX SDK
v2.4.0, `Kits\FidelityFX\signedbin`) in `victory.toml`'s `fidelityfx_dir`.

Everything else the script does: see its header comment (each flag is
documented there, with the measured numbers behind it).

## Settings this setup adds over the fork's `scripts\play.ps1`

- **Renderer port patches on by default** (`VICTORY_PORT_DESCRIPTORS`,
  `_CONSTANTS`, `_GUARD`, `_JOURNAL`; `-NoPorts` off, `-PortConstants` /
  `-PortsCbv` for the two translation-changing ones).
- **Eight list translators** (`VICTORY_THIN_THREADS=8`) and smaller
  landing/under/view pools (`VICTORY_LAND_THREADS`,
  `VICTORY_UNDER_THREADS`, `VICTORY_VIEW_THREADS` = 4 each).
- **1 MiB+ buffer snapshots compared on the card**
  (`VICTORY_CARD_BUFFERS_MIN_MB=1`), uploads on a copy queue
  (`VICTORY_UP_QUEUE=1`), barriers joined (`VICTORY_JOIN_BARRIERS=1`).
- Worker threads above normal priority (`VICTORY_OUR_PRIORITY=1`) and no
  address-space walk for the memory-map line (`VICTORY_MEMORY_MAP=0`).
- `VICTORY_DISPLAY_MODE=1920x1080` (this PC's monitor).
- The driver's breadcrumbs off (`VICTORY_D3D12_DRED=0`: diag-only,
  ~17 ms a frame here), and the six pipelines that crash AMD's compiler
  skipped each launch (`VICTORY_BAD_RETRY=0`, list in `warm-bad.txt`).

## Measured on this PC (diag build, Series S + FSR)

| Change | Before | After |
|---|---|---|
| 8 translators, card snapshots, copy-queue uploads, joined barriers (submit) | 66.5 ms | 40.5 ms |
| same, frames at 5-7k draws | 12.7 fps | 19-20 fps |
| renderer port patches, submit | 55 ms | 40.5 ms |
| `VICTORY_PORT_CONSTANTS` at 4-6k / 6-8k / 8-10k draws | 81 / 93 / 99 ms | 61 / 68 / 81 ms |
| `VICTORY_PORT_CONSTANTS` at 10-12k draws | 95 ms | 104 ms (worse: the card reads the 174 MB constants heap from PC memory) |

Notes:

- Series S + FSR 4.1.2 removes the shimmer of the title's own Series S
  upscaling; it is the profile this PC runs.
- The first run with an empty pipeline library starved the processor
  (285 ms a frame, 891 pipelines made while playing). Use `-Prewarm`
  (`victory warm --used --jobs 2`) before a session; 83,556 pipelines took
  14.5 min with `VICTORY_PORT_CBV` on 2026-11-26.
- The game needs ~26 GB of commit (Series S) / ~29 GB (Series X); close
  other big programs on a 32 GB PC. `-Watch` (with `scripts\memwatch.ps1`)
  samples RAM and VRAM every 10 s into a CSV under the data folder.
