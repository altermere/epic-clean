# Epic Games Junk Cleaner
# Always removes the legacy launcher (Program Files (x86)\Epic Games) and its leftover traces,
# plus regeneratable caches, logs, and crash dumps from the redesigned launcher.
# Reports what was actually deleted and how much space was regained.
# Closes on any key.

param(
    [switch]$WhatIf,
    [switch]$Force
)

$ErrorActionPreference = 'Continue'

$deletedItems = [System.Collections.Generic.List[object]]::new()
$failedItems  = [System.Collections.Generic.List[object]]::new()
$totalFreed   = 0.0

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Wait-AnyKey {
    param([string]$Prompt = "`nPress any key to close...")
    Write-Host $Prompt -ForegroundColor DarkGray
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

function Remove-Junk {
    param(
        [string]$Path,
        [string]$Description,
        [switch]$Recreate
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Host "  [skip] $Description (not found)" -ForegroundColor DarkGray
        return
    }

    $before = Get-TreeSizeBytes $Path
    $sizeMB = [math]::Round(($before / 1MB), 2)
    if ($before -le 0 -and -not (Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)) {
        Write-Host "  [skip] $Description (empty)" -ForegroundColor DarkGray
        if (-not $WhatIf) {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        }
        return
    }

    Write-Host "  [clean] $Description ($sizeMB MB)" -ForegroundColor Yellow

    if ($WhatIf) {
        $script:totalFreed += $sizeMB
        Add-Result -Description $Description -Path $Path -SizeMB $sizeMB -Action 'Would delete'
        return
    }

    try {
        Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
    } catch {
        # Clear read-only / hidden and retry once
        Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue |
            ForEach-Object { $_.Attributes = 'Normal' }
        try {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        } catch {
            # fall through to leftover measurement
        }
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
    Write-Host "  [fail] $Description still has $leftMB MB (access denied or file in use)" -ForegroundColor Red
}

function Stop-LauncherProcesses {
    $names = @(
        'EpicGamesLauncher',
        'EpicWebHelper',
        'UnrealCEFSubProcess',
        'EpicGamesUpdater',
        'EpicGamesLauncherSetup'
    )
    foreach ($name in $names) {
        $procs = Get-Process -Name $name -ErrorAction SilentlyContinue
        if (-not $procs) { continue }
        Write-Host "  Stopping $name..." -ForegroundColor DarkYellow
        if (-not $WhatIf) {
            $procs | Stop-Process -Force -ErrorAction SilentlyContinue
        }
    }
    if (-not $WhatIf) { Start-Sleep -Milliseconds 400 }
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
    $left = Get-ChildItem -LiteralPath $root -Force -ErrorAction SilentlyContinue
    if ($left) { return }
    Write-Host "  [clean] Empty legacy root $root" -ForegroundColor Yellow
    if ($WhatIf) {
        Add-Result -Description 'Empty legacy install root' -Path $root -SizeMB 0 -Action 'Would delete'
        return
    }
    try {
        Remove-Item -LiteralPath $root -Force -ErrorAction Stop
        Add-Result -Description 'Empty legacy install root' -Path $root -SizeMB 0 -Action 'Deleted'
    } catch {
        Write-Host "  [fail] Could not remove empty root $root" -ForegroundColor Red
    }
}

# Relaunch elevated when this file is executed without admin. Pasted scripts cannot relaunch themselves.
if (-not $WhatIf -and -not (Test-IsAdmin)) {
    if ($PSCommandPath) {
        Write-Host "Administrator rights are required to delete the legacy launcher. Relaunching elevated..." -ForegroundColor Yellow
        $argLine = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
        if ($Force) { $argLine += ' -Force' }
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

Write-Host "`n=== Epic Games Junk Cleaner ===" -ForegroundColor Cyan
Write-Host "This always deletes the legacy launcher and leftover traces." -ForegroundColor Yellow
Write-Host "It does not touch C:\Program Files\Epic Games (64-bit game installs) or your user game library.`n"

if (-not $Force -and -not $WhatIf) {
    $confirm = Read-Host "Proceed with cleanup? (Y/N)"
    if ($confirm -notmatch '^[Yy]') {
        Write-Host "`nCancelled." -ForegroundColor Yellow
        Wait-AnyKey
        return
    }
}

Write-Host "`n[0] Closing launcher processes" -ForegroundColor Green
Stop-LauncherProcesses

# ── 1. Redesigned launcher caches (com.epicgames.eglv2) ────────────────────
Write-Host "`n[1] com.epicgames.eglv2 (redesigned launcher caches)" -ForegroundColor Green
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

# ── 2. EOS overlay cache and service logs ──────────────────────────────────
Write-Host "`n[2] EOS overlay cache and service logs" -ForegroundColor Green
$epicLocal = Join-Path $env:LOCALAPPDATA 'Epic Games'

Remove-Junk -Path "$epicLocal\eosoverlay\browsercache" -Description 'EOS Overlay browser cache' -Recreate
Remove-Junk -Path "$epicLocal\epic online services\mainservice\logs" -Description 'EOS MainService logs' -Recreate
Remove-Junk -Path "$epicLocal\epic online services\installhelper\logs" -Description 'EOS InstallHelper logs' -Recreate
Remove-Junk -Path "$epicLocal\epic online services\epiconlineserviceshost\logs" -Description 'EOS Host logs' -Recreate
Remove-Junk -Path "$epicLocal\epic online services\bootstrapper\logs" -Description 'EOS Bootstrapper logs' -Recreate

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
Write-Host "`n[3] Legacy launcher and traces" -ForegroundColor Magenta

Remove-Junk -Path 'C:\Program Files (x86)\Epic Games\launcher' -Description 'Legacy Epic Games Launcher'
Remove-EmptyLegacyRoot

$traces = @(
    @{ Path = (Join-Path $env:LOCALAPPDATA 'EpicGamesLauncher');              Desc = 'Legacy user data (EpicGamesLauncher)' }
    @{ Path = (Join-Path $env:LOCALAPPDATA 'Epic Games\Launcher');             Desc = 'Legacy local Launcher folder' }
    @{ Path = (Join-Path $env:LOCALAPPDATA 'Epic Games\EpicGamesLauncher');    Desc = 'Legacy EpicGamesLauncher user folder' }
    @{ Path = (Join-Path $env:APPDATA 'EpicGamesLauncher');                     Desc = 'Legacy roaming EpicGamesLauncher' }
    @{ Path = 'C:\ProgramData\Epic\EpicGamesLauncher';                          Desc = 'Legacy ProgramData EpicGamesLauncher' }
    @{ Path = 'C:\ProgramData\Epic\UnrealEngineLauncher';                       Desc = 'Legacy UnrealEngineLauncher data' }
)

foreach ($t in $traces) {
    Remove-Junk -Path $t.Path -Description $t.Desc
}

Remove-LegacyShortcuts

# ── Report ─────────────────────────────────────────────────────────────────
Write-Host "`n=== Cleanup Report ===" -ForegroundColor Cyan

if ($deletedItems.Count -eq 0 -and $failedItems.Count -eq 0) {
    Write-Host "Nothing was found to clean." -ForegroundColor Yellow
} elseif ($deletedItems.Count -gt 0) {
    $deletedItems | Format-Table -AutoSize Description, @{ Label = 'Size (MB)'; Expression = { '{0:N2}' -f $_.SizeMB } }, Action
    Write-Host "Total space $($(if ($WhatIf) { 'that would be' } else { 'regained' })): " -NoNewline
    Write-Host ("{0:N2} MB" -f $totalFreed) -ForegroundColor Green
}

if ($failedItems.Count -gt 0) {
    Write-Host "`nCould not fully remove:" -ForegroundColor Red
    $failedItems | Format-Table -AutoSize Description, @{ Label = 'Left (MB)'; Expression = { '{0:N2}' -f $_.LeftMB } }, Path
    if (-not (Test-IsAdmin)) {
        Write-Host "Re-run this script from an elevated PowerShell window." -ForegroundColor Yellow
    } else {
        Write-Host "A file is still in use. Close Epic games and run the script again." -ForegroundColor Yellow
    }
}

if (-not $WhatIf -and $deletedItems.Count -gt 0) {
    Write-Host "`nRelaunch the Epic Games Launcher. Caches will rebuild as needed." -ForegroundColor Gray
}

Wait-AnyKey
