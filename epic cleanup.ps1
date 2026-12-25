# Epic Games Junk Cleaner
# Removes the legacy launcher under Program Files (x86)\Epic Games and leftover legacy traces.
# Does not delete the installed launcher in %LOCALAPPDATA%\Epic Games\Launcher
# or Epic Online Services under %LOCALAPPDATA%\Epic Games\Epic Online Services.
# If a file is still in use, Epic is closed and that delete is retried.
# Writes epic.log next to this script (overwritten each run, newest lines first).
# Closes on any key.

param(
    [switch]$WhatIf
)

$ErrorActionPreference = 'Continue'

$deletedItems = [System.Collections.Generic.List[object]]::new()
$failedItems  = [System.Collections.Generic.List[object]]::new()
$totalFreed   = 0.0
$script:LogPath = $null
$script:PendingLog = ''
$script:LockSweepDone = $false

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Initialize-Log {
    $dir = $null
    if ($PSScriptRoot) {
        $dir = $PSScriptRoot
    } elseif ($PSCommandPath) {
        $dir = Split-Path -Parent $PSCommandPath
    } else {
        $dir = (Get-Location).Path
    }
    $script:LogPath = Join-Path $dir 'epic.log'
    try {
        [System.IO.File]::WriteAllText($script:LogPath, '')
    } catch {
        $script:LogPath = $null
        Write-Host "Could not write epic.log in ${dir}: $($_.Exception.Message)" -ForegroundColor Red
    }
}

function Add-LogEntry {
    param([AllowEmptyString()][string]$Text = '')
    if (-not $script:LogPath) { return }
    $lines = @($Text -split "`r`n|`n|`r", -1)
    if ($lines.Count -eq 0) { $lines = @('') }
    $stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $rendered = "[$stamp] $($lines[0])"
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $rendered += "`r`n         $($lines[$i])"
    }
    $rendered += "`r`n"
    try {
        $existing = ''
        if (Test-Path -LiteralPath $script:LogPath) {
            $existing = [System.IO.File]::ReadAllText($script:LogPath)
        }
        [System.IO.File]::WriteAllText($script:LogPath, $rendered + $existing)
    } catch {}
}

function Write-Out {
    param(
        [AllowEmptyString()][string]$Message = '',
        [string]$Color = '',
        [switch]$NoNewline
    )
    if ($NoNewline) {
        if ($Color) { Write-Host $Message -ForegroundColor $Color -NoNewline }
        else { Write-Host $Message -NoNewline }
        $script:PendingLog += $Message
        return
    }
    $full = $script:PendingLog + $Message
    $script:PendingLog = ''
    if ($Color) { Write-Host $Message -ForegroundColor $Color }
    else { Write-Host $Message }
    Add-LogEntry $full
}

function Write-OutBlock {
    param([AllowEmptyString()][string]$Text = '')
    $clean = $Text.Trim()
    if ($clean) { Write-Host $clean }
    Add-LogEntry $clean
}

function Wait-AnyKey {
    param([string]$Prompt = "`nPress any key to close...")
    Write-Out $Prompt DarkGray
    try {
        if ($Host.Name -eq 'ConsoleHost') {
            $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
            return
        }
    } catch {}
    try {
        $null = [Console]::ReadKey($true)
    } catch {
        Read-Host "Press Enter to close" | Out-Null
    }
}

function Get-TreeSizeBytes {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0L }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return 0L }
    if (-not $item.PSIsContainer) { return [int64]$item.Length }
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
        Measure-Object -Property Length -Sum).Sum
    if ($null -eq $sum) { return 0L }
    return [int64]$sum
}

