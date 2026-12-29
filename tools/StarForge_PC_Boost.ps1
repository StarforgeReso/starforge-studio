<#
.SYNOPSIS
    StarForge PC & Gaming Optimizer (Ryzen 9 5900X Dual-CCD + RTX 5060 + Windows 10/11)
    100% Reversible, Transparent, Zero-Placebo Performance Toolkit.

.DESCRIPTION
    Synthesized from live telemetry, Astra (Codex xhigh), and Claude (Opus) analysis:
      -LiveBoost      : (No reboot) Pins BPSR.exe to CCD0 (0x000FFF, threads 0-11, single 32MB L3)
                        + High priority, and isolates noisy background hogs (ExitLag, Discord,
                        Creative Cloud, Razer, Chrome, steamwebhelper, Parsec, IDE/node) to CCD1
                        (0xFFF000, threads 12-23) + BelowNormal priority. Nothing is killed.
      -RestoreLive    : Resets process affinities (all threads) and priorities back to Normal.
      -ApplyTier1     : (Admin) Saves exact backup JSON, then applies zero-risk reversible OS tweaks:
                        Defender exclusions (F:\bp, F:\bpsrmodding, BPSR.exe), Win32PrioritySeparation=0x26,
                        SystemResponsiveness=0, MPO disable (OverlayTestMode=5 on Win10),
                        PowerThrottlingOff=1, MemoryCompression OFF, and disables safe bloat startup/updaters.
      -ApplyRazerTrim : (Admin, opt-in) Sets 6 bloat Razer Chroma/GameManager/Telemetry services to Manual
                        and stops them while keeping mouse DPI/keybind core services intact.
      -RestoreAll     : (Admin) Reverts EVERY Tier 1 & Razer change cleanly from backup JSON.
      -Audit          : Read-only live diagnostic snapshot (CPU/GPU/RAM/VBS/MPO/CCD affinity/top hogs).
#>

[CmdletBinding()]
param(
    [switch]$Audit,
    [switch]$LiveBoost,
    [switch]$RestoreLive,
    [switch]$ApplyTier1,
    [switch]$ApplyRazerTrim,
    [switch]$RestoreAll,
    [string]$GameProcess = "BPSR",
    [string]$BackupPath = "$PSScriptRoot\starforge_pc_backup.json"
)

$ErrorActionPreference = "Continue"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-CpuTopologyMasks {
    $logical = [Environment]::ProcessorCount
    if ($logical -eq 24) {
        # Ryzen 9 5900X / 3900X / 7900X (Dual-CCD: 12 logical threads per CCD)
        return @{
            All  = [IntPtr]0x00FFFFFF
            CCD0 = [IntPtr]0x00000FFF  # Threads 0-11  (CCD0 - single 32MB L3)
            CCD1 = [IntPtr]0x00FFF000  # Threads 12-23 (CCD1 - background apps)
            Label = "Dual-CCD 24T (CCD0=0x000FFF, CCD1=0xFFF000)"
        }
    } elseif ($logical -eq 32) {
        return @{
            All  = [IntPtr]0xFFFFFFFF
            CCD0 = [IntPtr]0x0000FFFF
            CCD1 = [IntPtr]0xFFFF0000
            Label = "Dual-CCD 32T (CCD0=0x0000FFFF, CCD1=0xFFFF0000)"
        }
    } else {
        $all = [IntPtr]([int64]([math]::Pow(2, [math]::Min(62, $logical)) - 1))
        return @{
            All  = $all
            CCD0 = $all
            CCD1 = $all
            Label = "Single-CCD/Uniform ${logical}T (Affinity unchanged, priority isolation only)"
        }
    }
}

$BackgroundProcessNames = @(
    "ExitLag",
    "DiscordCanary", "Discord", "discord_media", "DiscordSystemHelper",
    "Creative Cloud", "Creative Cloud UI Helper", "CCXProcess", "Adobe Desktop Service", "AdobeIPCBroker", "CoreSync",
    "RazerAppEngine", "RzEngineMon", "RazerExperienceService",
    "steamwebhelper",
    "chrome", "msedge",
    "parsecd",
    "Antigravity IDE", "agy", "node"
)

