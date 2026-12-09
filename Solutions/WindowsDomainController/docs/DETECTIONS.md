# Detections

All rules and hunting queries read the `ADSecurityEvents()` parser. Membership changes to privileged groups, brute force against single servers, log clearing and audit policy changes are covered by the foundation [WindowsServerOnPrem](../../WindowsServerOnPrem/docs/DETECTIONS.md) rules, which also run on DCs.

## Analytic rules

| Rule | Severity | Frequency / period | Logic | Needs | Tuning |
| --- | --- | --- | --- | --- | --- |
| AD DC - Kerberoasting: many RC4 service tickets from one account | High | 1h / 1h | One account, RC4 (`0x17`) 4769 for 5+ distinct non-machine services | Kerberos Service Ticket Operations | `SpnThreshold`; exclude scanners that enumerate SPNs |
| AD DC - AS-REP roasting: TGT issued without pre-authentication | Medium | 1h / 1h | Successful 4768 with `PreAuthType = 0` | Kerberos Authentication Service | Fix the account (enable pre-auth) rather than suppressing |
| AD DC - DCSync: directory replication by an account that is not a DC | High | 15m / 15m | 4662 with replication rights by a non-`$` account | Directory Service Access + domain root SACL | `AllowedReplicators` (Entra Connect) |
| AD DC - Password spraying against the domain | Medium | 30m / 30m | One source, 15+ accounts failing with 4771 `0x18` or 4776 `0xc000006a` | Kerberos Authentication Service, Credential Validation | `AccountThreshold`; exclude VPN concentrators by source |
| AD DC - AdminSDHolder object modified | High | 15m / 15m | Any 5136 on `CN=AdminSDHolder,CN=System` | Directory Service Changes + AdminSDHolder SACL | None |
| AD DC - Group Policy object created, changed or deleted | Medium | 1h / 1h | 5136/5137/5141 on `groupPolicyContainer` | Directory Service Changes + Policies SACL | Suppress during change windows |
| AD DC - Delegation, SPN or UAC flag added to an account | High | 1h / 1h | Value added to `msDS-AllowedToActOnBehalfOfOtherIdentity`, `msDS-AllowedToDelegateTo`, `servicePrincipalName`, `userAccountControl` by a user | Directory Service Changes + user/computer write SACL | Exclude provisioning accounts that set SPNs |
| AD DC - Domain trust or Kerberos policy changed | High | 1h / 1h | 4706, 4716, 4713 | Authentication Policy Change | None |
| AD DC - Computer account created by a non-admin user | Medium | 1h / 1h | 4741 by a user not in `ComputerJoinAccounts` | Computer Account Management | `ComputerJoinAccounts`, or set MachineAccountQuota to 0 |
| AD DC - Privileged group properties changed | Medium | 1h / 1h | 4735/4737 on built-in privileged groups | Security Group Management | Edit `PrivilegedGroups` |

## Hunting queries

| Query | Use it to |
| --- | --- |
| AD DC - Event coverage per domain controller | Find DCs missing Kerberos or replication events (audit or SACL gaps) |
| AD DC - Services still issued RC4 tickets | List Kerberoasting targets to move to AES |
| AD DC - Accounts authenticating without Kerberos pre-authentication | List AS-REP roastable accounts |
| AD DC - Kerberos failures by result code | Separate bad passwords, disabled accounts, clock skew and user enumeration |
| AD DC - NTLM authentication failures by source workstation | Find NTLM guessing and legacy NTLM clients |
| AD DC - Replication rights used, by account | Build the DCSync allow list; spot unexpected replicators |
| AD DC - Directory changes by actor | Investigate everything one account changed in AD |
| AD DC - Ingestion volume by DC and Event ID | Measure cost before and after tuning |

## Kerberos and NTLM codes

| Field | Value | Meaning |
| --- | --- | --- |
| `TicketEncryptionType` | `0x17` | RC4-HMAC (Kerberoasting target) |
| `TicketEncryptionType` | `0x11` / `0x12` | AES128 / AES256 |
| `PreAuthType` | `0` | No pre-authentication (AS-REP roasting) |
| `ResultCode` (4771/4768) | `0x18` | Bad password |
| `ResultCode` (4771/4768) | `0x12` | Account disabled, expired, locked or outside logon hours |
| `ResultCode` (4768) | `0x6` | Unknown user name (enumeration) |
| `ResultCode` (4771/4768) | `0x25` | Clock skew |
| `ResultCode` (4776) | `0xc000006a` | Bad password |
| `ResultCode` (4776) | `0xc0000064` | Unknown user name |
| `OperationType` (5136) | `%%14674` / `%%14675` | Value added / deleted |

## Replication rights (4662 `ReplicationProperties`)

| GUID | Right |
| --- | --- |
| `1131f6aa-9c07-11d1-f79f-00c04fc2dcd2` | DS-Replication-Get-Changes |
| `1131f6ad-9c07-11d1-f79f-00c04fc2dcd2` | DS-Replication-Get-Changes-All |
| `89e95b76-444d-4c62-991a-0facbeda640c` | DS-Replication-Get-Changes-In-Filtered-Set |

## With Defender for Identity

MDI raises its own alerts for DCSync, Kerberoasting, AS-REP roasting and password spraying. If MDI is deployed and its alerts reach Sentinel through the Defender XDR connector, keep these rules enabled at lower severity as a backup, or disable the overlapping four to avoid duplicate incidents. The GPO, trust, delegation, AdminSDHolder and machine account rules have no direct MDI equivalent and should stay on.
