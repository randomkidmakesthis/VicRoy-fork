# Starts Victory-Royale with this repo's own scripts\play.ps1 settings plus the ones the test PC
# (Ryzen 7 5700X3D, 32 GB RAM, RX 9060 XT 16 GB, a 1920x1080 monitor) runs with.
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\play-royale.ps1 -Exe <path to your game_scarlett_master.exe> [flags]
# Every path is taken from -Exe or -Data; nothing is hardcoded, and nothing of the game is in this repository.
#
# -SeriesS / -SeriesX  the console; without either: a Series X on a card of 12 GB or more with 28 GB of
#             RAM, else a Series S (as the fork's play.ps1 chooses).
# -Ports      the fork's five renderer patches (VICTORY_PORT_CONSTANTS, _DESCRIPTORS, _CBV, _GUARD,
#             _JOURNAL; off by default there while tested): the card reads the 174 MB constants heap
#             where the title writes it, the descriptor stores report the slots they write instead
#             of a scan of ~600,000 slots a frame, and the waits of the guards and journal shortened.
#             Measured by its parent fork on an RX 7900 XTX: 57-75 ms a frame to about 45.
#             -Ports turns on the four that leave the shaders' translation alone; -PortsCbv adds
#             _CBV (constant buffers read in place: -4.7 ms there), which changes the translation,
#             so every pipeline is made again: run `victory warm` offline after its first run
#             (83,556 pipelines took 14.5 min on 2026-11-26), or the world is black until they are.
#             It pairs with -PortConstants (constant buffers in the constants heap are read in
#             place only with it): -PortConstants -PortsCbv is the parent fork's best set
#             (patches 1, 2, 5, 6, 7: about 45 ms a frame on an RX 7900 XTX).
# -Output1080 VICTORY_OUTPUT=1920x1080: a Series X title renders to a 1080p output itself (the
#             parent fork: about 16 ms less card time) instead of 4K shrunk to the window.
# -Watch      samples the game's memory every 10 s to <data>\memwatch-royale-<time>.csv (scripts\memwatch.ps1).
# -More       extra settings, NAME=value pairs (without VICTORY_): -More 'PANEL=1','THIN_THREADS=6'
# -Release    target\release instead of target\diag.
# -Prewarm    (the fork's own switch) records the pipelines the title makes (VICTORY_PIPELINE_BOOK=1) and,
#             before the title starts, has the driver make those recorded by earlier runs (victory warm
#             --used). The first run of 2026-11-26 had an empty pipeline library: 891 made while playing
#             and ~1,060 still waiting when it ended, the title starved of the processor (285 ms a frame).
# -FsrSeriesS (the fork's own switch) a Series S with AMD's PC FSR 4.1.2 upscaler (on RDNA 4 its
#             machine-learning model) from 1280x720 to 1920x1080, in place of the title's own upscaling
#             (the shimmer of Series S). Needs amd_fidelityfx_upscaler_dx12.dll (AMD FidelityFX SDK
#             v2.4.0, Kits\FidelityFX\signedbin) in victory.toml's fidelityfx_dir. Implies -SeriesS.
# -CardBuffers1 title buffers of 1 MiB and more get their copy in the card's memory, where the card
#             finds what shaders wrote (VICTORY_CARD_BUFFERS_MIN_MB=1; a 16 GB card's default is 4):
#             the merged build's Series S run (2026-11-26) snapshotted and compared 80 MB a frame on
#             the CPU, 53 MB of it in such copies, 7.3 ms of the submitting thread's 56 ms, while the
#             card stood idle half the time. Costs card memory (a copy shaders write, twice).
# -Data       where logs, saved frames and memory samples go (default: VICTORY_DATA_DIR, else
#             %LOCALAPPDATA%\victory-royale-data). victory.toml still decides the game's cache and saves.
param([Parameter(Mandatory)][string]$Exe, [switch]$SeriesS, [switch]$SeriesX, [switch]$Ports, [switch]$Output1080,
  [switch]$Watch, [switch]$Release, [switch]$CardBuffers1, [switch]$Safe, [switch]$RayTracing, [switch]$Prewarm,
  [switch]$FsrSeriesS, [switch]$PortsCbv, [switch]$NoPorts, [switch]$PortConstants,
  [string[]]$More = @(), [string]$Keys = '', [int]$AutoA = 0, [switch]$NoCapture,
  [string]$Profile = '', [string]$Data = '')
# The patches are on by default since 2026-11-26: the three the fork's author runs (_DESCRIPTORS,
# _JOURNAL, _GUARD). With _CONSTANTS as well (Series S + FSR, same scenes by draws): 81 -> 61 ms at
# 4-6k draws, 93 -> 68 at 6-8k, 99 -> 81 at 8-10k, none at 10-12k (95 -> 104; the card reads the
# 174 MB constants heap from the PC's memory with it); -PortConstants adds it. -NoPorts: none.
$Ports = -not $NoPorts
if ($PortsCbv) { $Ports = $true }
if ($FsrSeriesS) { $SeriesS = $true; $SeriesX = $false }