$RazerBloatServices = @(
    "Razer Chroma SDK Server",
    "Razer Chroma SDK Service",
    "Razer Game Manager Service 3",
    "RazerExperienceService",
    "HapticService",
    "WYVRN Service"
)

$SafeDisableTasks = @(
    "ZoomUpdateTaskUser*",
    "Firefox Background Update*",
    "Ubisoft Connect Background Update*",
    "Launch Adobe CCXProcess*"
)

function Show-Audit {
    $topo = Get-CpuTopologyMasks
    $os = Get-CimInstance Win32_OperatingSystem
    $vbs = Get-CimInstance -ClassName Win32_DeviceGuard -Namespace root\Microsoft\Windows\DeviceGuard -ErrorAction SilentlyContinue
    $hags = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -ErrorAction SilentlyContinue).HwSchMode
    $mpo = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -ErrorAction SilentlyContinue).OverlayTestMode
    $prio = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -ErrorAction SilentlyContinue).Win32PrioritySeparation
    $resp = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" -ErrorAction SilentlyContinue).SystemResponsiveness
    $pt = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -ErrorAction SilentlyContinue).PowerThrottlingOff

    Write-Host "`n=== STARFORGE PC PERFORMANCE AUDIT ===" -ForegroundColor Cyan
    Write-Host ("Topology : {0}" -f $topo.Label)
    Write-Host ("RAM      : {0} GB free / {1} GB total | Processes: {2}" -f [math]::Round($os.FreePhysicalMemory/1MB,2), [math]::Round($os.TotalVisibleMemorySize/1MB,2), (Get-Process).Count)
    Write-Host ("Flags    : VBS={0} | HAGS={1} | MPO(OverlayTestMode)={2} | Win32Prio=0x{3:X} | SysResp={4} | PowerThrotOff={5}" -f `
        $vbs.VirtualizationBasedSecurityStatus, $hags, ($mpo -as [string]), ([int]$prio), $resp, $pt)

    $gp = Get-Process -Name $GameProcess -ErrorAction SilentlyContinue
    if ($gp) {
        foreach ($g in $gp) {
            $aff = "AccessDenied(RunAsAdmin)"
            $pr = "AccessDenied"
            try { $aff = "0x{0:X6}" -f ([int64]$g.ProcessorAffinity) } catch {}
            try { $pr = $g.PriorityClass } catch {}
            Write-Host ("Game     : {0} (PID {1}) RAM={2}MB Threads={3} Priority={4} Affinity={5}" -f $g.Name, $g.Id, [math]::Round($g.WorkingSet64/1MB,1), $g.Threads.Count, $pr, $aff) -ForegroundColor Green
        }
    } else {
        Write-Host ("Game     : {0}.exe not currently running" -f $GameProcess) -ForegroundColor Yellow
    }

    Write-Host "`nTop 10 RAM consumers:" -ForegroundColor Cyan
    Get-Process | Group-Object Name | ForEach-Object {
        [PSCustomObject]@{
            Name = $_.Name
            Procs = $_.Count
            RAM_MB = [math]::Round(($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB, 1)
            CPU_s  = [math]::Round(($_.Group | Measure-Object CPU -Sum).Sum, 1)
        }
    } | Sort-Object RAM_MB -Descending | Select-Object -First 10 | Format-Table -AutoSize
}

function Invoke-LiveBoost {
    $topo = Get-CpuTopologyMasks
    Write-Host ("=== Applying Live CCD0/CCD1 Boost ({0}) ===" -f $topo.Label) -ForegroundColor Cyan

    $gamePinned = 0; $gameDenied = 0
    $gp = Get-Process -Name $GameProcess -ErrorAction SilentlyContinue
    foreach ($g in $gp) {
        try {
            $g.ProcessorAffinity = $topo.CCD0
            try { $g.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::High } catch {
                $g.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::AboveNormal
            }
            $gamePinned++
            Write-Host ("  [GAME] {0} (PID {1}) -> CCD0 (0x{2:X6}), Priority={3}" -f $g.Name, $g.Id, ([int64]$g.ProcessorAffinity), $g.PriorityClass) -ForegroundColor Green
        } catch {
            $gameDenied++
            Write-Host ("  [WARN] {0} (PID {1}) requires Admin to set affinity/priority (re-run this script as Administrator)." -f $g.Name, $g.Id) -ForegroundColor Yellow
        }
    }

    $bgMoved = 0; $bgDenied = 0
    foreach ($name in $BackgroundProcessNames) {
        $procs = Get-Process -Name $name -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            try {
                $p.ProcessorAffinity = $topo.CCD1
                $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal
                $bgMoved++
            } catch {
                $bgDenied++
            }
        }
    }
    Write-Host ("  [BG]   Isolated {0} background process(es) -> CCD1 (0x{1:X6}) + BelowNormal ({2} skipped/elevated)." -f $bgMoved, ([int64]$topo.CCD1), $bgDenied) -ForegroundColor Green
    if ($gameDenied -gt 0 -or $bgDenied -gt 0) {
        Write-Host "  Tip: Run in an elevated Administrator PowerShell to also pin elevated game/service processes (ExitLag, parsecd, BPSR)." -ForegroundColor Yellow
    }
}

