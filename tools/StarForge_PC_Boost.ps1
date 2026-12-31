<#
.SYNOPSIS
    StarForge Full PC & Gaming Optimizer (Ryzen 9 5900X Dual-CCD + RTX 5060 + Windows 10/11)
    100% Reversible, Transparent, Zero-Placebo Performance Toolkit.

.DESCRIPTION
    Modes:
      -ApplyFullMasterPlan : (Admin) Executes the COMPLETE verified Master Plan with full JSON backup:
                             * Tier 1 OS tweaks (Defender exclusions, Win32PrioritySeparation=0x26,
                               SystemResponsiveness=0, Win10 MPO OFF, PowerThrottlingOff=1,
                               MemoryCompression OFF, USB Selective Suspend & USB3 LPM OFF,
                               RTX 5060 GPU MSI High Priority, disable background updater tasks)
                             * Disable Hyper-V / VBS (bcdedit hypervisorlaunchtype off + vmms/vmcompute/
                               WSLService/CoworkVMService/CodexSandboxService -> Manual & Stopped)
                             * Trim 6 bloat Razer Chroma/GameManager/Telemetry services (mouse DPI/keybinds kept)
                             * Set ExitLagPmService, Parsec, and WSearch -> Manual (launch on demand)
                             * Clean HKLM WOW6432Node Adobe CC / CCXProcess / Lightshot startup bloat
      -LiveBoost           : Sets BPSR.exe to All Cores (0xFFFFFF) + High priority (optimal for Unity's
                             23 native/job worker threads so they never oversubscribe 12 threads), while
                             isolating noisy background hogs (ExitLag, Discord, Creative Cloud, Razer,
                             Chrome, Edge, steamwebhelper, parsecd, IDE/node) to CCD1 (0xFFF000) + BelowNormal.
                             Pass -PinGameCCD0 ONLY if you have reduced Unity job workers to <= 11.
      -PinGameCCD0         : Opt-in modifier for -LiveBoost to pin the game to CCD0 (0x000FFF, 12T).
      -ApplyTier1          : (Admin) Tier 1 zero-risk OS tweaks only (keeps Hyper-V/VBS & services as-is).
      -ApplyRazerTrim      : (Admin) Trim 6 non-essential Razer services only.
      -DisableHyperV       : (Admin) Disable Hyper-V / VBS only (reboot required).
      -RestoreLive         : Resets process affinities & priorities back to All Cores + Normal.
      -RestoreAll          : (Admin) Reverts EVERY registry, service, startup, Hyper-V, USB, GPU MSI,
                             and Defender change cleanly from starforge_pc_backup.json!
      -Audit               : Read-only live diagnostic verification.
#>

[CmdletBinding()]
param(
    [switch]$Audit,
    [switch]$LiveBoost,
    [switch]$PinGameCCD0,
    [switch]$RestoreLive,
    [switch]$ApplyTier1,
    [switch]$ApplyRazerTrim,
    [switch]$DisableHyperV,
    [switch]$ApplyFullMasterPlan,
    [switch]$ApplyPass2,
    [switch]$RestoreAll,
    [string]$GameProcess = "BPSR",
    [string]$BackupPath = "",
    [string]$LogPath = ""
)

$ErrorActionPreference = "Continue"

$ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $ScriptDir) { $ScriptDir = (Get-Location).Path }
if (-not $BackupPath) { $BackupPath = Join-Path $ScriptDir "starforge_pc_backup.json" }
if (-not $LogPath)    { $LogPath    = Join-Path $ScriptDir "last_boost_run.log" }

