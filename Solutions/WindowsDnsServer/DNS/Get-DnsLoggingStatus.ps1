<#
.SYNOPSIS
    Reports the DNS logging and security-relevant configuration of a Windows DNS server.

.DESCRIPTION
    Read-only. Shows the analytical and audit log settings, the AMA DNS extension, query load,
    zones with zone transfer and dynamic update settings, forwarders, and whether wildcard or
    WPAD records exist. Run it before onboarding and when a server stops sending query logs.

.EXAMPLE
    .\Get-DnsLoggingStatus.ps1
    Invoke-Command -ComputerName DNS01, DNS02 -FilePath .\Get-DnsLoggingStatus.ps1

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsDnsServer. Run as Administrator.
#>
[CmdletBinding()]
param()

function Section($t) { Write-Host "`n=== $t ===" -ForegroundColor Cyan }

Section 'DNS event logs'
Get-WinEvent -ListLog 'Microsoft-Windows-DNSServer/*' -ErrorAction SilentlyContinue |
    Select-Object LogName, IsEnabled, LogMode, @{ n = 'MaxMB'; e = { [math]::Round($_.MaximumSizeInBytes / 1MB) } }, RecordCount |
    Format-Table -AutoSize
$ana = Get-WinEvent -ListLog 'Microsoft-Windows-DNSServer/Analytical' -ErrorAction SilentlyContinue
if (-not $ana) { Write-Warning 'Analytical channel missing (Windows Server 2012 R2 without KB2956577?)' }
elseif (-not $ana.IsEnabled) { Write-Warning 'Analytical log is DISABLED: the Windows DNS Events via AMA connector will receive nothing. Run Enable-DnsAnalyticalLog.ps1.' }
elseif ($ana.LogMode -ne 'Circular') { Write-Warning 'Analytical log is not circular: logging stops when the file is full.' }

Section 'Azure Monitor Agent and DNS extension'
Get-ChildItem 'C:\Packages\Plugins' -Directory -ErrorAction SilentlyContinue |
    Where-Object Name -match 'AzureMonitorWindowsAgent|Dns' | Select-Object -ExpandProperty Name
foreach ($p in 'MonAgentHost', 'MonAgentCore') {
    '{0,-14} {1}' -f $p, $(if (Get-Process $p -ErrorAction SilentlyContinue) { 'running' } else { 'not running' })
}

Section 'Query load'
try {
    $s = Get-DnsServerStatistics -ErrorAction Stop
    $up = (Get-Date) - $s.TimeStatistics.ServerStartTime
    $q = $s.QueryStatistics.TotalQueries
    '{0:N0} queries since {1} (about {2:N0} queries per second on average)' -f $q, $s.TimeStatistics.ServerStartTime, ($q / [math]::Max($up.TotalSeconds, 1))
} catch { Write-Warning "Get-DnsServerStatistics failed: $($_.Exception.Message)" }

Section 'Zones: transfers and dynamic updates'
Get-DnsServerZone -ErrorAction SilentlyContinue | Where-Object { -not $_.IsAutoCreated -and $_.ZoneName -ne 'TrustAnchors' } |
    Select-Object ZoneName, ZoneType, IsDsIntegrated, DynamicUpdate, SecureSecondaries | Format-Table -AutoSize
$open = Get-DnsServerZone -ErrorAction SilentlyContinue | Where-Object { $_.SecureSecondaries -eq 'TransferAnyServer' }
if ($open) { Write-Warning "Zone transfers allowed to ANY server: $($open.ZoneName -join ', ')" }
$nonsecure = Get-DnsServerZone -ErrorAction SilentlyContinue | Where-Object { $_.DynamicUpdate -eq 'NonsecureAndSecure' }
if ($nonsecure) { Write-Warning "Nonsecure dynamic updates allowed: $($nonsecure.ZoneName -join ', ')" }

Section 'Forwarders'
Get-DnsServerForwarder -ErrorAction SilentlyContinue | Select-Object IPAddress, UseRootHint, Timeout | Format-List

Section 'Wildcard, WPAD and ISATAP records'
foreach ($z in Get-DnsServerZone -ErrorAction SilentlyContinue | Where-Object { $_.ZoneType -eq 'Primary' -and -not $_.IsReverseLookupZone -and -not $_.IsAutoCreated }) {
    foreach ($n in '*', 'wpad', 'isatap') {
        $r = Get-DnsServerResourceRecord -ZoneName $z.ZoneName -Name $n -ErrorAction SilentlyContinue
        if ($r) { Write-Warning "$($z.ZoneName): record '$n' exists ($($r.RecordType -join ', ')). Confirm it is intended." }
    }
}
Write-Host 'Done.'