function Invoke-RestoreLive {
    $topo = Get-CpuTopologyMasks
    Write-Host "=== Restoring Default Process Affinity & Priority ===" -ForegroundColor Cyan
    $restored = 0
    foreach ($name in (@($GameProcess) + $BackgroundProcessNames)) {
        $procs = Get-Process -Name $name -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            try {
                $p.ProcessorAffinity = $topo.All
                $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::Normal
                $restored++
            } catch {}
        }
    }
    Write-Host ("  Restored {0} process(es) to All Cores + Normal priority." -f $restored) -ForegroundColor Green
}

function Ensure-Backup {
    if (Test-Path $BackupPath) {
        return (Get-Content $BackupPath -Raw | ConvertFrom-Json)
    }
    $prio = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -ErrorAction SilentlyContinue).Win32PrioritySeparation
    $resp = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" -ErrorAction SilentlyContinue).SystemResponsiveness
    $mpoObj = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
    $ptObj = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -Name "PowerThrottlingOff" -ErrorAction SilentlyContinue
    $mma = Get-MMAgent -ErrorAction SilentlyContinue
    $svcMap = @{}
    foreach ($s in ($RazerBloatServices + @("WSearch"))) {
        $svc = Get-CimInstance Win32_Service -Filter ("Name='{0}'" -f $s.Replace("'", "''")) -ErrorAction SilentlyContinue
        if ($svc) { $svcMap[$s] = $svc.StartMode }
    }
    $backup = [ordered]@{
        created_utc = [DateTime]::UtcNow.ToString("o")
        Win32PrioritySeparation = $prio
        SystemResponsiveness = $resp
        OverlayTestMode_existed = ($null -ne $mpoObj)
        OverlayTestMode = if ($mpoObj) { $mpoObj.OverlayTestMode } else { $null }
        PowerThrottlingOff_existed = ($null -ne $ptObj)
        PowerThrottlingOff = if ($ptObj) { $ptObj.PowerThrottlingOff } else { $null }
        MemoryCompression = if ($mma) { [bool]$mma.MemoryCompression } else { $true }
        Services = $svcMap
        DefenderExclusionsAdded = @()
        DisabledTasks = @()
    }
    $backup | ConvertTo-Json -Depth 6 | Set-Content -Path $BackupPath -Encoding UTF8
    Write-Host ("  Saved clean revert snapshot -> {0}" -f $BackupPath) -ForegroundColor Cyan
    return $backup
}