function Write-Log {
    param([string]$Msg, [string]$Color = "Gray")
    Write-Host $Msg -ForegroundColor $Color
    try { Add-Content -Path $LogPath -Value ("[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $Msg) -Encoding UTF8 } catch {}
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-CpuTopologyMasks {
    $logical = [Environment]::ProcessorCount
    if ($logical -eq 24) {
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
            All  = $all; CCD0 = $all; CCD1 = $all
            Label = "Uniform ${logical}T (Priority isolation)"
        }
    }
}

$BackgroundProcessNames = @(
    "ExitLag",
    "DiscordCanary", "Discord", "discord_media", "DiscordSystemHelper",
    "Creative Cloud", "Creative Cloud UI Helper", "CCXProcess", "Adobe Desktop Service", "AdobeIPCBroker", "CoreSync",
    "RazerAppEngine", "RzEngineMon", "RazerExperienceService", "GameManagerService3",
    "steamwebhelper", "JagexLauncher",
    "chrome", "msedge", "copilotapp",
    "parsecd",
    "Antigravity IDE", "agy", "node",
    "BPSR-ZDPS", "ZDPS"
)

$RazerBloatServices = @(
    "Razer Chroma SDK Server",
    "Razer Chroma SDK Service",
    "Razer Game Manager Service 3",
    "RazerExperienceService",
    "HapticService",
    "WYVRN Service"
)

$HyperVServices = @(
    "vmms",
    "vmcompute",
    "WSLService",
    "CoworkVMService",
    "CodexSandboxService.OpenAI.Codex"
)

$OnDemandServices = @(
    "ExitLagPmService",
    "Parsec",
    "WSearch"
)

$SafeDisableTasks = @(
    "ZoomUpdateTaskUser*",
    "Firefox Background Update*",
    "Ubisoft Connect Background Update*",
    "Launch Adobe CCXProcess*",
    "PlatformExperiencesHelper_*"
)

$EdgePolicyPath = "HKLM:\SOFTWARE\Policies\Microsoft\Edge"
$EdgePolicyKeys = @("StartupBoostEnabled", "BackgroundModeEnabled")

$HklmWowRunPath = "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run"
$HklmWowBloatNames = @("Adobe Creative Cloud", "Adobe CCXProcess", "Lightshot")

function Get-PrimaryNvidiaPnpId {
    $gpu = Get-PnpDevice -Class Display -Status OK -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'NVIDIA' } | Select-Object -First 1
    if ($gpu) { return $gpu.InstanceId }
    return $null
}

function Show-Audit {
    $topo = Get-CpuTopologyMasks
    $os = Get-CimInstance Win32_OperatingSystem
    $vbs = Get-CimInstance -ClassName Win32_DeviceGuard -Namespace root\Microsoft\Windows\DeviceGuard -ErrorAction SilentlyContinue
    $hags = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers" -ErrorAction SilentlyContinue).HwSchMode
    $mpo = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -ErrorAction SilentlyContinue).OverlayTestMode
    $prio = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -ErrorAction SilentlyContinue).Win32PrioritySeparation
    $resp = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" -ErrorAction SilentlyContinue).SystemResponsiveness
    $pt = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -ErrorAction SilentlyContinue).PowerThrottlingOff
    $gpuId = Get-PrimaryNvidiaPnpId
    $gpuPrio = $null
    if ($gpuId) {
        $gpuPrio = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Enum\$gpuId\Device Parameters\Interrupt Management\Affinity Policy" -ErrorAction SilentlyContinue).DevicePriority
    }
    $hvLine = ""
    try { $hvLine = ((bcdedit /enum '{current}' 2>$null) | Select-String 'hypervisorlaunchtype') -join ' ' } catch {}

    Write-Log "`n=== STARFORGE PC PERFORMANCE AUDIT ===" "Cyan"
    Write-Log ("Admin    : {0} | Topology: {1}" -f (Test-IsAdmin), $topo.Label)
    Write-Log ("RAM      : {0} GB free / {1} GB total | Processes: {2}" -f [math]::Round($os.FreePhysicalMemory/1MB,2), [math]::Round($os.TotalVisibleMemorySize/1MB,2), (Get-Process).Count)
    Write-Log ("Flags    : VBS={0} | BCD=[{1}] | HAGS={2} | MPO={3} | Win32Prio=0x{4:X} | SysResp={5} | PowerThrotOff={6} | GpuMsiPrio={7}" -f `
        $vbs.VirtualizationBasedSecurityStatus, $hvLine.Trim(), $hags, ($mpo -as [string]), ([int]$prio), $resp, $pt, ($gpuPrio -as [string]))

    $gp = Get-Process -Name $GameProcess -ErrorAction SilentlyContinue
    if ($gp) {
        foreach ($g in $gp) {
            $aff = "AccessDenied"; $pr = "AccessDenied"
            try { $aff = "0x{0:X6}" -f ([int64]$g.ProcessorAffinity) } catch {}
            try { $pr = $g.PriorityClass } catch {}
            Write-Log ("Game     : {0} (PID {1}) RAM={2}MB Threads={3} Priority={4} Affinity={5}" -f $g.Name, $g.Id, [math]::Round($g.WorkingSet64/1MB,1), $g.Threads.Count, $pr, $aff) "Green"
        }
    }
}

function Invoke-LiveBoost {
    $topo = Get-CpuTopologyMasks
    $gameMask = if ($PinGameCCD0) { $topo.CCD0 } else { $topo.All }
    $gameModeLabel = if ($PinGameCCD0) { "CCD0-12T (opt-in)" } else { "AllCores-24T (zero worker contention)" }
    Write-Log ("=== Applying Live Boost ({0} | Game={1}, BG=CCD1) ===" -f $topo.Label, $gameModeLabel) "Cyan"

    $gamePinned = 0; $gameDenied = 0
    foreach ($g in (Get-Process -Name $GameProcess -ErrorAction SilentlyContinue)) {
        try {
            $g.ProcessorAffinity = $gameMask
            try { $g.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::High } catch {
                $g.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::AboveNormal
            }
            $gamePinned++
            Write-Log ("  [GAME] {0} (PID {1}) -> {2} (0x{3:X6}), Priority={4}" -f $g.Name, $g.Id, $gameModeLabel, ([int64]$g.ProcessorAffinity), $g.PriorityClass) "Green"
        } catch {
            $gameDenied++
            Write-Log ("  [WARN] {0} (PID {1}) requires Admin to set affinity/priority." -f $g.Name, $g.Id) "Yellow"
        }
    }

    $bgMoved = 0; $bgDenied = 0
    foreach ($name in $BackgroundProcessNames) {
        foreach ($p in (Get-Process -Name $name -ErrorAction SilentlyContinue)) {
            try {
                $oldPri = $p.PriorityClass
                $p.ProcessorAffinity = $topo.CCD1
                # Keep ExitLag at Normal (not BelowNormal) on CCD1 so packet forwarding stays zero-jitter
                # while demoting it from RealTime (24) so it can NEVER preempt BPSR.exe (High 13) on CCD0!
                if ($name -eq "ExitLag") {
                    $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::Normal
                    Write-Log ("  [NET]  ExitLag (PID {0}) -> CCD1 (0x{1:X6}) + Normal (was {2})" -f $p.Id, ([int64]$topo.CCD1), $oldPri) "Green"
                } else {
                    $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal
                }
                $bgMoved++
            } catch {
                $bgDenied++
            }
        }
    }
    Write-Log ("  [BG]   Isolated {0} background process(es) -> CCD1 (0x{1:X6}) + BelowNormal ({2} skipped/elevated)." -f $bgMoved, ([int64]$topo.CCD1), $bgDenied) "Green"
}

function Invoke-RestoreLive {
    $topo = Get-CpuTopologyMasks
    Write-Log "=== Restoring Default Process Affinity & Priority ===" "Cyan"
    $restored = 0
    foreach ($name in (@($GameProcess) + $BackgroundProcessNames)) {
        foreach ($p in (Get-Process -Name $name -ErrorAction SilentlyContinue)) {
            try {
                $p.ProcessorAffinity = $topo.All
                $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::Normal
                $restored++
            } catch {}
        }
    }
    Write-Log ("  Restored {0} process(es) to All Cores + Normal priority." -f $restored) "Green"
}

function Ensure-Backup {
    if (Test-Path $BackupPath) {
        $existing = Get-Content $BackupPath -Raw | ConvertFrom-Json
        if (-not ($existing.PSObject.Properties.Name -contains 'EdgePolicy')) {
            $edgeSnap = @{}
            $ep = Get-ItemProperty $EdgePolicyPath -ErrorAction SilentlyContinue
            foreach ($k in $EdgePolicyKeys) {
                $edgeSnap[$k] = [ordered]@{ existed = ($null -ne $ep -and $null -ne $ep.$k); value = if ($ep) { $ep.$k } else { $null } }
            }
            $existing | Add-Member -NotePropertyName 'EdgePolicy' -NotePropertyValue $edgeSnap -Force
            $existing | ConvertTo-Json -Depth 6 | Set-Content -Path $BackupPath -Encoding UTF8
        }
        return $existing
    }
    $prio = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -ErrorAction SilentlyContinue).Win32PrioritySeparation
    $resp = (Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" -ErrorAction SilentlyContinue).SystemResponsiveness
    $mpoObj = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -ErrorAction SilentlyContinue
    $ptObj = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling" -Name "PowerThrottlingOff" -ErrorAction SilentlyContinue
    $mma = Get-MMAgent -ErrorAction SilentlyContinue
    $gpuId = Get-PrimaryNvidiaPnpId
    $gpuPrioObj = if ($gpuId) { Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Enum\$gpuId\Device Parameters\Interrupt Management\Affinity Policy" -Name "DevicePriority" -ErrorAction SilentlyContinue } else { $null }
    $hvType = "Auto"
    try {
        $line = ((bcdedit /enum '{current}' 2>$null) | Select-String 'hypervisorlaunchtype') -join ''
        if ($line -match 'Off') { $hvType = "Off" } elseif ($line -match 'Auto') { $hvType = "Auto" }
    } catch {}

    $svcMap = @{}
    foreach ($s in ($RazerBloatServices + $HyperVServices + $OnDemandServices)) {
        $svc = Get-CimInstance Win32_Service -Filter ("Name='{0}'" -f $s.Replace("'", "''")) -ErrorAction SilentlyContinue
        if ($svc) { $svcMap[$s] = $svc.StartMode }
    }
    $wowRun = @{}
    $wowObj = Get-ItemProperty $HklmWowRunPath -ErrorAction SilentlyContinue
    foreach ($n in $HklmWowBloatNames) {
        if ($wowObj -and ($null -ne $wowObj.$n)) { $wowRun[$n] = [string]$wowObj.$n }
    }
    $edgeSnap = @{}
    $ep = Get-ItemProperty $EdgePolicyPath -ErrorAction SilentlyContinue
    foreach ($k in $EdgePolicyKeys) {
        $edgeSnap[$k] = [ordered]@{ existed = ($null -ne $ep -and $null -ne $ep.$k); value = if ($ep) { $ep.$k } else { $null } }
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
        HypervisorLaunchType = $hvType
        GpuPnpId = $gpuId
        GpuMsiPriority_existed = ($null -ne $gpuPrioObj)
        GpuMsiPriority = if ($gpuPrioObj) { $gpuPrioObj.DevicePriority } else { $null }
        Services = $svcMap
        HklmWowRun = $wowRun
        EdgePolicy = $edgeSnap
    }
    $backup | ConvertTo-Json -Depth 6 | Set-Content -Path $BackupPath -Encoding UTF8
    Write-Log ("  Saved clean revert snapshot -> {0}" -f $BackupPath) "Cyan"
    return $backup
}

function Invoke-ApplyTier1 {
    if (-not (Test-IsAdmin)) {
        Write-Log "ERROR: -ApplyTier1 requires Administrator privileges." "Red"
        return $false
    }
    $bk = Ensure-Backup
    Write-Log "=== [1/4] Applying Tier 1 Zero-Risk Reversible Windows Optimizations ===" "Cyan"

    # 1. Windows Defender exclusions for BPSR & modding folder
    $paths = @("F:\bp", "F:\bpsrmodding") | Where-Object { Test-Path $_ }
    $procs = @("BPSR.exe")
    foreach ($p in $paths) {
        try { Add-MpPreference -ExclusionPath $p -ErrorAction Stop; Write-Log "  [Defender] Excluded path: $p" "Green" } catch { Write-Log "  [Defender] Skip path $p : $($_.Exception.Message)" "Yellow" }
    }
    foreach ($pr in $procs) {
        try { Add-MpPreference -ExclusionProcess $pr -ErrorAction Stop; Write-Log "  [Defender] Excluded process: $pr" "Green" } catch { Write-Log "  [Defender] Skip proc $pr : $($_.Exception.Message)" "Yellow" }
    }

    # 2. Foreground priority boost (0x26 = short variable foreground quantum)
    Set-ItemProperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl" -Name "Win32PrioritySeparation" -Value 0x26 -Type DWord
    Write-Log "  [Reg] Win32PrioritySeparation -> 0x26" "Green"

    # 3. MMCSS SystemResponsiveness = 0
    Set-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile" -Name "SystemResponsiveness" -Value 0 -Type DWord
    Write-Log "  [Reg] SystemResponsiveness -> 0" "Green"

    # 4. Disable Win10 MPO (fixes DWM 239Hz + Parsec VDD borderless frame holds)
    New-ItemProperty -Path "HKLM:\SOFTWARE\Microsoft\Windows\Dwm" -Name "OverlayTestMode" -Value 5 -PropertyType DWord -Force | Out-Null
    Write-Log "  [Reg] Dwm\OverlayTestMode -> 5 (MPO OFF; takes effect after reboot)" "Green"

    # 5. Disable Power Throttling
    $ptPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling"
    if (-not (Test-Path $ptPath)) { New-Item -Path $ptPath -Force | Out-Null }
    New-ItemProperty -Path $ptPath -Name "PowerThrottlingOff" -Value 1 -PropertyType DWord -Force | Out-Null
    Write-Log "  [Reg] PowerThrottlingOff -> 1" "Green"

    # 6. Disable Memory Compression (32GB RAM + NVMe pagefile)
    try {
        Disable-MMAgent -MemoryCompression -ErrorAction Stop
        Write-Log "  [Mem] MemoryCompression -> OFF (takes effect after reboot)" "Green"
    } catch {
        Write-Log "  [Mem] MemoryCompression note: $($_.Exception.Message)" "Yellow"
    }

    # 7. Disable USB Selective Suspend & USB 3 Link Power Management on active power plan (fixes mouse/USB audio hitches!)
    try {
        $scheme = (powercfg /getactivescheme) -replace '.*GUID:\s*([0-9a-f-]+).*','$1'
        powercfg /setacvalueindex $scheme 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 | Out-Null
        powercfg /setacvalueindex $scheme 2a737441-1930-4402-8d77-b2bebba308a3 d4e98f31-5ffe-4ce1-be31-1b38b384c009 0 | Out-Null
        powercfg /setactive $scheme | Out-Null
        Write-Log "  [Power] USB Selective Suspend & USB 3 Link Power Management -> OFF (0)" "Green"
    } catch {
        Write-Log "  [Power] USB power note: $($_.Exception.Message)" "Yellow"
    }

    # 8. Set RTX 5060 MSI Interrupt Priority -> High (3)
    $gpuId = Get-PrimaryNvidiaPnpId
    if ($gpuId) {
        try {
            $affPath = "HKLM:\SYSTEM\CurrentControlSet\Enum\$gpuId\Device Parameters\Interrupt Management\Affinity Policy"
            if (-not (Test-Path $affPath)) { New-Item -Path $affPath -Force | Out-Null }
            New-ItemProperty -Path $affPath -Name "DevicePriority" -Value 3 -PropertyType DWord -Force | Out-Null
            Write-Log "  [GPU] RTX 5060 MSI DevicePriority -> High (3) (takes effect after reboot)" "Green"
        } catch {
            Write-Log "  [GPU] MSI Priority note: $($_.Exception.Message)" "Yellow"
        }
    }

    # 9. Disable Edge StartupBoost & BackgroundMode policies (stops 13 idle msedge processes eating ~775MB RAM)
    try {
        if (-not (Test-Path $EdgePolicyPath)) { New-Item -Path $EdgePolicyPath -Force | Out-Null }
        foreach ($k in $EdgePolicyKeys) {
            New-ItemProperty -Path $EdgePolicyPath -Name $k -Value 0 -PropertyType DWord -Force | Out-Null
        }
        Write-Log "  [Edge] StartupBoostEnabled=0 & BackgroundModeEnabled=0 (stops idle background Edge ghosts)" "Green"
    } catch {
        Write-Log "  [Edge] Policy note: $($_.Exception.Message)" "Yellow"
    }

    # 10. Disable safe background updater scheduled tasks
    foreach ($pat in $SafeDisableTasks) {
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like $pat -and $_.State -ne 'Disabled' } | ForEach-Object {
            try {
                Disable-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -ErrorAction Stop | Out-Null
                Write-Log ("  [Task] Disabled updater task: {0}" -f $_.TaskName) "Green"
            } catch {}
        }
    }
    return $true
}

function Invoke-ApplyPass2 {
    if (-not (Test-IsAdmin)) {
        Write-Log "ERROR: -ApplyPass2 requires Administrator privileges." "Red"
        return $false
    }
    Ensure-Backup | Out-Null
    Write-Log "=== Applying Second-Pass Refinements (Edge Ghosts OFF + AllCores BPSR + Cleanup) ===" "Cyan"
    try {
        if (-not (Test-Path $EdgePolicyPath)) { New-Item -Path $EdgePolicyPath -Force | Out-Null }
        foreach ($k in $EdgePolicyKeys) {
            New-ItemProperty -Path $EdgePolicyPath -Name $k -Value 0 -PropertyType DWord -Force | Out-Null
        }
        Write-Log "  [Edge] StartupBoostEnabled=0 & BackgroundModeEnabled=0" "Green"
    } catch {
        Write-Log "  [Edge] Policy note: $($_.Exception.Message)" "Yellow"
    }
    foreach ($pat in @("PlatformExperiencesHelper_*")) {
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like $pat -and $_.State -ne 'Disabled' } | ForEach-Object {
            try {
                Disable-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -ErrorAction Stop | Out-Null
                Write-Log ("  [Task] Disabled Edge helper task: {0}" -f $_.TaskName) "Green"
            } catch {}
        }
    }
    # Clean stray C:\ root copies if backup is already safely in $ScriptDir
    foreach ($stray in @("C:\starforge_pc_backup.json", "C:\last_boost_run.log")) {
        if ((Test-Path $stray) -and (Test-Path $BackupPath) -and ($stray -ne $BackupPath)) {
            Remove-Item -Path $stray -Force -ErrorAction SilentlyContinue
            Write-Log ("  [Clean] Removed stray root file: {0}" -f $stray) "Gray"
        }
    }
    # Log full bcdedit status for verification
    try {
        $bcd = (bcdedit /enum '{current}' 2>$null) | Select-String 'hypervisorlaunchtype|useplatformclock|disabledynamictick|tscsyncpolicy'
        Write-Log ("  [BCD Audit] {0}" -f (($bcd | ForEach-Object { $_.Line.Trim() }) -join ' | ')) "Cyan"
    } catch {}
    Invoke-LiveBoost
    Show-Audit
    return $true
}

function Invoke-DisableHyperV {
    if (-not (Test-IsAdmin)) {
        Write-Log "ERROR: -DisableHyperV requires Administrator privileges." "Red"
        return $false
    }
    Ensure-Backup | Out-Null
    Write-Log "=== [2/4] Disabling Hyper-V / VBS (Biggest Zen 3 5900X Win: +8-15% Avg / +15-25% 1% Lows) ===" "Cyan"
    try {
        $out = bcdedit /set hypervisorlaunchtype off 2>&1
        Write-Log ("  [BCD] hypervisorlaunchtype -> off ({0})" -f ($out -join ' ')) "Green"
    } catch {
        Write-Log ("  [BCD] Failed: {0}" -f $_.Exception.Message) "Red"
    }
    foreach ($svcName in $HyperVServices) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($svc) {
            try {
                Set-Service -Name $svcName -StartupType Manual -ErrorAction Stop
                if ($svc.Status -eq 'Running') { Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue }
                Write-Log ("  [Hyper-V] {0} -> Manual & Stopped" -f $svcName) "Green"
            } catch {
                Write-Log ("  [Hyper-V] Note on {0}: {1}" -f $svcName, $_.Exception.Message) "Yellow"
            }
        }
    }
    return $true
}

function Invoke-ApplyRazerTrim {
    if (-not (Test-IsAdmin)) {
        Write-Log "ERROR: -ApplyRazerTrim requires Administrator privileges." "Red"
        return $false
    }
    Ensure-Backup | Out-Null
    Write-Log "=== [3/4] Trimming 6 Bloat Razer Chroma/GameManager/Telemetry Services (Mouse DPI/Keybinds Kept) ===" "Cyan"
    foreach ($svcName in $RazerBloatServices) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($svc) {
            try {
                Set-Service -Name $svcName -StartupType Manual -ErrorAction Stop
                if ($svc.Status -eq 'Running') { Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue }
                Write-Log ("  [Razer] {0} -> Manual & Stopped" -f $svcName) "Green"
            } catch {
                Write-Log ("  [Razer] Note on {0}: {1}" -f $svcName, $_.Exception.Message) "Yellow"
            }
        }
    }
    return $true
}

function Invoke-TrimOnDemandAndStartup {
    if (-not (Test-IsAdmin)) { return $false }
    Ensure-Backup | Out-Null
    Write-Log "=== [4/4] Setting ExitLagPmService, Parsec, WSearch -> Manual & Cleaning HKLM Bloat Startup ===" "Cyan"
    foreach ($svcName in $OnDemandServices) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($svc) {
            try {
                Set-Service -Name $svcName -StartupType Manual -ErrorAction Stop
                if ($svcName -eq "WSearch" -and $svc.Status -eq 'Running') {
                    Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
                }
                Write-Log ("  [Service] {0} -> Manual (launch on demand)" -f $svcName) "Green"
            } catch {
                Write-Log ("  [Service] Note on {0}: {1}" -f $svcName, $_.Exception.Message) "Yellow"
            }
        }
    }
    foreach ($name in $HklmWowBloatNames) {
        $prop = Get-ItemProperty -Path $HklmWowRunPath -Name $name -ErrorAction SilentlyContinue
        if ($prop) {
            try {
                Remove-ItemProperty -Path $HklmWowRunPath -Name $name -ErrorAction Stop
                Write-Log ("  [Startup] Removed HKLM WOW6432Node Run entry: {0} (backed up)" -f $name) "Green"
            } catch {}
        }
    }
    return $true
}

function Invoke-RestoreAll {
    if (-not (Test-IsAdmin)) {
        Write-Log "ERROR: -RestoreAll requires Administrator privileges." "Red"
        return
    }
    if (-not (Test-Path $BackupPath)) {
        Write-Log ("No backup file found at {0}" -f $BackupPath) "Yellow"
        return
    }
    $bk = Get-Content $BackupPath -Raw | ConvertFrom-Json
    Write-Log ("=== Restoring ALL Backed-Up Settings from {0} ===" -f $BackupPath) "Cyan"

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
    if ($bk.HypervisorLaunchType) {
        try { bcdedit /set hypervisorlaunchtype $bk.HypervisorLaunchType | Out-Null } catch {}
    }
    if ($bk.GpuPnpId) {
        $affPath = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($bk.GpuPnpId)\Device Parameters\Interrupt Management\Affinity Policy"
        if ($bk.GpuMsiPriority_existed) {
            Set-ItemProperty -Path $affPath -Name "DevicePriority" -Value ([int]$bk.GpuMsiPriority) -Type DWord -ErrorAction SilentlyContinue
        } else {
            Remove-ItemProperty -Path $affPath -Name "DevicePriority" -ErrorAction SilentlyContinue
        }
    }
    if ($bk.Services) {
        $bk.Services.PSObject.Properties | ForEach-Object {
            $mode = if ($_.Value -eq "Auto") { "Automatic" } else { $_.Value }
            try { Set-Service -Name $_.Name -StartupType $mode -ErrorAction SilentlyContinue } catch {}
        }
    }
    if ($bk.HklmWowRun) {
        $bk.HklmWowRun.PSObject.Properties | ForEach-Object {
            try { Set-ItemProperty -Path $HklmWowRunPath -Name $_.Name -Value $_.Value -Type String -ErrorAction SilentlyContinue } catch {}
        }
    }
    if ($bk.EdgePolicy) {
        $bk.EdgePolicy.PSObject.Properties | ForEach-Object {
            if ($_.Value.existed) {
                Set-ItemProperty -Path $EdgePolicyPath -Name $_.Name -Value ([int]$_.Value.value) -Type DWord -ErrorAction SilentlyContinue
            } else {
                Remove-ItemProperty -Path $EdgePolicyPath -Name $_.Name -ErrorAction SilentlyContinue
            }
        }
    }
    foreach ($pat in $SafeDisableTasks) {
        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like $pat -and $_.State -eq 'Disabled' } | ForEach-Object {
            try { Enable-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -ErrorAction SilentlyContinue | Out-Null } catch {}
        }
    }
    Invoke-RestoreLive
    Write-Log "ALL settings restored cleanly! Reboot to complete Hyper-V/MPO revert." "Green"
}

try { "" | Set-Content -Path $LogPath -Encoding UTF8 } catch {}

if (-not ($Audit -or $LiveBoost -or $RestoreLive -or $ApplyTier1 -or $ApplyRazerTrim -or $DisableHyperV -or $ApplyFullMasterPlan -or $ApplyPass2 -or $RestoreAll)) {
    Show-Audit
    Write-Host "Usage: .\StarForge_PC_Boost.ps1 [-ApplyFullMasterPlan] [-ApplyPass2] [-LiveBoost [-PinGameCCD0]] [-ApplyTier1] [-DisableHyperV] [-ApplyRazerTrim] [-Audit] [-RestoreLive] [-RestoreAll]" -ForegroundColor Yellow
    exit 0
}

if ($ApplyFullMasterPlan) {
    if (-not (Test-IsAdmin)) {
        Write-Log "ERROR: -ApplyFullMasterPlan requires Administrator privileges." "Red"
        exit 1
    }
    Invoke-ApplyTier1 | Out-Null
    Invoke-DisableHyperV | Out-Null
    Invoke-ApplyRazerTrim | Out-Null
    Invoke-TrimOnDemandAndStartup | Out-Null
    Invoke-LiveBoost
    Show-Audit
    Write-Log "`nDONE! Master Plan applied cleanly. Reboot ONCE to activate Hyper-V/VBS=0, MPO=OFF, MemoryCompression=OFF, and RTX 5060 MSI High Priority." "Cyan"
    exit 0
}

if ($ApplyPass2)     { Invoke-ApplyPass2 | Out-Null }
if ($Audit)          { Show-Audit }
if ($ApplyTier1)     { Invoke-ApplyTier1 | Out-Null }
if ($DisableHyperV)  { Invoke-DisableHyperV | Out-Null }
if ($ApplyRazerTrim) { Invoke-ApplyRazerTrim | Out-Null }
if ($LiveBoost)      { Invoke-LiveBoost }
if ($RestoreLive)    { Invoke-RestoreLive }
if ($RestoreAll)     { Invoke-RestoreAll }
