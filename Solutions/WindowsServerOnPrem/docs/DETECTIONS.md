# Detections

All rules and hunting queries read from the `OnPremWindowsEvents()` parser, which returns `SecurityEvent` rows from Azure Arc machines only, except the health rules and queries, which read `Heartbeat`. Rules are deployed **disabled** by `Package/mainTemplate.json` when you pass `enableRules=false`: tune them first.

## Analytic rules

| Rule | Severity | Frequency / period | Logic | Tuning |
| --- | --- | --- | --- | --- |
| Windows On-Prem - Successful logon after repeated failures | High | 15m / 1h | 10+ `LogonFailure` (4625) for one account from one source, then `LogonSuccess` (4624) for the same pair | `FailureThreshold` |
| Windows On-Prem - Password spraying from one source | Medium | 30m / 30m | One source IP failing as 10+ distinct accounts | `AccountThreshold`; exclude scanners and jump hosts |
| Windows On-Prem - Surge of account lockouts | Medium | 30m / 30m | 5+ distinct accounts locked out (4740) on one server | `LockoutThreshold`; run on DCs for domain lockouts |
| Windows On-Prem - Security event log cleared | High | 15m / 15m | 1102 | None |
| Windows On-Prem - Member added to a privileged group | High | 15m / 15m | 4728, 4732, 4756 into Administrators, Domain/Enterprise/Schema Admins, Backup/Account/Server Operators, Remote Desktop Users, DnsAdmins, GPCO | Edit `PrivilegedGroups` |
| Windows On-Prem - User account created on a server | Medium | 1h / 1h | 4720 | Exclude provisioning service accounts on DCs |
| Windows On-Prem - Service installed from a suspicious path or command | Medium | 1h / 1h | 4697 with a binary in a user-writable or temp path, or run through cmd, PowerShell, mshta, rundll32, regsvr32, script hosts | Exclude known installers |
| Windows On-Prem - Explicit credentials used against many servers | Medium | 1h / 1h | One account using explicit credentials (4648) against 5+ target servers | `TargetThreshold`; exclude admin tooling servers |
| Windows On-Prem - Encoded or download-cradle PowerShell | Medium | 15m / 15m | 4688 for powershell/pwsh with `-enc`, `FromBase64String`, download cradles, `IEX`, or hidden + bypass | Needs command line auditing; exclude management agents |
| Windows On-Prem - Audit policy changed on a server | Medium | 1h / 1h | 4719 by a user, or any removal | Suppress during GPO change windows |
| Windows On-Prem - Server still alive but stopped sending Security events | Medium | 1h / 1d | AMA heartbeat in the last 30 minutes, no SecurityEvent for 2 hours after data in the last day | `Silence` for quiet servers |
| Windows On-Prem - Arc server stopped sending heartbeats | Low | 30m / 1d | Heartbeat seen in the last day, nothing for 30 minutes | `Silence`; raise severity for critical servers |

## Hunting queries

| Query | Use it to |
| --- | --- |
| Arc and AMA health by server | Confirm every server reports, with agent version and minutes silent |
| Data freshness per server and table | See which servers send SecurityEvent and Event, and when they last did |
| Expected Event IDs missing per server | Find audit policy gaps per server |
| Ingestion volume and cost drivers by server | Find the noisy servers and Event IDs before tightening the XPath |
| RDP logons by source and account | Review RDP use, public sources and unexpected admin accounts |
| Account logging on from a new source | Spot stolen credentials used from a new workstation |
| Rare processes across the server fleet | Find admin or attack tools present on only one or two servers |
| Services and scheduled tasks created | Review persistence against change tickets |
| Servers in the inventory watchlist that never reported | Find servers not onboarded, missing AMA or offline (needs the watchlist) |

## Parser output used by the rules

| Column | Source |
| --- | --- |
| `EventType` | Derived from `EventID` (see the parser header for the full list) |
| `LogonTypeName` | Derived from `LogonType` (Interactive, Network, RemoteInteractive, ...) |
| `SubjectAccount` | `Account` (who performed the action) |
| `TargetAccount`, `TargetUserName` | Account logged on, created, locked out, or the group name for 4728/4732/4756 |
| `ArcResourceId` | `_ResourceId` of the Arc machine |

Pass `OnPremWindowsEvents(true)` to include Azure VMs as well.

## Relation to the Windows Security Events solution

[`Solutions/WindowsSecurityEvents`](../../WindowsSecurityEvents) covers any Windows server (Azure VM or Arc) with an XPath DCR and 3 rules. This solution is scoped to on-prem Arc servers and adds onboarding, audit policy, Azure Policy and health monitoring. If you deploy both, disable the duplicates: *Security event log cleared* and *Member added to a privileged group* exist in both.
