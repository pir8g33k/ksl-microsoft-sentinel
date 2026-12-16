<#
.SYNOPSIS
    Configures remote syslog on every ESXi host in vCenter (or a cluster) for Microsoft Sentinel.

.DESCRIPTION
    For each host: sets Syslog.global.logHost, enables the outbound "syslog"
    firewall ruleset, reloads syslog, sends a test message and reports the result.
    Run with -WhatIf first to see what would change.

.PARAMETER VCenter
    vCenter Server FQDN.

.PARAMETER LogHost
    Value for Syslog.global.logHost, e.g. "tcp://10.10.10.50:514".
    Several collectors are comma-separated.

.PARAMETER Cluster
    Optional. Limit to the hosts in one cluster.

.EXAMPLE
    ./Set-EsxiSyslog.ps1 -VCenter vcenter-01.example.com -LogHost "tcp://10.10.10.50:514" -WhatIf
    ./Set-EsxiSyslog.ps1 -VCenter vcenter-01.example.com -LogHost "tcp://10.10.10.50:514" -Cluster Prod-01

.NOTES
    Requires VMware PowerCLI (Install-Module VMware.PowerCLI -Scope CurrentUser).
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string] $VCenter,
    [Parameter(Mandatory)] [string] $LogHost,
    [string] $Cluster
)

$ErrorActionPreference = 'Stop'
if (-not $global:DefaultVIServer -or $global:DefaultVIServer.Name -ne $VCenter) {
    Connect-VIServer -Server $VCenter | Out-Null
}

$hosts = if ($Cluster) { Get-Cluster -Name $Cluster | Get-VMHost } else { Get-VMHost }
$hosts = $hosts | Where-Object { $_.ConnectionState -in 'Connected', 'Maintenance' }

$results = foreach ($vmhost in $hosts) {
    $status = 'OK'
    try {
        if ($PSCmdlet.ShouldProcess($vmhost.Name, "Set Syslog.global.logHost = $LogHost")) {
            Get-AdvancedSetting -Entity $vmhost -Name 'Syslog.global.logHost' |
                Set-AdvancedSetting -Value $LogHost -Confirm:$false | Out-Null

            Get-VMHostFirewallException -VMHost $vmhost -Name 'syslog' |
                Set-VMHostFirewallException -Enabled:$true | Out-Null

            $esxcli = Get-EsxCli -VMHost $vmhost -V2
            $esxcli.system.syslog.reload.Invoke() | Out-Null
            $esxcli.system.syslog.mark.Invoke(@{ message = "Sentinel syslog test from $($vmhost.Name)" }) | Out-Null
        }
    }
    catch {
        $status = "FAILED: $($_.Exception.Message)"
    }

    [pscustomobject]@{
        Host        = $vmhost.Name
        LogHost     = (Get-AdvancedSetting -Entity $vmhost -Name 'Syslog.global.logHost').Value
        FirewallOut = (Get-VMHostFirewallException -VMHost $vmhost -Name 'syslog').Enabled
        Status      = $status
    }
}

$results | Format-Table -AutoSize
$results | Export-Csv -Path "esxi-syslog-$(Get-Date -Format yyyyMMdd-HHmm).csv" -NoTypeInformation
