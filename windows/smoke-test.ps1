<#
.SYNOPSIS
  Boot the prepared machine folder in QEMU on the PC to check that the firmware and
  disk image start Windows before copying ~30 GB to the iPhone/iPad.

.DESCRIPTION
  Emulates the app's virtual machine closely: EDK2 aarch64 firmware, NVMe disk, xHCI
  USB input. Runs under TCG (no hardware virtualization on x86 for an ARM64 guest),
  so boot is slow - reaching the Windows logo can take 10+ minutes.

.EXAMPLE
  .\windows\smoke-test.ps1 -MachineDir "E:\WindowsiOS-VM"
#>
[CmdletBinding()]
param(
    [string]$MachineDir,
    [int]$Seconds = 900,
    [int]$RamMB = 4096,
    [int]$Cpus = 4,
    [switch]$Headless
)

$ErrorActionPreference = 'Stop'

function Find-Tool([string]$Name) {
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $fallback = Join-Path 'C:\Program Files\qemu' "$Name.exe"
    if (Test-Path $fallback) { return $fallback }
    throw "$Name not found. Install QEMU (winget install SoftwareFreedomConservancy.QEMU)."
}

if (-not $MachineDir) { $MachineDir = Join-Path (Split-Path $PSScriptRoot -Parent) 'work' }

$qemu = Find-Tool 'qemu-system-aarch64'
foreach ($f in 'code.fd', 'vars.fd', 'windows11.img') {
    $p = Join-Path $MachineDir $f
    if (-not (Test-Path $p)) { throw "Missing $p" }
}

$qemuArgs = @(
    '-M', 'virt',
    '-cpu', 'cortex-a72',
    '-smp', "$Cpus",
    '-m', "$RamMB",
    '-pflash', (Join-Path $MachineDir 'code.fd'),
    '-pflash', (Join-Path $MachineDir 'vars.fd'),
    '-drive', "if=none,file=$((Join-Path $MachineDir 'windows11.img') -replace '\\','/'),id=hd0,format=raw",
    '-device', 'nvme,drive=hd0,serial=deadbeef',
    '-device', 'qemu-xhci',
    '-device', 'usb-tablet'
)
if ($Headless) {
    $qemuArgs += @('-display', 'none', '-serial', "file:$((Join-Path $MachineDir 'serial.log') -replace '\\','/')")
} else {
    $qemuArgs += @('-display', 'sdl')
}

# Start-Process joins arguments with spaces without quoting, so quote any that contain spaces.
$quoted = foreach ($a in $qemuArgs) { if ($a -match '\s') { '"' + $a + '"' } else { $a } }

Write-Host "Launching QEMU (TCG emulation, slow). Window closes in $Seconds seconds."
Write-Host "Watch for: EDK2 logo -> Windows boot spinner -> desktop."
$proc = Start-Process -FilePath $qemu -ArgumentList ($quoted -join ' ') -PassThru

$elapsed = 0
while (-not $proc.HasExited -and $elapsed -lt $Seconds) {
    Start-Sleep -Seconds 5
    $elapsed += 5
    if ($elapsed % 60 -eq 0) { Write-Host "  ... $elapsed s" }
}

if (-not $proc.HasExited) {
    Write-Host "Stopping QEMU after $elapsed s."
    Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
} else {
    Write-Host "QEMU exited on its own with code $($proc.ExitCode)."
}

if ($Headless) {
    $serial = Join-Path $MachineDir 'serial.log'
    if (Test-Path $serial) {
        Write-Host "`nLast serial output:"
        Get-Content $serial -Tail 40
    }
}