function Test-ProtectedPath {
    param([string]$Path)
    if (-not $Path) { return $false }
    $full = [System.IO.Path]::GetFullPath($Path)
    $localEpic = [System.IO.Path]::GetFullPath((Join-Path $env:LOCALAPPDATA 'Epic Games'))
    if ($full.Equals($localEpic, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    foreach ($name in @('Launcher', 'Epic Online Services')) {
        $rootFull = [System.IO.Path]::GetFullPath((Join-Path $localEpic $name))
        if ($full.Equals($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        $prefix = $rootFull.TrimEnd('\') + '\'
        if ($full.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Add-Result {
    param(
        [string]$Description,
        [string]$Path,
        [double]$SizeMB,
        [string]$Action
    )
    $script:deletedItems.Add([PSCustomObject]@{
        Description = $Description
        Path        = $Path
        SizeMB      = $SizeMB
        Action      = $Action
    }) | Out-Null
}

function Stop-EpicProcesses {
    param([string]$Reason = 'Closing Epic')

    Write-Out "  $Reason" DarkYellow

    $nameRx = '^(?i)(EpicGamesLauncher|EpicWebHelper|UnrealCEFSubProcess|EpicGamesUpdater|EpicGamesLauncherSetup|EOSOverlayRenderer|EpicOnlineServicesHost|EpicOnlineServicesUserHelper|EpicOnlineServicesInstallHelper)(\.exe)?$'
    $needles = @(
        '\Epic Games\Launcher\',
        '\Program Files (x86)\Epic Games\',
        '\com.epicgames.eglv2\',
        '\com.epicgames.launcher\',
        '\EpicOnlineServices\',
        '\Epic Games\Epic Online Services\',
        '\Epic Games\EOSOverlay\'
    )

    $ids = New-Object 'System.Collections.Generic.HashSet[int]'
    $rows = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    foreach ($row in $rows) {
        if (-not $row -or $row.ProcessId -eq $PID) { continue }
        $name = [string]$row.Name
        if ($name -match $nameRx) {
            [void]$ids.Add([int]$row.ProcessId)
            continue
        }
        $blob = (([string]$row.ExecutablePath) + ' ' + ([string]$row.CommandLine)).Replace('/', '\')
        foreach ($needle in $needles) {
            if ($blob.IndexOf($needle, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                [void]$ids.Add([int]$row.ProcessId)
                break
            }
        }
    }

    if ($ids.Count -eq 0) {
        Write-Out '  No Epic processes were running.' DarkGray
    } else {
        foreach ($procId in @($ids)) {
            $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
            $label = if ($proc) { $proc.ProcessName } else { 'pid' }
            Write-Out "  Stopping $label ($procId)" DarkYellow
            if (-not $WhatIf) {
                Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
            }
        }
        if (-not $WhatIf) { Start-Sleep -Milliseconds 700 }
    }

    foreach ($svcName in @('EpicOnlineServices', 'EpicGamesUpdater')) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if (-not $svc -or $svc.Status -eq 'Stopped') { continue }
        Write-Out "  Stopping service $svcName" DarkYellow
        if (-not $WhatIf) {
            Stop-Service -Name $svcName -Force -ErrorAction SilentlyContinue
        }
    }
}

function Close-EpicForLock {
    param([string]$Description)
    if ($WhatIf) { return }
    if ($script:LockSweepDone) { return }
    $script:LockSweepDone = $true
    Stop-EpicProcesses -Reason "File still in use ($Description). Closing Epic."
}

function Remove-Tree {
    param([string]$Path)
    $removed = $false
    $err = ''
    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        $removed = $true
    } catch {
        $err = $_.Exception.Message
        Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue |
            ForEach-Object { try { $_.Attributes = 'Normal' } catch {} }
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            $removed = $true
            $err = ''
        } catch {
            $err = $_.Exception.Message
        }
    }
    return [PSCustomObject]@{ Removed = $removed; Error = $err }
}

function Remove-Junk {
    param(
        [string]$Path,
        [string]$Description,
        [switch]$Recreate
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Out "  [skip] $Description (not found)" DarkGray
        return
    }

    if (Test-ProtectedPath $Path) {
        Write-Out "  [keep] $Description (installed launcher or Epic Online Services)" DarkGray
        return
    }

    $before = Get-TreeSizeBytes $Path
    $sizeMB = [math]::Round(($before / 1MB), 2)
    $hasChildren = $null -ne (Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue | Select-Object -First 1)
    if ($before -le 0 -and -not $hasChildren) {
        Write-Out "  [skip] $Description (empty)" DarkGray
        if (-not $WhatIf) {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        }
        return
    }

    Write-Out "  [clean] $Description ($sizeMB MB)" Yellow

    if ($WhatIf) {
        $script:totalFreed += $sizeMB
        Add-Result -Description $Description -Path $Path -SizeMB $sizeMB -Action 'Would delete'
        return
    }

    $attempt = Remove-Tree -Path $Path
    $stillThere = Test-Path -LiteralPath $Path
    if ($stillThere -and (Get-TreeSizeBytes $Path) -gt 0) {
        $why = if ($attempt.Error) { $attempt.Error } else { 'file in use' }
        Write-Out "  [lock] $Description ($why)" Yellow
        Close-EpicForLock -Description $Description
        $attempt = Remove-Tree -Path $Path
    }

    $after = 0L
    if (Test-Path -LiteralPath $Path) {
        $after = Get-TreeSizeBytes $Path
    }

    $freed = [math]::Max(0, $before - $after)
    $freedMB = [math]::Round(($freed / 1MB), 2)

    if ($after -le 0 -or -not (Test-Path -LiteralPath $Path)) {
        $script:totalFreed += $freedMB
        Add-Result -Description $Description -Path $Path -SizeMB $freedMB -Action 'Deleted'
        if ($Recreate) {
            New-Item -ItemType Directory -Path $Path -Force | Out-Null
        }
        return
    }

    if ($freed -gt 0) {
        $script:totalFreed += $freedMB
        Add-Result -Description $Description -Path $Path -SizeMB $freedMB -Action 'Partial'
    }
    $leftMB = [math]::Round(($after / 1MB), 2)
    $script:failedItems.Add([PSCustomObject]@{
        Description = $Description
        Path        = $Path
        LeftMB      = $leftMB
    }) | Out-Null
    $detail = if ($attempt.Error) { $attempt.Error } else { 'access denied or file in use' }
    Write-Out "  [fail] $Description still has $leftMB MB ($detail)" Red
}

function Remove-LegacyShortcuts {
    $roots = @(
        "$env:ProgramData\Microsoft\Windows\Start Menu",
        "$env:APPDATA\Microsoft\Windows\Start Menu",
        [Environment]::GetFolderPath('Desktop'),
        [Environment]::GetFolderPath('CommonDesktopDirectory')
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique

    $shell = $null
    try { $shell = New-Object -ComObject WScript.Shell } catch { return }

    foreach ($root in $roots) {
        $links = Get-ChildItem -LiteralPath $root -Filter *.lnk -Recurse -Force -ErrorAction SilentlyContinue
        foreach ($link in $links) {
            $target = ''
            try { $target = $shell.CreateShortcut($link.FullName).TargetPath } catch { continue }
            if ($target -match '(?i)\\Program Files \(x86\)\\Epic Games\\') {
                Remove-Junk -Path $link.FullName -Description "Shortcut: $($link.Name)"
            }
        }
    }
}

function Remove-EmptyLegacyRoot {
    $root = 'C:\Program Files (x86)\Epic Games'
    if (-not (Test-Path -LiteralPath $root)) { return }
    $left = Get-ChildItem -LiteralPath $root -Force -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($left) { return }
    Write-Out "  [clean] Empty legacy root $root" Yellow
    if ($WhatIf) {
        Add-Result -Description 'Empty legacy install root' -Path $root -SizeMB 0 -Action 'Would delete'
        return
    }
    try {
        Remove-Item -LiteralPath $root -Force -ErrorAction Stop
        Add-Result -Description 'Empty legacy install root' -Path $root -SizeMB 0 -Action 'Deleted'
    } catch {
        Write-Out "  [fail] Could not remove empty root $root ($($_.Exception.Message))" Red
    }
}

# Relaunch elevated when this file is executed without admin. Pasted scripts cannot relaunch themselves.
if (-not $WhatIf -and -not (Test-IsAdmin)) {
    if ($PSCommandPath) {
        Write-Host "Administrator rights are required to delete the legacy launcher. Relaunching elevated..." -ForegroundColor Yellow
        $argLine = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
        try {
            Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argLine -ErrorAction Stop | Out-Null
        } catch {
            Write-Host "Elevation was cancelled or failed: $($_.Exception.Message)" -ForegroundColor Red
            Wait-AnyKey
        }
        return
    }
    Write-Host "Not running as Administrator. Program Files cleanup will fail until you reopen PowerShell with Run as administrator." -ForegroundColor Red
}

Initialize-Log

Write-Out "`n=== Epic Games Junk Cleaner ===" Cyan
Write-Out "This deletes the legacy Program Files (x86) launcher and leftover traces." Yellow
Write-Out "It does not touch %LOCALAPPDATA%\Epic Games\Launcher, Epic Online Services, or 64-bit game installs."
if ($script:LogPath) {
    Write-Out "Log: $($script:LogPath) (newest entries at the top)" DarkGray
}
Write-Out ''

Write-Out "`n[0] Closing launcher processes" Green
Stop-EpicProcesses -Reason 'Closing Epic before cleanup'

# ── 1. Redesigned launcher caches (com.epicgames.eglv2) ────────────────────
Write-Out "`n[1] com.epicgames.eglv2 (redesigned launcher caches)" Green
$eglv2 = Join-Path $env:LOCALAPPDATA 'com.epicgames.eglv2'

$targets = @(
    @{ Path = "$eglv2\EBWebView\Default\Cache";         Desc = 'WebView2 HTTP Cache' }
    @{ Path = "$eglv2\EBWebView\Default\Code Cache";    Desc = 'WebView2 Code Cache' }
    @{ Path = "$eglv2\EBWebView\component_crx_cache";   Desc = 'WebView2 component cache' }
    @{ Path = "$eglv2\EBWebView\Crashpad\reports";      Desc = 'Crashpad dump reports' }
    @{ Path = "$eglv2\EBWebView\BrowserMetrics";        Desc = 'BrowserMetrics' }
    @{ Path = "$eglv2\EBWebView\GraphiteDawnCache";     Desc = 'GraphiteDawnCache' }
    @{ Path = "$eglv2\EBWebView\GrShaderCache";         Desc = 'GrShaderCache' }
    @{ Path = "$eglv2\EBWebView\ShaderCache";           Desc = 'ShaderCache' }
    @{ Path = "$eglv2\EBWebView\CertificateRevocation"; Desc = 'CertificateRevocation' }
    @{ Path = "$eglv2\logs";                            Desc = 'Launcher logs' }
    @{ Path = "$eglv2\cache";                           Desc = 'Launcher cache folder' }
    @{ Path = "$eglv2\update-splash";                   Desc = 'Update splash / leftover updater' }
    @{ Path = "$eglv2\import-scan";                     Desc = 'Import-scan temporary data' }
)

foreach ($t in $targets) {
    Remove-Junk -Path $t.Path -Description $t.Desc -Recreate
}

# ── 2. EOS overlay browser cache only. Never the Epic Online Services install. ─
Write-Out "`n[2] EOS overlay browser cache" Green
$epicLocal = Join-Path $env:LOCALAPPDATA 'Epic Games'

Remove-Junk -Path "$epicLocal\eosoverlay\browsercache" -Description 'EOS Overlay browser cache' -Recreate

$progData = 'C:\ProgramData\Epic\EpicOnlineServices'
foreach ($dir in @(
    "$progData\EOSInstaller\Logs",
    "$progData\EpicOnlineServicesHost\Logs",
    "$progData\InstallHelper\Logs",
    "$progData\MainService\Logs"
)) {
    Remove-Junk -Path $dir -Description "EOS logs: $dir" -Recreate
}

# ── 3. Legacy launcher and traces (always) ─────────────────────────────────
Write-Out "`n[3] Legacy launcher and traces" Magenta

Remove-Junk -Path 'C:\Program Files (x86)\Epic Games\launcher' -Description 'Legacy Epic Games Launcher'
Remove-EmptyLegacyRoot

$traces = @(
    @{ Path = (Join-Path $env:LOCALAPPDATA 'EpicGamesLauncher');           Desc = 'Legacy user data (EpicGamesLauncher)' }
    @{ Path = (Join-Path $env:LOCALAPPDATA 'Epic Games\EpicGamesLauncher'); Desc = 'Legacy EpicGamesLauncher user folder' }
    @{ Path = (Join-Path $env:APPDATA 'EpicGamesLauncher');                  Desc = 'Legacy roaming EpicGamesLauncher' }
    @{ Path = 'C:\ProgramData\Epic\EpicGamesLauncher';                       Desc = 'Legacy ProgramData EpicGamesLauncher' }
    @{ Path = 'C:\ProgramData\Epic\UnrealEngineLauncher';                    Desc = 'Legacy UnrealEngineLauncher data' }
)

foreach ($t in $traces) {
    Remove-Junk -Path $t.Path -Description $t.Desc
}

Remove-LegacyShortcuts

# ── Report ─────────────────────────────────────────────────────────────────
Write-Out "`n=== Cleanup Report ===" Cyan

if ($deletedItems.Count -eq 0 -and $failedItems.Count -eq 0) {
    Write-Out "Nothing was found to clean." Yellow
} elseif ($deletedItems.Count -gt 0) {
    $table = $deletedItems | Format-Table -AutoSize Description, @{ Label = 'Size (MB)'; Expression = { '{0:N2}' -f $_.SizeMB } }, Action | Out-String
    Write-OutBlock $table
    $verb = if ($WhatIf) { 'that would be' } else { 'regained' }
    Write-Out "Total space ${verb}: " -NoNewline
    Write-Out ("{0:N2} MB" -f $totalFreed) Green
}

if ($failedItems.Count -gt 0) {
    Write-Out "`nCould not fully remove:" Red
    $failTable = $failedItems | Format-Table -AutoSize Description, @{ Label = 'Left (MB)'; Expression = { '{0:N2}' -f $_.LeftMB } }, Path | Out-String
    Write-OutBlock $failTable
    if (-not (Test-IsAdmin)) {
        Write-Out "Re-run this script from an elevated PowerShell window." Yellow
    } else {
        Write-Out "Epic was closed, but a file is still locked." Yellow
    }
}

if (-not $WhatIf -and $deletedItems.Count -gt 0) {
    Write-Out "`nRelaunch the Epic Games Launcher. Caches will rebuild as needed." Gray
}

Wait-AnyKey
