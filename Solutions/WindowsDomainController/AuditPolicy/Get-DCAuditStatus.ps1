<#
.SYNOPSIS
    Reports whether a domain controller writes every event the WindowsDomainController solution needs.

.DESCRIPTION
    Read-only. Checks each required audit subcategory, the Security log size, and when each Event ID
    was last written locally. Run it on every DC after the GPO is linked, or remotely:
        Invoke-Command -ComputerName (Get-ADDomainController -Filter *).HostName -FilePath .\Get-DCAuditStatus.ps1

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsDomainController. Run as Administrator.
#>
[CmdletBinding()]
param()

$suffix = '-69AE-11D9-BED3-505054503030}'
$required = @(
    @{ Name = 'Credential Validation';              Guid = '{0CCE923F'; Need = 'Success and Failure' },
    @{ Name = 'Kerberos Authentication Service';    Guid = '{0CCE9242'; Need = 'Success and Failure' },
    @{ Name = 'Kerberos Service Ticket Operations'; Guid = '{0CCE9240'; Need = 'Success and Failure' },
    @{ Name = 'Computer Account Management';        Guid = '{0CCE9236'; Need = 'Success' },
    @{ Name = 'Security Group Management';          Guid = '{0CCE9237'; Need = 'Success' },
    @{ Name = 'User Account Management';            Guid = '{0CCE9235'; Need = 'Success and Failure' },
    @{ Name = 'Directory Service Access';           Guid = '{0CCE923B'; Need = 'Success' },
    @{ Name = 'Directory Service Changes';          Guid = '{0CCE923C'; Need = 'Success' },
    @{ Name = 'Logon';                              Guid = '{0CCE9215'; Need = 'Success and Failure' },
    @{ Name = 'Authentication Policy Change';       Guid = '{0CCE9230'; Need = 'Success' }
)

$rows = foreach ($r in $required) {
    $csv = auditpol /get /subcategory:"$($r.Guid)$suffix" /r | ConvertFrom-Csv
    $setting = $csv.'Inclusion Setting'
    $ok = if ($r.Need -eq 'Success') { $setting -in 'Success', 'Success and Failure' } else { $setting -eq 'Success and Failure' }
    [pscustomobject]@{ Subcategory = $r.Name; Current = $setting; Required = $r.Need; Status = $(if ($ok) { 'OK' } else { 'MISSING' }) }
}
$rows | Format-Table -AutoSize

$log = Get-WinEvent -ListLog Security
$sizeMB = [math]::Round($log.MaximumSizeInBytes / 1MB)
Write-Host ("Security log maximum size: {0} MB {1}" -f $sizeMB, $(if ($sizeMB -lt 2048) { '(below the 2 GB recommendation)' } else { '' }))
$oldest = Get-WinEvent -LogName Security -MaxEvents 1 -Oldest -ErrorAction SilentlyContinue
if ($oldest) { Write-Host ("Oldest event in the log:   {0} ({1:N1} hours ago)" -f $oldest.TimeCreated, ((Get-Date) - $oldest.TimeCreated).TotalHours) }

Write-Host "`nLast local occurrence of each Event ID the DC detections use:"
foreach ($id in 4768, 4769, 4771, 4776, 4662, 5136, 5137, 5141, 4741, 4742, 4735, 4737, 4706, 4713, 4716) {
    $e = Get-WinEvent -FilterHashtable @{ LogName = 'Security'; Id = $id } -MaxEvents 1 -ErrorAction SilentlyContinue
    '{0,6}  {1}' -f $id, $(if ($e) { $e.TimeCreated } else { 'not in the current log' })
}
Write-Host "`n4662 needs the replication SACL (SACL\Get-DCAuditSacl.ps1); 5136/5137/5141, 4706, 4713, 4716 appear only after a change."

if ($rows.Status -contains 'MISSING') { Write-Warning 'Audit policy incomplete: check the GPO link order and gpresult /h.'; exit 1 }
