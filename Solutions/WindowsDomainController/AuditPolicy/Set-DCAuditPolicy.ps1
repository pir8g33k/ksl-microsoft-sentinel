<#
.SYNOPSIS
    Applies the domain controller audit subcategories used by the WindowsDomainController solution.

.DESCRIPTION
    Uses subcategory GUIDs, so it works on any Windows display language. Only switches settings ON;
    an existing Success or Failure setting is never turned off. Also forces subcategory settings over
    legacy category settings and sets the Security log size.

    In production, put these settings in a GPO linked to the Domain Controllers OU (GPO-SETTINGS.md):
    a local auditpol setting is overwritten by any GPO that defines audit policy. Use this script for
    a lab DC or to confirm what the GPO should contain.

.PARAMETER SecurityLogSizeMB
    Maximum Security log size. Default 2048 (2 GB).

.EXAMPLE
    .\Set-DCAuditPolicy.ps1 -WhatIf
    .\Set-DCAuditPolicy.ps1 -SecurityLogSizeMB 4096

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsDomainController. Run as Administrator on a DC.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateRange(512, 16384)] [int] $SecurityLogSizeMB = 2048
)

$ErrorActionPreference = 'Stop'
$suffix = '-69AE-11D9-BED3-505054503030}'

$baseline = @(
    @{ Name = 'Credential Validation';              Guid = '{0CCE923F'; S = $true; F = $true;  Ids = '4776' },
    @{ Name = 'Kerberos Authentication Service';    Guid = '{0CCE9242'; S = $true; F = $true;  Ids = '4768, 4771' },
    @{ Name = 'Kerberos Service Ticket Operations'; Guid = '{0CCE9240'; S = $true; F = $true;  Ids = '4769' },
    @{ Name = 'Computer Account Management';        Guid = '{0CCE9236'; S = $true; F = $false; Ids = '4741, 4742, 4743' },
    @{ Name = 'Security Group Management';          Guid = '{0CCE9237'; S = $true; F = $false; Ids = '4728, 4732, 4756, 4735, 4737' },
    @{ Name = 'User Account Management';            Guid = '{0CCE9235'; S = $true; F = $true;  Ids = '4720, 4722, 4724, 4738, 4740' },
    @{ Name = 'Directory Service Access';           Guid = '{0CCE923B'; S = $true; F = $true;  Ids = '4662' },
    @{ Name = 'Directory Service Changes';          Guid = '{0CCE923C'; S = $true; F = $false; Ids = '5136, 5137, 5141' },
    @{ Name = 'Logon';                              Guid = '{0CCE9215'; S = $true; F = $true;  Ids = '4624, 4625, 4648' },
    @{ Name = 'Special Logon';                      Guid = '{0CCE921B'; S = $true; F = $false; Ids = '4672' },
    @{ Name = 'Audit Policy Change';                Guid = '{0CCE922F'; S = $true; F = $false; Ids = '4719' },
    @{ Name = 'Authentication Policy Change';       Guid = '{0CCE9230'; S = $true; F = $false; Ids = '4706, 4713, 4716' }
)

foreach ($b in $baseline) {
    $guid = "$($b.Guid)$suffix"
    $auditArgs = @('/set', "/subcategory:$guid")
    if ($b.S) { $auditArgs += '/success:enable' }
    if ($b.F) { $auditArgs += '/failure:enable' }
    if ($PSCmdlet.ShouldProcess($b.Name, "auditpol $($auditArgs -join ' ')")) {
        & auditpol @auditArgs | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Warning "auditpol failed for $($b.Name)" }
        else { Write-Host ('{0,-36} -> {1}' -f $b.Name, $b.Ids) }
    }
}

if ($PSCmdlet.ShouldProcess('SCENoApplyLegacyAuditPolicy', 'Set to 1')) {
    New-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa' -Name 'SCENoApplyLegacyAuditPolicy' `
        -Value 1 -PropertyType DWord -Force | Out-Null
    Write-Host 'Force audit policy subcategory settings: enabled'
}

if ($PSCmdlet.ShouldProcess('Security log', "Maximum size $SecurityLogSizeMB MB")) {
    & wevtutil sl Security /ms:$([int64]$SecurityLogSizeMB * 1MB)
    Write-Host "Security log maximum size: $SecurityLogSizeMB MB"
}

Write-Host "`nNext: ..\SACL\Set-DCAuditSacl.ps1 (once per domain), then .\Get-DCAuditStatus.ps1" -ForegroundColor Yellow
