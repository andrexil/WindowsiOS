<#
.SYNOPSIS
  Turn a Windows 11 ARM64 VHDX (e.g. the Microsoft Insider Preview image) into the
  three files the Windows iOS app imports: code.fd, vars.fd, windows11.img.

.EXAMPLE
  .\windows\prepare-vhd.ps1 -Vhdx "E:\Downloads\Win11_ARM64.vhdx" -OutputDir "E:\WindowsiOS-VM"

.NOTES
  Needs QEMU for Windows on PATH or in C:\Program Files\qemu (winget install
  SoftwareFreedomConservancy.QEMU). Writes a full-size raw image on NTFS; allow
  at least the disk's virtual size in free space.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Vhdx,

    [string]$OutputDir,

    [int]$DiskSizeGB = 32,

    [switch]$SkipResize,

    [switch]$Inspect
)

$ErrorActionPreference = 'Stop'

function Find-Tool([string]$Name) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $fallback = Join-Path 'C:\Program Files\qemu' "$Name.exe"
    if (Test-Path $fallback) { return $fallback }
    throw "$Name not found. Install QEMU (winget install SoftwareFreedomConservancy.QEMU) or add it to PATH."
}

$qemuImg = Find-Tool 'qemu-img'
$qemuDir = Split-Path $qemuImg
$share = Join-Path $qemuDir 'share'

if (-not (Test-Path $Vhdx)) { throw "VHDX not found: $Vhdx" }
if (-not $OutputDir) { $OutputDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'work' }
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

$rawPath = Join-Path $OutputDir 'windows11.img'
$codePath = Join-Path $OutputDir 'code.fd'
$varsPath = Join-Path $OutputDir 'vars.fd'

Write-Host "QEMU tools:  $qemuImg"
Write-Host "Input VHDX:  $Vhdx"
Write-Host "Output dir:  $OutputDir"
Write-Host

# --- Source facts -----------------------------------------------------------
$info = (& $qemuImg info --output=json $Vhdx | Out-String | ConvertFrom-Json)
if ($LASTEXITCODE -ne 0) { throw "qemu-img info failed." }
$virtualBytes = [int64]$info.'virtual-size'
$actualBytes = if ($info.'actual-size') { [int64]$info.'actual-size' } else { 0 }
Write-Host ("Source virtual size : {0:N1} GB" -f ($virtualBytes / 1GB))
Write-Host ("Source file size    : {0:N1} GB" -f ((Get-Item $Vhdx).Length / 1GB))

$targetBytes = $virtualBytes
if (-not $SkipResize) {
    $targetBytes = [int64]$DiskSizeGB * 1GB
    if ($virtualBytes -gt $targetBytes) {
        Write-Host "Source disk is larger than ${DiskSizeGB} GB; leaving the size alone (no shrinking)." -ForegroundColor Yellow
        $targetBytes = $virtualBytes
    }
}

# --- Free-space check -------------------------------------------------------
$resolvedOut = (Resolve-Path $OutputDir).Path
$root = [System.IO.Path]::GetPathRoot($resolvedOut)
$vol = Get-Volume -DriveLetter $root.Substring(0, 1)
$free = $vol.SizeRemaining
$need = $targetBytes + 512MB
Write-Host ("Free space on target: {0:N1} GB (converted image needs about {1:N1} GB)" -f ($free / 1GB), ($need / 1GB))
if ($free -lt $need) {
    throw "Not enough free space in $OutputDir. Free at least $([math]::Round(($need - $free) / 1GB, 1)) GB more, or pass -OutputDir on another drive."
}

# --- Optional partition inspection (needs elevation) ------------------------
if ($Inspect) {
    try {
        $mounted = Mount-DiskImage -ImagePath $Vhdx -PassThru
        $disk = $mounted | Get-Disk
        Write-Host "`nPartitions on the VHDX:"
        Get-Partition -DiskNumber $disk.Number | Format-Table PartitionNumber, Offset, Size, Type -AutoSize | Out-String | Write-Host
        if (-not (Get-Partition -DiskNumber $disk.Number | Where-Object Type -eq 'System')) {
            Write-Warning "No 'System' (EFI) partition found. This may not be a UEFI-bootable image."
        }
    } catch {
        Write-Warning "Inspect skipped (Mount-DiskImage needs an elevated shell): $($_.Exception.Message)"
    } finally {
        if ($mounted) { Dismount-DiskImage -ImagePath $Vhdx -ErrorAction SilentlyContinue | Out-Null }
    }
}

# --- Convert ----------------------------------------------------------------
if (Test-Path $rawPath) {
    Write-Host "`nRemoving existing $rawPath"
    Remove-Item $rawPath -Force
}
Write-Host "`nConverting VHDX -> raw image (this takes a few minutes)..."
& $qemuImg convert -p -f vhdx -O raw $Vhdx $rawPath
if ($LASTEXITCODE -ne 0) { throw "qemu-img convert failed." }

$rawInfo = (& $qemuImg info --output=json $rawPath | Out-String | ConvertFrom-Json)
$rawVirtual = [int64]$rawInfo.'virtual-size'
if (-not $SkipResize -and $rawVirtual -lt $targetBytes) {
    Write-Host "Resizing image to $DiskSizeGB GB"
    & $qemuImg resize -f raw $rawPath "${DiskSizeGB}G"
    if ($LASTEXITCODE -ne 0) { throw "qemu-img resize failed." }
}

# --- Firmware ---------------------------------------------------------------
$codeSrc = Join-Path $share 'edk2-aarch64-code.fd'
$varsSrc = Join-Path $share 'edk2-arm-vars.fd'
if (-not (Test-Path $codeSrc) -or -not (Test-Path $varsSrc)) {
    throw "EDK2 firmware not found in $share. Reinstall QEMU."
}
Copy-Item $codeSrc $codePath -Force
Copy-Item $varsSrc $varsPath -Force

# --- Summary ----------------------------------------------------------------
Write-Host "`nDone. Machine folder:"
Get-ChildItem $OutputDir | Select-Object Name, @{n = 'GB'; e = { [math]::Round($_.Length / 1GB, 2) } } | Format-Table -AutoSize | Out-String | Write-Host

Write-Host @"
Next steps:
  1. Copy code.fd, vars.fd and windows11.img to the device:
     Files app -> On My iPhone/iPad -> Windows iOS -> Machines\Win11
     (or use 'Import Windows Folder' in the app and pick this folder).
  2. Optional: verify it boots first with .\windows\smoke-test.ps1 -MachineDir "$OutputDir"
     Boot under emulation is slow on an Intel PC; a few minutes to the Windows logo is normal.
"@
