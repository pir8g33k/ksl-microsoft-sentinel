# Audit policy via Group Policy

AMA only collects what Windows writes to the Security log. Set these in a GPO linked to the OUs that hold the in-scope servers (and a separate one for domain controllers if you want Kerberos events too).

## Advanced Audit Policy Configuration

`Computer Configuration > Policies > Windows Settings > Security Settings > Advanced Audit Policy Configuration > Audit Policies`

| Category | Subcategory | Setting | Event IDs |
| --- | --- | --- | --- |
| Account Logon | Audit Credential Validation | Success, Failure | 4776 |
| Logon/Logoff | Audit Logon | Success, Failure | 4624, 4625, 4648 |
| Logon/Logoff | Audit Logoff | Success | 4634 |
| Logon/Logoff | Audit Account Lockout | Failure | 4625 (locked account) |
| Logon/Logoff | Audit Special Logon | Success | 4672 |
| Detailed Tracking | Audit Process Creation | Success | 4688 |
| System | Audit Security System Extension | Success | 4697 |
| Object Access | Audit Other Object Access Events | Success | 4698 |
| Policy Change | Audit Audit Policy Change | Success | 4719 |
| Account Management | Audit User Account Management | Success, Failure | 4720, 4722, 4724, 4725, 4726, 4738, 4740 |
| Account Management | Audit Security Group Management | Success | 4728, 4732, 4756 |

Event 1102 (Security log cleared) is always written; it needs no setting.

Domain controllers, optional: **Audit Kerberos Authentication Service** and **Audit Kerberos Service Ticket Operations** (Success, Failure) for 4768, 4769 and 4771. Add the matching XPath to the DCR if you enable them.

## Supporting settings

| Path | Setting | Value |
| --- | --- | --- |
| `Computer Configuration > Policies > Administrative Templates > System > Audit Process Creation` | Include command line in process creation events | Enabled |
| `Computer Configuration > Policies > Windows Settings > Security Settings > Local Policies > Security Options` | Audit: Force audit policy subcategory settings to override audit policy category settings | Enabled |
| `Computer Configuration > Policies > Administrative Templates > Windows Components > Event Log Service > Security` | Specify the maximum log file size (KB) | 1048576 (1 GB) or more |

## Check a server

```powershell
gpupdate /force
.\Get-AuditPolicyStatus.ps1
```
