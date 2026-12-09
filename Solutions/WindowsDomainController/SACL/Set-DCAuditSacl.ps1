<#
.SYNOPSIS
    Adds the Active Directory audit entries (SACLs) the WindowsDomainController detections depend on.

.DESCRIPTION
    Run once per domain, from a DC or a management server with the ActiveDirectory module, as a Domain Admin.
    Adds only the missing entries (existing ones are left untouched) for:

      1. Domain root: replication extended rights (DS-Replication-Get-Changes, -All, -In-Filtered-Set)
         -> 4662 for DCSync detection
      2. CN=AdminSDHolder,CN=System: write property, write DACL, write owner
         -> 5136 for AdminSDHolder changes
      3. CN=Policies,CN=System and descendants: write property, write DACL, create and delete child
         -> 5136, 5137, 5141 for Group Policy changes
      4. Optional (-IncludeUserComputerWrites): domain root, write property on descendant user and computer
         objects -> 5136 for SPN, delegation (RBCD) and userAccountControl changes

    Nothing here audits read access, so 4662 volume stays limited to replication.

.PARAMETER Domain
    Domain DNS name. Defaults to the current domain.

.PARAMETER IncludeUserComputerWrites
    Also audit attribute writes on user and computer objects (needed for the 'Delegation, SPN or UAC flag
    added' rule). Volume is low: 5136 is only written when an attribute changes.

.EXAMPLE
    .\Set-DCAuditSacl.ps1 -WhatIf
    .\Set-DCAuditSacl.ps1 -IncludeUserComputerWrites

.NOTES
    Part of ksl-microsoft-sentinel/Solutions/WindowsDomainController. Export the current SACLs first
    (Get-DCAuditSacl.ps1 -ExportPath) so the change can be reviewed and rolled back.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string] $Domain = $env:USERDNSDOMAIN,
    [switch] $IncludeUserComputerWrites
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory
$dom = Get-ADDomain -Server $Domain
$domainDN = $dom.DistinguishedName
$server = $dom.PDCEmulator
if (-not (Get-PSDrive -Name ADSACL -ErrorAction SilentlyContinue)) {
    New-PSDrive -Name ADSACL -PSProvider ActiveDirectory -Root '//RootDSE/' -Server $server | Out-Null
}

$everyone = New-Object System.Security.Principal.SecurityIdentifier('S-1-1-0')
$success  = [System.Security.AccessControl.AuditFlags]::Success
$none     = [System.DirectoryServices.ActiveDirectorySecurityInheritance]::None
$all      = [System.DirectoryServices.ActiveDirectorySecurityInheritance]::All
$desc     = [System.DirectoryServices.ActiveDirectorySecurityInheritance]::Descendents
$R        = [System.DirectoryServices.ActiveDirectoryRights]
$schemaGuid = @{ user = [guid]'bf967aba-0de6-11d0-a285-00aa003049e2'; computer = [guid]'bf967a86-0de6-11d0-a285-00aa003049e2' }

function Add-AuditRules {
    param([string] $DN, [System.DirectoryServices.ActiveDirectoryAuditRule[]] $Rules, [string] $Label)
    $path = "ADSACL:\$DN"
    $acl = Get-Acl -Path $path -Audit
    $added = 0
    foreach ($rule in $Rules) {
        $exists = $acl.Audit | Where-Object {
            $_.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]) -eq $rule.IdentityReference -and
            $_.ActiveDirectoryRights -eq $rule.ActiveDirectoryRights -and $_.ObjectType -eq $rule.ObjectType -and
            $_.InheritedObjectType -eq $rule.InheritedObjectType -and $_.InheritanceType -eq $rule.InheritanceType -and
            $_.AuditFlags -band $success
        }
        if (-not $exists) { $acl.AddAuditRule($rule); $added++ }
    }
    if ($added -eq 0) { Write-Host "[skip] $Label : already present"; return }
    if ($PSCmdlet.ShouldProcess($DN, "Add $added audit entr$(if ($added -eq 1) {'y'} else {'ies'}) ($Label)")) {
        Set-Acl -Path $path -AclObject $acl
        Write-Host "[done] $Label : $added entr$(if ($added -eq 1) {'y'} else {'ies'}) added" -ForegroundColor Green
    }
}

# 1. DCSync: replication extended rights on the domain root
$replication = '1131f6aa-9c07-11d1-f79f-00c04fc2dcd2', '1131f6ad-9c07-11d1-f79f-00c04fc2dcd2', '89e95b76-444d-4c62-991a-0facbeda640c'
$rules = foreach ($g in $replication) {
    New-Object System.DirectoryServices.ActiveDirectoryAuditRule($everyone, $R::ExtendedRight, $success, [guid]$g, $none)
}
Add-AuditRules -DN $domainDN -Rules $rules -Label 'Domain root replication rights (DCSync)'

# 2. AdminSDHolder
$rules = @(New-Object System.DirectoryServices.ActiveDirectoryAuditRule($everyone,
    [System.DirectoryServices.ActiveDirectoryRights]'WriteProperty, WriteDacl, WriteOwner', $success, $none))
Add-AuditRules -DN "CN=AdminSDHolder,CN=System,$domainDN" -Rules $rules -Label 'AdminSDHolder writes'

# 3. Group Policy containers
$rules = @(New-Object System.DirectoryServices.ActiveDirectoryAuditRule($everyone,
    [System.DirectoryServices.ActiveDirectoryRights]'WriteProperty, WriteDacl, CreateChild, DeleteChild', $success, $all))
Add-AuditRules -DN "CN=Policies,CN=System,$domainDN" -Rules $rules -Label 'Group Policy containers'

# 4. Optional: attribute writes on user and computer objects
if ($IncludeUserComputerWrites) {
    $rules = foreach ($cls in 'user', 'computer') {
        New-Object System.DirectoryServices.ActiveDirectoryAuditRule($everyone, $R::WriteProperty, $success, $desc, $schemaGuid[$cls])
    }
    Add-AuditRules -DN $domainDN -Rules $rules -Label 'User and computer attribute writes'
}

Write-Host "`nSACLs replicate to every DC with normal AD replication. Verify with .\Get-DCAuditSacl.ps1" -ForegroundColor Yellow
