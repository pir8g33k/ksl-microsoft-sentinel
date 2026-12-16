<#
.SYNOPSIS
    Audits remote syslog settings on every ESXi host. Read-only.

.DESCRIPTION
    Reports Syslog.global.logHost, the outbound syslog firewall ruleset and SSH
    service state for each host, and flags hosts that do not point at the
    expected collector. Useful as a weekly drift check: ESXi upgrades and host
    rebuilds can reset these settings.

.EXAMPLE
    ./Get-EsxiSyslogStatus.ps1 -VCenter vcenter-01.example.com -ExpectedLogHost "tcp://10.10.10.50:514"
#>
param(
    [Parameter(Mandatory)] [string] $VCenter,
    [Parameter(Mandatory)] [string] $ExpectedLogHost
)

if (-not $global:DefaultVIServer -or $global:DefaultVIServer.Name -ne $VCenter) {
    Connect-VIServer -Server $VCenter | Out-Null
}

Get-VMHost | Where-Object { $_.ConnectionState -in 'Connected', 'Maintenance' } | ForEach-Object {
    $logHost = (Get-AdvancedSetting -Entity $_ -Name 'Syslog.global.logHost').Value
    $fw      = (Get-VMHostFirewallException -VMHost $_ -Name 'syslog').Enabled
    $ssh     = (Get-VMHostService -VMHost $_ | Where-Object Key -eq 'TSM-SSH').Running
    [pscustomobject]@{
        Host         = $_.Name
        Version      = "$($_.Version) build $($_.Build)"
        LogHost      = $logHost
        FirewallOut  = $fw
        SshRunning   = $ssh
        Compliant    = ($logHost -eq $ExpectedLogHost) -and $fw
    }
} | Sort-Object Compliant, Host | Format-Table -AutoSize
