<#
.SYNOPSIS
    Shows the audit entries (SACLs) on the AD objects the WindowsDomainController detections depend on.

.DESCRIPTION
    Read-only. Lists the success audit entries on the domain root, AdminSDHolder and the Policies container,
    and reports whether the entries added by Set-DCAuditSacl.ps1 are present. Use -ExportPath to save the
    full SACLs (SDDL) before changing them.

.EXAMPLE
    .\Get-DCAuditSacl.ps1
    .\Get-DCAuditSacl.ps1 -ExportPath C:\Temp\sacl-backup.csv

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsDomainController.
#>
[CmdletBinding()]
param(
    [string] $Domain = $env:USERDNSDOMAIN,
    [string] $ExportPath
)

Import-Module ActiveDirectory
$dom = Get-ADDomain -Server $Domain
$domainDN = $dom.DistinguishedName
if (-not (Get-PSDrive -Name ADSACL -ErrorAction SilentlyContinue)) {
    New-PSDrive -Name ADSACL -PSProvider ActiveDirectory -Root '//RootDSE/' -Server $dom.PDCEmulator | Out-Null
}

$names = @{
    '1131f6aa-9c07-11d1-f79f-00c04fc2dcd2' = 'DS-Replication-Get-Changes'
    '1131f6ad-9c07-11d1-f79f-00c04fc2dcd2' = 'DS-Replication-Get-Changes-All'
    '89e95b76-444d-4c62-991a-0facbeda640c' = 'DS-Replication-Get-Changes-In-Filtered-Set'
    'bf967aba-0de6-11d0-a285-00aa003049e2' = 'user'
    'bf967a86-0de6-11d0-a285-00aa003049e2' = 'computer'
    '00000000-0000-0000-0000-000000000000' = '(all)'
}
function Get-Name($g) { $k = "$g"; if ($names.ContainsKey($k)) { $names[$k] } else { $k } }
$targets = [ordered]@{
    'Domain root'   = $domainDN
    'AdminSDHolder' = "CN=AdminSDHolder,CN=System,$domainDN"
    'Policies'      = "CN=Policies,CN=System,$domainDN"
}

$export = @()
foreach ($t in $targets.GetEnumerator()) {
    $acl = Get-Acl -Path "ADSACL:\$($t.Value)" -Audit
    $export += [pscustomobject]@{ Object = $t.Key; DistinguishedName = $t.Value; Sddl = $acl.Sddl }
    Write-Host "`n== $($t.Key): $($t.Value)" -ForegroundColor Cyan
    $acl.Audit | Where-Object { -not $_.IsInherited } | ForEach-Object {
        [pscustomobject]@{
            Identity    = $_.IdentityReference
            Rights      = $_.ActiveDirectoryRights
            Flags       = $_.AuditFlags
            Object      = Get-Name $_.ObjectType
            AppliesTo   = Get-Name $_.InheritedObjectType
            Inheritance = $_.InheritanceType
        }
    } | Format-Table -AutoSize
}

$rootAudit = (Get-Acl -Path "ADSACL:\$domainDN" -Audit).Audit
$checks = [ordered]@{
    'DCSync (replication rights)'  = [bool]($rootAudit | Where-Object { "$($_.ObjectType)" -eq '1131f6ad-9c07-11d1-f79f-00c04fc2dcd2' })
    'AdminSDHolder writes'         = [bool]((Get-Acl -Path "ADSACL:\CN=AdminSDHolder,CN=System,$domainDN" -Audit).Audit | Where-Object { $_.ActiveDirectoryRights -match 'WriteProperty' })
    'Group Policy container writes' = [bool]((Get-Acl -Path "ADSACL:\CN=Policies,CN=System,$domainDN" -Audit).Audit | Where-Object { $_.ActiveDirectoryRights -match 'WriteProperty' })
    'User/computer attribute writes (optional)' = [bool]($rootAudit | Where-Object { "$($_.InheritedObjectType)" -in 'bf967aba-0de6-11d0-a285-00aa003049e2', 'bf967a86-0de6-11d0-a285-00aa003049e2' })
}
Write-Host "`nSummary" -ForegroundColor Cyan
$checks.GetEnumerator() | ForEach-Object { '{0,-44} {1}' -f $_.Key, $(if ($_.Value) { 'OK' } else { 'MISSING' }) }

$broad = $rootAudit | Where-Object { $_.ActiveDirectoryRights -match 'ReadProperty|GenericRead|GenericAll' -and -not $_.IsInherited }
if ($broad) { Write-Warning 'The domain root audits read access. Expect very high 4662 volume; consider removing those entries.' }

if ($ExportPath) { $export | Export-Csv -Path $ExportPath -NoTypeInformation; Write-Host "SACLs exported to $ExportPath" }
