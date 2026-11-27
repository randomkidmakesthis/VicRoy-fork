# Samples victory.exe's memory every few seconds into a CSV, until it exits (or -Seconds pass).
#   powershell -NoProfile -ExecutionPolicy Bypass -File memwatch.ps1 -Out <file.csv> [-Every 10] [-Seconds 3600]
# Columns: time, private (committed) GB, working set GB, PC free RAM GB, PC commit left GB, then the
# card's memory: all programs' dedicated (video memory) and shared GB, and the game's own.
param([Parameter(Mandatory)][string]$Out, [int]$Every = 10, [int]$Seconds = 3600)
$deadline = (Get-Date).AddSeconds($Seconds)
# Wait up to 2 minutes for the game to start.
$wait = (Get-Date).AddMinutes(2)
while (-not (Get-CimInstance Win32_Process -Filter "Name='victory.exe'" | Where-Object { $_.CommandLine -match '\srun\s' }) -and (Get-Date) -lt $wait) { Start-Sleep -Seconds 1 }
'time,private_gb,working_set_gb,pc_free_ram_gb,pc_commit_left_gb,card_dedicated_gb,card_shared_gb,game_dedicated_gb,game_shared_gb' | Set-Content -Encoding utf8 $Out
while ((Get-Date) -lt $deadline) {
  $g = Get-CimInstance Win32_Process -Filter "Name='victory.exe'" | Where-Object { $_.CommandLine -match '\srun\s' } | Select-Object -First 1
  $p = if ($g) { Get-Process -Id $g.ProcessId -ErrorAction SilentlyContinue }
  if (-not $p) { break }
  $os = Get-CimInstance Win32_OperatingSystem
  # The adapter with the most video memory in use is the card (the other one is the basic display).
  $card = (Get-Counter '\GPU Adapter Memory(*)\Dedicated Usage', '\GPU Adapter Memory(*)\Shared Usage' -ErrorAction SilentlyContinue).CounterSamples
  $luid = ($card | Where-Object Path -match 'dedicated' | Sort-Object CookedValue -Descending | Select-Object -First 1).InstanceName -replace '_phys.*$', ''
  $cd = ($card | Where-Object { $_.Path -match 'dedicated' -and $_.InstanceName -like "$luid*" } | Measure-Object CookedValue -Sum).Sum
  $cs = ($card | Where-Object { $_.Path -match 'shared' -and $_.InstanceName -like "$luid*" } | Measure-Object CookedValue -Sum).Sum
  $mine = (Get-Counter "\GPU Process Memory(pid_$($p.Id)_*)\Dedicated Usage", "\GPU Process Memory(pid_$($p.Id)_*)\Shared Usage" -ErrorAction SilentlyContinue).CounterSamples
  $gd = ($mine | Where-Object Path -match 'dedicated' | Measure-Object CookedValue -Sum).Sum
  $gs = ($mine | Where-Object Path -match 'shared' | Measure-Object CookedValue -Sum).Sum
  '{0},{1:N2},{2:N2},{3:N2},{4:N2},{5:N2},{6:N2},{7:N2},{8:N2}' -f (Get-Date -Format 'HH:mm:ss'),
    ($p.PrivateMemorySize64 / 1GB), ($p.WorkingSet64 / 1GB),
    ($os.FreePhysicalMemory / 1MB), ($os.FreeVirtualMemory / 1MB),
    ($cd / 1GB), ($cs / 1GB), ($gd / 1GB), ($gs / 1GB) | Add-Content -Encoding utf8 $Out
  Start-Sleep -Seconds $Every
}
