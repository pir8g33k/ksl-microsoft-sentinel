# Troubleshooting

Check the layers in order. On DCs, almost every gap comes from the audit policy or the SACLs, not from the agent. For agent, Arc and DCR association problems, see the foundation [WindowsServerOnPrem troubleshooting](../../WindowsServerOnPrem/docs/TROUBLESHOOTING.md).

| Layer | Check |
| --- | --- |
| 1. GPO applied | `gpresult /h C:\Temp\gp.html` on the DC: the audit GPO is listed under Applied GPOs |
| 2. Audit policy effective | `AuditPolicy\Get-DCAuditStatus.ps1`: every subcategory OK |
| 3. SACLs present | `SACL\Get-DCAuditSacl.ps1`: summary OK |
| 4. Events written locally | `Get-DCAuditStatus.ps1` last-occurrence list |
| 5. XPath matches | `Get-WinEvent -LogName Security -FilterXPath "<query>" -MaxEvents 5` |
| 6. DCR associated | `az monitor data-collection rule association list --resource <arc-id> -o table` |
| 7. Data in Sentinel | `ADSecurityEvents \| summarize count() by Computer, EventID` |

## Common problems

| Symptom | Cause | Fix |
| --- | --- | --- |
| No 4768, 4769, 4771 | Kerberos subcategories not enabled, or GPO not linked to the Domain Controllers OU | Step 2; check link order and `gpresult` |
| 4769 never arrives | Domain issues only AES tickets (good), so the RC4 filter matches nothing | Confirm with `Get-WinEvent` without the filter; nothing to fix |
| Very high 4769 volume | Many services still on RC4 | Hunting *Services still issued RC4 tickets*; move them to AES |
| No 4662 | Directory Service Access off, or no replication SACL on the domain root | `Set-DCAuditSacl.ps1`; single-DC domains only log 4662 when something replicates (Entra Connect, a new DC) |
| 4662 floods the workspace | A broad read SACL on the domain root or OUs (often left by an old audit tool) | `Get-DCAuditSacl.ps1` warns about it; remove read auditing |
| No 5136 after a GPO change | Directory Service Changes off, or no SACL on `CN=Policies,CN=System` | Steps 2 and 3 |
| DCSync rule fires every 30 minutes | Entra Connect sync account replicates | Add its prefix to `AllowedReplicators` |
| Fields empty in `ADSecurityEvents` | Events still collected by the legacy MMA agent, or EventData trimmed | Remove MMA; confirm the data came through AMA (`_ResourceId` is the Arc machine) |
| DC events in `Event`, not `SecurityEvent` | DCR created from Azure Monitor's Windows Event Logs data source | Redeploy with `dcr-windows-dc-onprem.json` (stream `Microsoft-SecurityEvent`) |
| Duplicate events | Same Event ID in the foundation DCR and the DC DCR | Remove the overlap |
| Security log covers only minutes | Log too small for DC volume | Raise to 2-4 GB in the GPO |

## Useful commands

```powershell
auditpol /get /category:"Account Logon","DS Access","Account Management","Policy Change"
gpresult /h C:\Temp\gp.html
.\SACL\Get-DCAuditSacl.ps1
Get-WinEvent -ListLog Security | Select-Object MaximumSizeInBytes, LogMode, RecordCount
Get-ADUser -Filter 'DoesNotRequirePreAuth -eq $true' | Select-Object SamAccountName
Get-ADUser -Filter 'ServicePrincipalName -like "*"' -Properties ServicePrincipalName, msDS-SupportedEncryptionTypes |
  Select-Object SamAccountName, msDS-SupportedEncryptionTypes
(Get-ADDomain).DistinguishedName | ForEach-Object { Get-ADObject $_ -Properties ms-DS-MachineAccountQuota } |
  Select-Object ms-DS-MachineAccountQuota
```
