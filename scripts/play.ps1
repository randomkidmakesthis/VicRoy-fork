# Starts the title with the settings this fork is played with (README.md, "How to run it").
#   scripts\play.ps1 -Exe <path of your own copy's executable>
# -Safe         without the newer, faster ways (the first thing to try when something is wrong)
# -RayTracing   the title's own ray-traced indirect light: lit interiors, about a third slower
# -Prewarm      compile pipelines used in earlier runs before starting the title
# -Fsr4K        PC FidelityFX 4.1.2 at 3840x2160 (quality, balanced or performance)
# -FsrSeriesS   PC FidelityFX 4.1.2, 1280x720 input to 1920x1080 Series S output
# -WindowsBarMB auto  opt in to budget-based title-window mapping through Resizable BAR; 0 disables
# -Build        target\diag (the default, the build all measurements are of) or target\release
# -More         other settings: -More @{VICTORY_PANEL='1'}
# Run logs      saved automatically under %LOCALAPPDATA%\victory\logs (or VICTORY_LOG_DIR)
# Run it from a normal window, not as administrator: the driver then keeps its shader cache elsewhere.
param(
    [Parameter(Mandatory)][string]$Exe,
    [switch]$Safe,
    [switch]$RayTracing,
    [switch]$Prewarm,
    [ValidateSet('quality', 'balanced', 'performance')][string]$Fsr4K,
    [switch]$FsrSeriesS,
    [ValidatePattern('(?i)^(auto|[0-9]+)$')][string]$WindowsBarMB = '',
    [ValidateSet('series-x', 'series-s')][string]$Console = 'series-x',
    [ValidateSet('diag', 'release')][string]$Build = 'diag',
    [hashtable]$More = @{}
)
$settings = @{
    VICTORY_TEXTURE_NO_WAIT = '1'; VICTORY_RELAY = '2'; VICTORY_WIDE_BACK = '1'; VICTORY_CARD_REHASH_RUNS = '1'
    VICTORY_JOIN_COPIES = '1'; VICTORY_INDIRECT_WINDOW = '1'; VICTORY_RELAY_COPY = '1'; VICTORY_CARD_STEPS = '2'
    VICTORY_INDIRECT_BATCH = '2'; VICTORY_MAP_THREADS = '1'; VICTORY_TITLE_PRIORITIES = '0'; VICTORY_CARD_AWAKE = '1'
    VICTORY_SHOW_AFTER = '1'; VICTORY_AMBIENT = '0.8'; VICTORY_D3D12_DRED = 'light'
}
if ($Safe) {
    $settings.VICTORY_UNDER_WIDE = '0'; $settings.VICTORY_LAND_ECHO = '0'
} else {
    $settings.VICTORY_THIN = '1'; $settings.VICTORY_JOIN_PARTS = '8'; $settings.VICTORY_UPLOAD_AHEAD = '1'
}
if ($RayTracing) { $settings.VICTORY_BVH_BUILDER = '1' }
if ($Fsr4K) { $settings.VICTORY_FSR_4K = $Fsr4K.ToLowerInvariant() }
if ($FsrSeriesS) {
    if ($Console -ne 'series-s') { throw '-FsrSeriesS requires -Console series-s' }
    if ($Fsr4K) { throw 'Choose -FsrSeriesS or -Fsr4K, not both' }
    $settings.VICTORY_FSR_SERIES_S = '1'
    $settings.VICTORY_FSR_4K = '0'
    $settings.VICTORY_OUTPUT = '1920x1080'
    $settings.VICTORY_FFX_SCALE = '0.6666667'
    $settings.VICTORY_UPSCALER = '7'
}
if ($WindowsBarMB -ne '') { $settings.VICTORY_WINDOWS_BAR_MB = $WindowsBarMB }
foreach ($k in $More.Keys) { $settings[$k] = $More[$k] }
if ($Prewarm) { $settings.VICTORY_PIPELINE_BOOK = '1' }

$victory = Join-Path $PSScriptRoot "..\target\$Build\victory.exe"
if (-not (Test-Path $victory)) { Write-Host "No $victory. Build it first (README.md)."; exit 1 }
if (-not (Test-Path $Exe)) { Write-Host "No $Exe."; exit 1 }
# (Other settings left over in this window go; where your files are stays.)
$paths = 'VICTORY_CONFIG', 'VICTORY_GAME_DIR', 'VICTORY_CACHE_DIR', 'VICTORY_DATA_DIR', 'VICTORY_FIDELITYFX_DIR', 'VICTORY_LOG_DIR'
$inherited = @(Get-ChildItem Env:VICTORY_* | Where-Object { $_.Name -notin $paths })
foreach ($entry in $inherited) { Remove-Item "Env:$($entry.Name)" }
foreach ($k in $settings.Keys) { Set-Item "Env:$k" $settings[$k] }
$discarded = $inherited | Where-Object {
    $_.Name -notin $More.Keys -and -not $_.Value.Equals([Environment]::GetEnvironmentVariable($_.Name))
} | Sort-Object Name
if ($discarded) {
    Write-Host "Discarded inherited values for $($discarded.Name -join ', '). Use -More to pass them explicitly."
}
$Exe = (Resolve-Path $Exe).Path
Push-Location (Join-Path $PSScriptRoot '..')   # victory.toml is looked for here
try {
    if ($Prewarm) {
        Write-Host 'Prewarming pipelines recorded by earlier runs (this can take a while)...'
        & $victory warm --used --jobs 2
        if ($LASTEXITCODE -ne 0) { throw "Pipeline pre-warm failed (exit code $LASTEXITCODE)." }
    }
    & $victory run --console $Console $Exe --execute
} finally { Pop-Location }