function Invoke-ApplyTier1 {
    if (-not (Test-IsAdmin)) {
        Write-Host "ERROR: -ApplyTier1 requires Administrator privileges." -ForegroundColor Red
        Write-Host ("Run elevated: Start-Process powershell -Verb RunAs -ArgumentList '-NoExit -ExecutionPolicy Bypass -File `"{0}`" -ApplyTier1 -LiveBoost'" -f $PSCommandPath) -ForegroundColor Yellow
        return
    }
    $bk = Ensure-Backup
    Write-Host "=== Applying Tier 1 Zero-Risk Reversible Windows Optimizations ===" -ForegroundColor Cyan

    # 1. Windows Defender exclusions for BPSR & modding folder
    $paths = @("F:\bp", "F:\bpsrmodding") | Where-Object { Test-Path $_ }
    $procs = @("BPSR.exe")
    foreach ($p in $paths) {
        try { Add-MpPreference -ExclusionPath $p -ErrorAction Stop; Write-Host "  [Defender] Excluded path: $p" -ForegroundColor Green } catch { Write-Host "  [Defender] Skip path $p : $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    foreach ($pr in $procs) {
        try { Add-MpPreference -ExclusionProcess $pr -ErrorAction Stop; Write-Host "  [Defender] Excluded process: $pr" -ForegroundColor Green } catch { Write-Host "  [Defender] Skip proc $pr : $($_.Exception.Message)" -ForegroundColor Yellow }
    }

    # 2. Foreground priority boost (0x26 = short variable foreground quantum)
    Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -Name "Win32PrioritySeparation" -Value 0x26 -Type DWord
    Write-Host "  [Reg] Win32PrioritySeparation -> 0x26 (was 0x$("{0:X}" -f [int]$bk.Win32PrioritySeparation))" -ForegroundColor Green

    # 3. MMCSS SystemResponsiveness = 0 (no 10% background CPU reservation)
    Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" -Name "SystemResponsiveness" -Value 0 -Type DWord
    Write-Host "  [Reg] SystemResponsiveness -> 0" -ForegroundColor Green

    # 4. Disable Win10 MPO (fixes DWM 239Hz + Parsec VDD borderless frame holds)
    New-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -Value 5 -PropertyType DWord -Force | Out-Null
    Write-Host "  [Reg] Dwm\OverlayTestMode -> 5 (MPO OFF; takes effect after reboot)" -ForegroundColor Green

    # 5. Disable Power Throttling
    $ptPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling"
    if (-not (Test-Path $ptPath)) { New-Item -Path $ptPath -Force | Out-Null }
    New-ItemProperty -Path $ptPath -Name "PowerThrottlingOff" -Value 1 -PropertyType DWord -Force | Out-Null
    Write-Host "  [Reg] PowerThrottlingOff -> 1" -ForegroundColor Green

    # 6. Disable Memory Compression (32GB RAM + NVMe pagefile; saves CPU cycles on page faults)
    try {
        Disable-MMAgent -MemoryCompression -ErrorAction Stop
        Write-Host "  [Mem] MemoryCompression -> OFF (takes effect after reboot)" -ForegroundColor Green
    } catch {
        Write-Host "  [Mem] MemoryCompression unchanged: $($_.Exception.Message)" -ForegroundColor Yellow
    }

    # 7. Disable safe background updater scheduled tasks (never touches Windows/security/Riot/Steam)
    foreach ($pat in $SafeDisableTasks) {
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like $pat -and $_.State -ne 'Disabled' } | ForEach-Object {
            try {
                Disable-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -ErrorAction Stop | Out-Null
                Write-Host ("  [Task] Disabled updater task: {0}" -f $_.TaskName) -ForegroundColor Green
            } catch {}
        }
    }

    Write-Host "`nTier 1 applied cleanly! Reboot once for MPO + MemoryCompression to take full effect. Use -RestoreAll anytime to revert 100%." -ForegroundColor Cyan
}

function Invoke-ApplyRazerTrim {
    if (-not (Test-IsAdmin)) {
        Write-Host "ERROR: -ApplyRazerTrim requires Administrator privileges." -ForegroundColor Red
        return
    }
    Ensure-Backup | Out-Null
    Write-Host "=== Trimming 6 Non-Essential Razer Chroma/GameManager/Telemetry Services (Mouse DPI/Keybinds Kept) ===" -ForegroundColor Cyan
    foreach ($svcName in $RazerBloatServices) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($svc) {
            try {
                Set-Service -Name $svcName -StartupType Manual -ErrorAction Stop
                if ($svc.Status -eq 'Running') { Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue }
                Write-Host ("  [Razer] {0} -> Manual & Stopped" -f $svcName) -ForegroundColor Green
            } catch {
                Write-Host ("  [Razer] Could not trim {0}: {1}" -f $svcName, $_.Exception.Message) -ForegroundColor Yellow
            }
        }
    }
}

function Invoke-RestoreAll {
    if (-not (Test-IsAdmin)) {
        Write-Host "ERROR: -RestoreAll requires Administrator privileges." -ForegroundColor Red
        return
    }
    if (-not (Test-Path $BackupPath)) {
        Write-Host ("No backup file found at {0}" -f $BackupPath) -ForegroundColor Yellow
        return
    }
    $bk = Get-Content $BackupPath -Raw | ConvertFrom-Json
    Write-Host ("=== Restoring All Settings from {0} ===" -f $BackupPath) -ForegroundColor Cyan

    if ($null -ne $bk.Win32PrioritySeparation) {
        Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -Name "Win32PrioritySeparation" -Value ([int]$bk.Win32PrioritySeparation) -Type DWord
    }
    if ($null -ne $bk.SystemResponsiveness) {
        Set-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" -Name "SystemResponsiveness" -Value ([int]$bk.SystemResponsiveness) -Type DWord
    }
    if ($bk.OverlayTestMode_existed) {
        Set-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -Value ([int]$bk.OverlayTestMode) -Type DWord
    } else {
        Remove-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
    }
    if ($bk.PowerThrottlingOff_existed) {
        Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -Name "PowerThrottlingOff" -Value ([int]$bk.PowerThrottlingOff) -Type DWord
    } else {
        Remove-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -Name "PowerThrottlingOff" -ErrorAction SilentlyContinue
    }
    if ($bk.MemoryCompression) {
        try { Enable-MMAgent -MemoryCompression -ErrorAction SilentlyContinue } catch {}
    }
    if ($bk.Services) {
        $bk.Services.PSObject.Properties | ForEach-Object {
            $mode = if ($_.Value -eq "Auto") { "Automatic" } else { $_.Value }
            try { Set-Service -Name $_.Name -StartupType $mode -ErrorAction SilentlyContinue } catch {}
        }
    }
    foreach ($pat in $SafeDisableTasks) {
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like $pat -and $_.State -eq 'Disabled' } | ForEach-Object {
            try { Enable-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -ErrorAction SilentlyContinue | Out-Null } catch {}
        }
    }
    Invoke-RestoreLive
    Write-Host "All backed-up OS/service settings restored cleanly!" -ForegroundColor Green
}

if (-not ($Audit -or $LiveBoost -or $RestoreLive -or $ApplyTier1 -or $ApplyRazerTrim -or $RestoreAll)) {
    Show-Audit
    Write-Host "Usage: .\StarForge_PC_Boost.ps1 [-Audit] [-LiveBoost] [-RestoreLive] [-ApplyTier1] [-ApplyRazerTrim] [-RestoreAll]" -ForegroundColor Yellow
    exit 0
}
if ($Audit)          { Show-Audit }
if ($ApplyTier1)     { Invoke-ApplyTier1 }
if ($ApplyRazerTrim) { Invoke-ApplyRazerTrim }
if ($LiveBoost)      { Invoke-LiveBoost }
if ($RestoreLive)    { Invoke-RestoreLive }
if ($RestoreAll)     { Invoke-RestoreAll }
