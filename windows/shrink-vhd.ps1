<#
.SYNOPSIS
  Offline-shrink the Windows volume inside a mountable VHDX so the disk can be
  cut down to a phone-sized image. Run from an elevated PowerShell.

.NOTES
  Mount-DiskImage rejects sparse VHDX files, so pass a non-sparse copy.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Vhdx,
    [int]$TargetGB = 30
)

$ErrorActionPreference = 'Stop'
$report = Join-Path (Split-Path $Vhdx -Parent) 'shrink-report.txt'
Set-Content -Path $report -Value "shrink report $(Get-Date -Format o)"

function Write-Log([string]$m) {
    $line = "[$(Get-Date -Format HH:mm:ss)] $m"
    Write-Host $line
    Add-Content -Path $report -Value $line -Encoding utf8
}

$img = $null
try {
    Write-Log "Mounting $Vhdx"
    $img = Mount-DiskImage -ImagePath $Vhdx -PassThru
    Start-Sleep -Seconds 2
    $disk = $img | Get-Disk
    Write-Log ("Disk {0}: partition style {1}, size {2:N2} GB" -f $disk.Number, $disk.PartitionStyle, ($disk.Size / 1GB))

    $parts = Get-Partition -DiskNumber $disk.Number
    foreach ($p in $parts) {
        Write-Log ("Partition {0}: {1:N2} GB, type {2}, letter {3}" -f $p.PartitionNumber, ($p.Size / 1GB), $p.Type, $p.DriveLetter)
    }

    $target = $parts | Sort-Object Size -Descending | Select-Object -First 1
    if (-not $target.DriveLetter) {
        $free = 68..90 | ForEach-Object { [char]$_ } | Where-Object { -not (Get-Volume -DriveLetter $_ -ErrorAction SilentlyContinue) } | Select-Object -First 1
        Set-Partition -DiskNumber $disk.Number -PartitionNumber $target.PartitionNumber -NewDriveLetter $free
        $target = Get-Partition -DiskNumber $disk.Number -PartitionNumber $target.PartitionNumber
        Write-Log "Assigned drive letter $($target.DriveLetter)"
    }

    $root = "$($target.DriveLetter):\"
    foreach ($n in 'hiberfil.sys', 'pagefile.sys', 'swapfile.sys') {
        $p = Join-Path $root $n
        if (Test-Path -LiteralPath $p) {
            try {
                & attrib.exe -s -h -r $p | Out-Null
                & takeown.exe /f $p | Out-Null
                & icacls.exe $p /grant "$($env:USERNAME):F" | Out-Null
                Remove-Item -LiteralPath $p -Force
                Write-Log "Deleted $n"
            } catch {
                Write-Log "Could not delete $n : $($_.Exception.Message)"
            }
        }
    }

    $vol = Get-Volume -DriveLetter $target.DriveLetter
    Write-Log ("Volume before shrink: {0:N2} GB, {1:N2} GB free" -f ($vol.Size / 1GB), ($vol.SizeRemaining / 1GB))

    $want = [int64]$TargetGB * 1GB
    Write-Log "Shrinking volume to $TargetGB GB"
    Resize-Partition -DiskNumber $disk.Number -PartitionNumber $target.PartitionNumber -Size $want

    $after = Get-Partition -DiskNumber $disk.Number -PartitionNumber $target.PartitionNumber
    $va = Get-Volume -DriveLetter $target.DriveLetter
    Write-Log ("Partition now {0:N2} GB; volume {1:N2} GB with {2:N2} GB free" -f ($after.Size / 1GB), ($va.Size / 1GB), ($va.SizeRemaining / 1GB))
    Write-Log "SUCCESS"
} catch {
    Write-Log "ERROR: $($_.Exception.Message)"
} finally {
    if ($img) {
        Dismount-DiskImage -ImagePath $Vhdx | Out-Null
        Write-Log "Dismounted"
    }
}
