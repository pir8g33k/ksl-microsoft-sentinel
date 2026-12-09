# Domain controller audit GPO

Create a dedicated GPO, for example `SEC - Domain Controllers - Sentinel Auditing`, link it to the **Domain Controllers** OU with link order 1, and set the values below. These come on top of the foundation baseline in [WindowsServerOnPrem/AuditPolicy/GPO-SETTINGS.md](../../WindowsServerOnPrem/AuditPolicy/GPO-SETTINGS.md) (Logon, Special Logon, Process Creation, User Account Management, Security Group Management, Audit Policy Change).

## Create and link the GPO

1. Open **Group Policy Management** (`gpmc.msc`) on a management server with RSAT.
2. **Forest > Domains > _domain_ > Group Policy Objects > New**: `SEC - Domain Controllers - Sentinel Auditing`.
3. Right-click the GPO **> Edit** and set the sections below.
4. Right-click the **Domain Controllers** OU **> Link an Existing GPO**, select the GPO, then **Move Link Up** until it has link order 1.
5. Remove legacy settings under `Local Policies > Audit Policy` from any other GPO that applies to DCs.
6. On each DC: `gpupdate /force`, then `.\Get-DCAuditStatus.ps1`.

## Advanced Audit Policy Configuration

`Computer Configuration > Policies > Windows Settings > Security Settings > Advanced Audit Policy Configuration > Audit Policies`

| Category | Subcategory | Setting | Event IDs |
| --- | --- | --- | --- |
| Account Logon | Audit Credential Validation | Success, Failure | 4776 |
| Account Logon | Audit Kerberos Authentication Service | Success, Failure | 4768, 4771 |
| Account Logon | Audit Kerberos Service Ticket Operations | Success, Failure | 4769 |
| Account Management | Audit Computer Account Management | Success | 4741, 4742, 4743 |
| Account Management | Audit Security Group Management | Success | 4728, 4732, 4756, 4735, 4737 |
| Account Management | Audit User Account Management | Success, Failure | 4720, 4722, 4724, 4738, 4740 |
| DS Access | Audit Directory Service Access | Success, Failure | 4662 |
| DS Access | Audit Directory Service Changes | Success | 5136, 5137, 5141 |
| Logon/Logoff | Audit Logon | Success, Failure | 4624, 4625, 4648 |
| Logon/Logoff | Audit Special Logon | Success | 4672 |
| Policy Change | Audit Audit Policy Change | Success | 4719 |
| Policy Change | Audit Authentication Policy Change | Success | 4706, 4713, 4716 |

Directory Service Access and Directory Service Changes only produce useful events once the SACLs are in place: run [`../SACL/Set-DCAuditSacl.ps1`](../SACL/Set-DCAuditSacl.ps1).

## Supporting settings

| Path | Setting | Value |
| --- | --- | --- |
| `Computer Configuration > Policies > Windows Settings > Security Settings > Local Policies > Security Options` | Audit: Force audit policy subcategory settings (Windows Vista or later) to override audit policy category settings | Enabled |
| `Computer Configuration > Policies > Administrative Templates > Windows Components > Event Log Service > Security` | Specify the maximum log file size (KB) | 2097152 (2 GB), 4194304 (4 GB) on busy DCs |
| `Computer Configuration > Policies > Administrative Templates > Windows Components > Event Log Service > Security` | Control Event Log behavior when the log file reaches its maximum size | Disabled (overwrite oldest) |
| `Computer Configuration > Policies > Administrative Templates > System > Audit Process Creation` | Include command line in process creation events | Enabled |

## Optional hardening that helps the detections

| Setting | Where | Why |
| --- | --- | --- |
| `ms-DS-MachineAccountQuota` = 0 | `Set-ADDomain -Identity <domain> -Replace @{'ms-DS-MachineAccountQuota'=0}` | Stops ordinary users creating computer accounts (RBCD, relay) |
| AES only for service accounts | `msDS-SupportedEncryptionTypes` = 24 on accounts with SPNs, then reset the password | RC4 tickets become rare, so every RC4 request stands out |
| Network security: Restrict NTLM: Audit NTLM authentication in this domain | Default Domain Controllers Policy > Security Options | Shows who still uses NTLM (Microsoft-Windows-NTLM/Operational) before restricting it |
