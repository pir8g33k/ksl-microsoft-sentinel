<#
.SYNOPSIS
    Compares the effective audit policy on this server with the WindowsServerOnPrem baseline.

.DESCRIPTION
    Read-only. Reports each required subcategory as OK or MISSING, the 4688 command line setting,
    the Security log size, and when each required Event ID was last written locally. Use it when the
    'Expected Event IDs missing per server' hunting query flags a server.

.EXAMPLE
    .\Get-AuditPolicyStatus.ps1
    Invoke-Command -ComputerName SRV01, SRV02 -FilePath .\Get-AuditPolicyStatus.ps1

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsServerOnPrem. Run as Administrator.
#>
[CmdletBinding()]
param()

$suffix = '-69AE-11D9-BED3-505054503030'
$required = @(
    @{ Name = 'Credential Validation';      Guid = '{0CCE923F'; Need = 'Success and Failure' },
    @{ Name = 'Logon';                      Guid = '{0CCE9215'; Need = 'Success and Failure' },
    @{ Name = 'Special Logon';              Guid = '{0CCE921B'; Need = 'Success' },
    @{ Name = 'Process Creation';           Guid = '{0CCE922B'; Need = 'Success' },
    @{ Name = 'Security System Extension';  Guid = '{0CCE9211'; Need = 'Success' },
    @{ Name = 'Other Object Access Events'; Guid = '{0CCE9227'; Need = 'Success' },
    @{ Name = 'Audit Policy Change';        Guid = '{0CCE922F'; Need = 'Success' },
    @{ Name = 'User Account Management';    Guid = '{0CCE9235'; Need = 'Success and Failure' },
    @{ Name = 'Security Group Management';  Guid = '{0CCE9237'; Need = 'Success' }
)

$rows = foreach ($r in $required) {
    $guid = "$($r.Guid)$suffix}"
    # /r gives CSV: Machine Name,Policy Target,Subcategory,Subcategory GUID,Inclusion Setting,Exclusion Setting
    $csv = auditpol /get /subcategory:"$guid" /r | ConvertFrom-Csv
    $setting = $csv.'Inclusion Setting'
    $ok = switch ($r.Need) {
        'Success and Failure' { $setting -eq 'Success and Failure' }
        'Success' { $setting -in 'Success', 'Success and Failure' }
    }
    [pscustomobject]@{ Subcategory = $r.Name; Current = $setting; Required = $r.Need; Status = $(if ($ok) { 'OK' } else { 'MISSING' }) }
}
$rows | Format-Table -AutoSize

$cmdLine = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System\Audit' -ErrorAction SilentlyContinue).ProcessCreationIncludeCmdLine_Enabled
Write-Host ("Command line in 4688:       {0}" -f $(if ($cmdLine -eq 1) { 'OK' } else { 'MISSING (CommandLine will be empty)' }))

$log = Get-WinEvent -ListLog Security
Write-Host ("Security log max size:      {0:N0} MB ({1})" -f ($log.MaximumSizeInBytes / 1MB), $log.LogMode)

Write-Host "`nLast local occurrence of each Event ID the rules use:"
$ids = 4624, 4625, 4648, 4672, 4688, 4697, 4698, 4719, 4720, 4726, 4728, 4732, 4740, 4756, 1102
foreach ($id in $ids) {
    $e = Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = $id } -MaxEvents 1 -ErrorAction SilentlyContinue
    '{0,6}  {1}' -f $id, $(if ($e) { $e.TimeCreated } else { 'never (normal for 1102, 4719, 4697, 4698 on quiet servers)' })
}

if ($rows.Status -contains 'MISSING') { Write-Warning 'Audit policy is incomplete. Apply GPO-SETTINGS.md or Set-AuditPolicyBaseline.ps1.'; exit 1 }
