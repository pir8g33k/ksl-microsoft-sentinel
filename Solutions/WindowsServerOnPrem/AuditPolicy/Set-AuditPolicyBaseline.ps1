<#
.SYNOPSIS
    Applies the advanced audit policy that the WindowsServerOnPrem DCR and analytic rules depend on.

.DESCRIPTION
    Uses subcategory GUIDs, so it works on any Windows display language. Also enables command line in
    process creation events (4688) and forces subcategory settings over legacy category settings.

    In a domain, prefer Group Policy (see GPO-SETTINGS.md): a local auditpol setting is overwritten at the
    next Group Policy refresh if a GPO defines audit policy. Use this script for workgroup servers, for a
    quick lab, or to confirm what the GPO should contain.

.PARAMETER WhatIf
    Shows the auditpol commands without running them.

.EXAMPLE
    .\Set-AuditPolicyBaseline.ps1
    .\Set-AuditPolicyBaseline.ps1 -WhatIf

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsServerOnPrem. Run as Administrator.
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'
$suffix = '-69AE-11D9-BED3-505054503030'

# Subcategory, GUID prefix, success, failure, Event IDs it produces
$baseline = @(
    @{ Name = 'Credential Validation';         Guid = '{0CCE923F'; S = $true; F = $true;  Ids = '4776' },
    @{ Name = 'Logon';                         Guid = '{0CCE9215'; S = $true; F = $true;  Ids = '4624, 4625, 4648' },
    @{ Name = 'Logoff';                        Guid = '{0CCE9216'; S = $true; F = $false; Ids = '4634' },
    @{ Name = 'Account Lockout';               Guid = '{0CCE9217'; S = $false; F = $true; Ids = '4625 (locked)' },
    @{ Name = 'Special Logon';                 Guid = '{0CCE921B'; S = $true; F = $false; Ids = '4672' },
    @{ Name = 'Process Creation';              Guid = '{0CCE922B'; S = $true; F = $false; Ids = '4688' },
    @{ Name = 'Security System Extension';     Guid = '{0CCE9211'; S = $true; F = $false; Ids = '4697' },
    @{ Name = 'Other Object Access Events';    Guid = '{0CCE9227'; S = $true; F = $false; Ids = '4698' },
    @{ Name = 'Audit Policy Change';           Guid = '{0CCE922F'; S = $true; F = $false; Ids = '4719' },
    @{ Name = 'User Account Management';       Guid = '{0CCE9235'; S = $true; F = $true;  Ids = '4720, 4722, 4724-4726, 4738, 4740' },
    @{ Name = 'Security Group Management';     Guid = '{0CCE9237'; S = $true; F = $false; Ids = '4728, 4732, 4756' }
)

# Only switches settings ON: an existing Success or Failure setting is never turned off.
foreach ($b in $baseline) {
    $guid = "$($b.Guid)$suffix}"
    $auditArgs = @('/set', "/subcategory:$guid")
    if ($b.S) { $auditArgs += '/success:enable' }
    if ($b.F) { $auditArgs += '/failure:enable' }
    $want = (@($(if ($b.S) { 'success' }), $(if ($b.F) { 'failure' })) | Where-Object { $_ }) -join ' + '
    if ($PSCmdlet.ShouldProcess($b.Name, "auditpol $($auditArgs -join ' ')")) {
        & auditpol @args | Out-Null
        if ($LASTEXITCODE -ne 0) { Write-Warning "auditpol failed for $($b.Name)" }
        else { Write-Host ("{0,-30} {1,-20} -> {2}" -f $b.Name, $want, $b.Ids) }
    }
}

# Include command line in 4688
$sys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit'
if ($PSCmdlet.ShouldProcess('ProcessCreationIncludeCmdLine_Enabled', 'Set to 1')) {
    New-Item -Path $sys -Force | Out-Null
    New-ItemProperty -Path $sys -Name 'ProcessCreationIncludeCmdLine_Enabled' -Value 1 -PropertyType DWord -Force | Out-Null
    Write-Host 'Command line in process creation events: enabled'
}

# Make subcategory settings win over legacy category settings
$lsa = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'
if ($PSCmdlet.ShouldProcess('SCENoApplyLegacyAuditPolicy', 'Set to 1')) {
    New-ItemProperty -Path $lsa -Name 'SCENoApplyLegacyAuditPolicy' -Value 1 -PropertyType DWord -Force | Out-Null
    Write-Host 'Force audit policy subcategory settings: enabled'
}

Write-Host "`nSecurity log size: consider at least 1 GB so events survive an AMA outage:" -ForegroundColor Yellow
Write-Host '  wevtutil sl Security /ms:1073741824'
Write-Host 'Verify with .\Get-AuditPolicyStatus.ps1'