$Fork = Split-Path $PSScriptRoot -Parent
$Exe = (Resolve-Path $Exe).Path
$build = if ($Release) { 'release' } else { 'diag' }
$victory = Join-Path $Fork "target\$build\victory.exe"
if (-not (Test-Path $victory)) { "No $victory. Build it first (README.md)."; exit 1 }
if (-not (Test-Path $Exe)) { "No $Exe."; exit 1 }
if (Get-CimInstance Win32_Process -Filter "Name='victory.exe'" | Where-Object { $_.CommandLine -match '\srun\s' }) { 'The game is already running.'; exit 1 }

if (-not $Data) {
  $Data = $env:VICTORY_DATA_DIR
  if (-not $Data) { $Data = Join-Path $env:LOCALAPPDATA 'victory-royale-data' }
}
New-Item -ItemType Directory -Force -Path $Data | Out-Null

# The console, as the fork's play.ps1 chooses it.
if (-not $SeriesS -and -not $SeriesX) {
  $ramGB = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB
  $cardGB = 0
  Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue | ForEach-Object {
    $q = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).'HardwareInformation.qwMemorySize'
    if ($q -is [byte[]] -and $q.Length -ge 8) { $q = [BitConverter]::ToUInt64($q, 0) }
    if ($q) { $cardGB = [math]::Max($cardGB, [double]$q / 1GB) }
  }
  if ($cardGB -gt 0 -and ($cardGB -lt 12 -or $ramGB -lt 28)) { $SeriesS = $true }
}
$console = if ($SeriesS) { 'series-s' } else { 'series-x' }

$need = if ($SeriesS) { 26 } else { 29 }
$left = (Get-CimInstance Win32_OperatingSystem).FreeVirtualMemory / 1MB
if ($left -lt $need) {
  "WARNING: Windows has {0:N1} GB of commit left; the game needs about {1} GB. If it runs out, the game or another program crashes. Biggest other programs:" -f $left, $need
  Get-Process | Group-Object ProcessName | ForEach-Object { [pscustomobject]@{ Name = $_.Name; GB = ($_.Group | Measure-Object PrivateMemorySize64 -Sum).Sum / 1GB } } |
    Sort-Object GB -Descending | Select-Object -First 5 | ForEach-Object { '  {0,-24} {1,5:N1} GB' -f $_.Name, $_.GB }
}

