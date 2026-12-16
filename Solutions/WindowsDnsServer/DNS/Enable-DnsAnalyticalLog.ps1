<#
.SYNOPSIS
    Enables and sizes the Windows DNS Server analytical log and sizes the audit log, so the
    Windows DNS Events via AMA connector and the audit DCR have data to collect.

.DESCRIPTION
    - Analytical log (Microsoft-Windows-DNSServer/Analytical): enabled, circular (overwrite oldest,
      so logging never stops when the file fills), default 1 GB.
    - Audit log (Microsoft-Windows-DNSServer/Audit): enabled (it is by default), default 256 MB.
    Idempotent: settings already correct are left alone. Use -WhatIf to preview.

.PARAMETER AnalyticalSizeMB
    Maximum analytical log size. Default 1024.

.PARAMETER AuditSizeMB
    Maximum audit log size. Default 256.

.EXAMPLE
    .\Enable-DnsAnalyticalLog.ps1 -WhatIf
    .\Enable-DnsAnalyticalLog.ps1
    Invoke-Command -ComputerName DNS01, DNS02 -FilePath .\Enable-DnsAnalyticalLog.ps1

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsDnsServer. Run as Administrator on each DNS server.
    Windows Server 2012 R2 needs the DNS logging hotfix (KB2956577) before the Analytical channel exists.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateRange(128, 16384)] [int] $AnalyticalSizeMB = 1024,
    [ValidateRange(32, 4096)]   [int] $AuditSizeMB = 256
)

$ErrorActionPreference = 'Stop'

if (-not (Get-Service DNS -ErrorAction SilentlyContinue)) {
    throw "The DNS Server service is not installed on $env:COMPUTERNAME."
}

function Set-DnsChannel {
    param([string] $Name, [int] $SizeMB, [bool] $Circular)
    try { $log = Get-WinEvent -ListLog $Name -ErrorAction Stop }
    catch { Write-Warning "$Name not found. On Windows Server 2012 R2 install KB2956577; otherwise check Get-WinEvent -ListLog *DNS*."; return }

    $wantBytes = [int64]$SizeMB * 1MB
    $changes = @()
    if (-not $log.IsEnabled) { $changes += 'enable' }
    if ($log.MaximumSizeInBytes -lt $wantBytes) { $changes += "size $SizeMB MB" }
    if ($Circular -and $log.LogMode -ne 'Circular') { $changes += 'circular' }

    if (-not $changes) { Write-Host "[ok]   $Name already enabled, $([math]::Round($log.MaximumSizeInBytes / 1MB)) MB, $($log.LogMode)"; return }

    if ($PSCmdlet.ShouldProcess($Name, ($changes -join ', '))) {
        # Analytic channels must be disabled before their settings can change
        if ($log.IsEnabled -and $log.LogType -eq 'Analytical') { $log.IsEnabled = $false; $log.SaveChanges() }
        $log = Get-WinEvent -ListLog $Name
        if ($log.MaximumSizeInBytes -lt $wantBytes) { $log.MaximumSizeInBytes = $wantBytes }
        if ($Circular) { $log.LogMode = 'Circular' }
        $log.IsEnabled = $true
        $log.SaveChanges()
        $log = Get-WinEvent -ListLog $Name
        Write-Host "[done] $Name enabled=$($log.IsEnabled), $([math]::Round($log.MaximumSizeInBytes / 1MB)) MB, $($log.LogMode)" -ForegroundColor Green
    }
}

Set-DnsChannel -Name 'Microsoft-Windows-DNSServer/Analytical' -SizeMB $AnalyticalSizeMB -Circular $true
Set-DnsChannel -Name 'Microsoft-Windows-DNSServer/Audit' -SizeMB $AuditSizeMB -Circular $true

Write-Host "`nDo not enable DNS debug logging (Dns.log) for Sentinel: the connector does not read it." -ForegroundColor Yellow
Write-Host 'Next: tag this server DnsServer=true in Azure Arc and run DCR/deploy-dns-dcr.sh.'
