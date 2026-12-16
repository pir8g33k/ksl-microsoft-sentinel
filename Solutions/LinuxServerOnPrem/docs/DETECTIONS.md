# Detections

All rules and hunting queries read from the `OnPremLinuxSyslog()` parser, which returns `Syslog` rows from Azure Arc machines only, except the health rules and queries, which read `Heartbeat`, and the ingestion volume query, which reads `Syslog` directly. Rules are deployed **disabled** by `Package/mainTemplate.json` when you pass `enableRules=false`: tune them first.

## Analytic rules

| Rule | Severity | Frequency / period | Logic | Tuning |
| --- | --- | --- | --- | --- |
| Linux On-Prem - SSH logon succeeded after repeated failures | High | 15m / 1h | 10+ failed or invalid-user SSH logons from one source against one server, then a successful logon from that source | `FailureThreshold` |
| Linux On-Prem - SSH brute force against a server | Medium | 10m / 10m | 10+ failed or invalid-user SSH logons from one source against one server | `Threshold`; exclude vulnerability scanners |
| Linux On-Prem - SSH password spraying from one source | Medium | 30m / 30m | One source failing as 10+ distinct usernames across the fleet | `UserThreshold` |
| Linux On-Prem - Direct root logon over SSH | Medium | 15m / 15m | `Accepted ... for root` | None; fix with `PermitRootLogin no` |
| Linux On-Prem - SSH logon from a public IP address | Medium | 1h / 1h | Successful logon from a non-private IPv4 source | `AllowedPublicSources` (VPN egress, bastion) |
| Linux On-Prem - Local user account created | Medium | 1h / 1h | `useradd` with a login shell | Remove the shell filter to include service accounts |
| Linux On-Prem - User added to a privileged group | High | 15m / 15m | `usermod` or `gpasswd` adding to sudo, wheel, admin, root, adm, docker, lxd, libvirt, disk, shadow | Edit `PrivilegedGroups` |
| Linux On-Prem - Repeated sudo password failures | Medium | 1h / 1h | 2+ sudo "incorrect password attempts" events for one user on one server | `Threshold` |
| Linux On-Prem - Suspicious command run through sudo | Medium | 15m / 15m | Download-and-execute, reverse shells, base64 decode, SUID, sudoers/passwd/shadow/authorized_keys edits, history clearing, stopping auditd/rsyslog/AMA/SELinux/firewall | Edit `Patterns`; exclude configuration management accounts |
| Linux On-Prem - Logging or audit service stopped | High | 15m / 15m | `rsyslogd` exiting on a signal, or systemd stopping rsyslog, auditd or AMA | Suppress during patch windows; needs `daemon` and `syslog` at Info |
| Linux On-Prem - Crontab replaced or edited | Low | 1h / 1h | `crontab` REPLACE, DELETE or BEGIN EDIT | `ExcludedUsers` |
| Linux On-Prem - Server still alive but stopped sending Syslog | Medium | 1h / 1d | AMA heartbeat in the last 30 minutes, no Syslog for 2 hours after data in the last day | `Silence` for quiet servers |
| Linux On-Prem - Arc server stopped sending heartbeats | Low | 30m / 1d | Heartbeat seen in the last day, nothing for 30 minutes | `Silence`; raise severity for critical servers |

## Hunting queries

| Query | Use it to |
| --- | --- |
| Arc and AMA health by server | Confirm every server reports, with agent version, OS and minutes silent |
| Syslog freshness and facility coverage per server | Find servers missing `auth`/`authpriv` (blind to every SSH and sudo rule) |
| Ingestion volume by server, facility and process | Find the noisy sources before raising DCR levels |
| SSH logons by source, user and method | Review password logons where keys are expected, shared accounts, public sources |
| User logging on over SSH from a new source | Spot stolen keys or passwords used from a new machine |
| Sudo command timeline per user | Scope an investigation; flags commands new for that user |
| Account and persistence changes timeline | Review users, groups, passwords, su and crontab changes against change tickets |
| Top failed SSH sources across the fleet | Find scanners, misconfigured automation and external attackers |
| Servers in the inventory watchlist that never reported | Find servers not onboarded, missing AMA or offline (needs the watchlist) |

## Parser output used by the rules

| Column | Source |
| --- | --- |
| `EventType` | Derived from `ProcessName` and `SyslogMessage` (see the parser header for the list) |
| `TargetUser` | The account logged on as, created, added to a group, or run as through sudo |
| `ActorUser` | The user running sudo or su, or making the change |
| `SrcIp`, `SrcPort`, `AuthMethod` | sshd messages (`password`, `publickey`, `keyboard-interactive`) |
| `GroupName` | usermod / gpasswd group additions |
| `Command` | sudo `COMMAND=` |

## What Syslog does not show

Syslog sees authentication, sudo and account tools. It does not see processes started without sudo, files written to `/etc/cron.d`, `~/.ssh/authorized_keys` changes or kernel module loads. For those, add **auditd** rules and collect them through AMA, or use **Microsoft Defender for Servers** (Defender for Endpoint on Linux) on the same Arc machines.

sshd on OpenSSH 9.8 and later logs through `sshd-session`; the parser accepts both process names.