# The fork's scripts\play.ps1 settings (as of b2e2ab1), but the driver's breadcrumbs: off, as in every
# measured run of VIctory-7900XTX (diag-only, ~17 ms a frame on the test PC).
$settings = @{
  VICTORY_TEXTURE_NO_WAIT = '1'; VICTORY_RELAY = '2'; VICTORY_WIDE_BACK = '1'; VICTORY_CARD_REHASH_RUNS = '1'
  VICTORY_JOIN_COPIES = '1'; VICTORY_INDIRECT_WINDOW = '1'; VICTORY_RELAY_COPY = '1'; VICTORY_CARD_STEPS = '2'
  VICTORY_INDIRECT_BATCH = '2'; VICTORY_MAP_THREADS = '1'; VICTORY_TITLE_PRIORITIES = '0'; VICTORY_CARD_AWAKE = '1'
  VICTORY_SHOW_AFTER = '1'; VICTORY_AMBIENT = '0.8'; VICTORY_D3D12_DRED = '0'
  # The 6 pipelines that still crash AMD's compiler are listed in warm-bad.txt: skip them rather
  # than losing a worker to each every launch (BAD_RETRY=1 retries them once, in case they heal).
  VICTORY_BAD_RETRY = '0'
}
if ($Safe) { $settings.VICTORY_UNDER_WIDE = '0'; $settings.VICTORY_LAND_ECHO = '0' }
else {
  $settings.VICTORY_THIN = '1'; $settings.VICTORY_JOIN_PARTS = '8'; $settings.VICTORY_UPLOAD_AHEAD = '1'
  # Measured 2026-11-27 on the test PC (8 cores): 8 list translators, smaller landing/under/view pools
  # (they leave the translators cores), 1 MiB+ buffer snapshots compared on the card, uploads on a
  # copy queue, barriers joined. Submit 66.5 -> 40.5 ms; 12.7 -> 19-20 fps at 5-7k draws.
  $settings.VICTORY_THIN_THREADS = '8'; $settings.VICTORY_LAND_THREADS = '4'
  $settings.VICTORY_UNDER_THREADS = '4'; $settings.VICTORY_VIEW_THREADS = '4'
  $settings.VICTORY_CARD_BUFFERS_MIN_MB = '1'; $settings.VICTORY_UP_QUEUE = '1'; $settings.VICTORY_JOIN_BARRIERS = '1'
}
if ($RayTracing) { $settings.VICTORY_BVH_BUILDER = '1' }
if ($Ports) {
  # CONSTANTS joins the author's three here: measured 55 -> 40.5 ms of submit on the test PC.
  foreach ($p in 'DESCRIPTORS', 'CONSTANTS', 'GUARD', 'JOURNAL') { $settings["VICTORY_PORT_$p"] = '1' }
  if ($PortConstants) { $settings.VICTORY_PORT_CONSTANTS = '1' }
}
if ($PortsCbv) { $settings.VICTORY_PORT_CBV = '1' }
if ($Output1080) { $settings.VICTORY_OUTPUT = '1920x1080' }
if ($FsrSeriesS) {
  # As the fork's scripts\play.ps1 -FsrSeriesS.
  $settings.VICTORY_FSR_SERIES_S = '1'; $settings.VICTORY_FSR_4K = '0'; $settings.VICTORY_OUTPUT = '1920x1080'
  $settings.VICTORY_FFX_SCALE = '0.6666667'; $settings.VICTORY_UPSCALER = '7'
}
# The test PC: a 1920x1080 monitor.
$settings.VICTORY_DISPLAY_MODE = '1920x1080'
# From VIctory-7900XTX (merged into the branch `converge` on 2026-11-26): our worker threads above
# normal priority, and no walk of the address space for the memory map line (1.6 s every 33 s).
# Thread pools sized from the cores, waiting threads awake 200 us, shared command allocators, the
# card's queue at high priority and read-back buffers used again are that build's defaults.
$settings.VICTORY_OUR_PRIORITY = '1'
$settings.VICTORY_MEMORY_MAP = '0'
if ($CardBuffers1) { $settings.VICTORY_CARD_BUFFERS_MIN_MB = '1' }
$settings.VICTORY_LOG_DIR = Join-Path $Data 'logs'
if ($Prewarm) { $settings.VICTORY_PIPELINE_BOOK = '1' }
# Saved frames (diag builds): the frames whose numbers are powers of two (menus, loading and the first
# minutes of the world), half size, to <data>\runs\<time>: what the title presented, whatever reached
# the window. The first run (2026-11-26) showed a black screen and its log could not tell whether the
# picture was black or did not reach the window.
if (-not $Release -and -not $NoCapture) {
  $frames = Join-Path $Data ('runs\' + (Get-Date -Format 'MMdd-HHmm'))
  New-Item -ItemType Directory -Force $frames | Out-Null
  $settings.VICTORY_CAPTURE = $frames
  # And in the world: its 2nd, 6th, 30th and 80th frames and every 8th after (the powers of two
  # alone missed the world of a short session: frame 4096 comes minutes after it starts).
  $settings.VICTORY_CAPTURE_WORLD = '1'
  "saved frames: $frames"
}
foreach ($pair in (($More -join ',') -split ',' | Where-Object { $_.Trim() })) {
  $name, $value = $pair -split '=', 2
  if ($null -ne $value) { $settings['VICTORY_' + $name.Trim().ToUpper()] = $value.Trim() }
}
# Unattended runs: A presses into the save, and a scripted walk (VICTORY_KEYS takes commas, so it
# cannot come through -More).
if ($AutoA -gt 0) { $settings.VICTORY_AUTO_A = "$AutoA" }
if ($Keys) { $settings.VICTORY_KEYS = $Keys }
# The fork's stack sampler: '<from s>,<to s>,<every ms>,<file>' (commas, so not through -More).
if ($Profile) { $settings.VICTORY_PROFILE = $Profile }

$paths = 'VICTORY_CONFIG', 'VICTORY_GAME_DIR', 'VICTORY_CACHE_DIR', 'VICTORY_DATA_DIR', 'VICTORY_FIDELITYFX_DIR'
Get-ChildItem Env:VICTORY_* | Where-Object { $_.Name -notin $paths } | ForEach-Object { Remove-Item "Env:$($_.Name)" }
foreach ($k in $settings.Keys) { Set-Item "Env:$k" $settings[$k] }

if ($Watch) {
  $csv = Join-Path $Data ('memwatch-royale-' + (Get-Date -Format 'MMdd-HHmm') + '.csv')
  Start-Process powershell -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
    (Join-Path $PSScriptRoot 'memwatch.ps1'), '-Out', $csv)
  "memory samples: $csv"
}
# Above normal for the game (it sets that itself as it starts as well).
try { (Get-Process -Id $PID).PriorityClass = 'AboveNormal' } catch { }
"fork: Victory-Royale; console: $console; build: $build" + $(if ($Ports) { '; renderer patches on' } else { '' }) + $(if ($Output1080) { '; 1080p output' } else { '' }) + $(if ($FsrSeriesS) { '; PC FSR 4.1.2 720p -> 1080p' } else { '' })
Push-Location $Fork   # victory.toml is looked for here
try {
  if ($Prewarm) {
    'making the pipelines recorded by earlier runs (can take a while)...'
    & $victory warm --used --jobs 2
    if ($LASTEXITCODE -ne 0) { "pipeline warming ended with $LASTEXITCODE; the title starts anyway" }
  }
  & $victory run --console $console $Exe --execute
} finally { Pop-Location }
