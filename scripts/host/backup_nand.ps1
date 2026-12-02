<#
.SYNOPSIS
    Full RAW NAND partition backup for REDONE RO01 (Allwinner H616) over root ADB.
.USAGE
    .\backup_nand.ps1 -Target 192.168.1.50:5555 -OutDir .\backup
#>
param(
    [string]$Target = $env:TVBOX_ADB,
    [string]$OutDir = ".\backup",
    [string]$AdbPath = $env:ADB_PATH
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($Target)) {
    throw "Specify -Target <IP:PORT> or set `$env:TVBOX_ADB (e.g. 192.168.1.50:5555)."
}

if ([string]::IsNullOrWhiteSpace($AdbPath)) {
    $cmd = Get-Command adb -ErrorAction SilentlyContinue
    if ($cmd) {
        $AdbPath = $cmd.Source
    } else {
        $defaultSdkAdb = Join-Path $env:LOCALAPPDATA "Android\Sdk\platform-tools\adb.exe"
        if (Test-Path $defaultSdkAdb) {
            $AdbPath = $defaultSdkAdb
        } else {
            throw "adb not found in PATH or `$env:LOCALAPPDATA\Android\Sdk\platform-tools\adb.exe. Pass -AdbPath."
        }
    }
}

$OutDir = [System.IO.Path]::GetFullPath($OutDir)
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$logFile = Join-Path $OutDir "backup_nand.log"
$sumsFile = Join-Path $OutDir "SHA256SUMS.txt"

function Write-Log([string]$msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "[$ts] $msg"
    Write-Output $line
    Add-Content -Path $logFile -Value $line -Encoding UTF8
}

function Ensure-AdbRoot {
    & $AdbPath connect $Target | Out-Null
    $idOut = (& $AdbPath -s $Target shell "id" 2>&1) -join " "
    if ($idOut -notmatch "uid=0\(root\)") {
        Write-Log "adbd is not root ($idOut). Running adb root..."
        & $AdbPath -s $Target root | Out-Null
        Start-Sleep -Seconds 3
        & $AdbPath connect $Target | Out-Null
        $idOut = (& $AdbPath -s $Target shell "id" 2>&1) -join " "
        if ($idOut -notmatch "uid=0\(root\)") {
            throw "Failed to switch adbd to root mode: $idOut"
        }
    }
    Write-Log "ADB connected as root: $idOut"
}

function Dump-Partition([string]$part) {
    $img = Join-Path $OutDir "$part.img"
    Write-Log "Dumping '$part' -> $img"

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $AdbPath
    $psi.Arguments = "-s $Target exec-out `"dd if=/dev/block/by-name/$part bs=1048576 2>/dev/null`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true

    $proc = [System.Diagnostics.Process]::Start($psi)
    $fs = [System.IO.File]::Create($img)
    try {
        $proc.StandardOutput.BaseStream.CopyTo($fs)
    }
    finally {
        $fs.Close()
    }
    $err = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    if ($proc.ExitCode -ne 0) {
        Write-Log "WARNING: adb exec-out exited $($proc.ExitCode) for $part. stderr=$err"
    }

    $localBytes = (Get-Item $img).Length
    $localHash = (Get-FileHash -Path $img -Algorithm SHA256).Hash.ToLower()

    $remoteRaw = (& $AdbPath -s $Target shell "sha256sum /dev/block/by-name/$part" 2>&1) -join " "
    $remoteHash = (($remoteRaw.Trim() -split '\s+')[0]).ToLower()
    if ($remoteHash -notmatch '^[0-9a-f]{64}$') {
        $remoteHash = "INVALID($remoteRaw)"
    }

    $status = if (($remoteHash -eq $localHash) -and ($localBytes -gt 0)) { "OK" } else { "MISMATCH" }
    Write-Log "[$status] $part.img bytes=$localBytes local=$localHash remote=$remoteHash"

    return [PSCustomObject]@{
        Status     = $status
        Partition  = $part
        FileName   = "$part.img"
        Bytes      = $localBytes
        LocalHash  = $localHash
        RemoteHash = $remoteHash
    }
}

"" | Set-Content -Path $logFile -Encoding UTF8
Write-Log "=== REDONE RO01 / H616 NAND Backup Start ==="
Ensure-AdbRoot

$parts = @(
    "bootloader", "env", "boot", "super", "misc", "recovery",
    "vbmeta", "vbmeta_system", "vbmeta_vendor", "metadata",
    "private", "frp", "empty", "media_data", "Reserve0"
)

$results = @()
foreach ($p in $parts) {
    $res = Dump-Partition $p
    if ($res.Status -ne "OK") {
        Write-Log "Retrying '$p' once after hash mismatch..."
        Ensure-AdbRoot
        $res = Dump-Partition $p
    }
    $results += $res
}

$sumLines = @()
foreach ($r in $results) {
    $sumLines += "$($r.Status)  $($r.FileName)  bytes=$($r.Bytes)  local=$($r.LocalHash)  remote=$($r.RemoteHash)"
}
$sumLines | Set-Content -Path $sumsFile -Encoding UTF8

$okCount = ($results | Where-Object { $_.Status -eq "OK" }).Count
Write-Log "=== BACKUP COMPLETE: $okCount / $($parts.Count) OK ==="
if ($okCount -ne $parts.Count) {
    exit 1
}
