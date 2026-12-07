# Detections

15 analytic rules and 8 hunting queries, all built on the `ESXiEvents` parser. Every rule requires the **Syslog via AMA** connector (`Syslog` table).

Most of them target the steps hypervisor ransomware crews take: get root, open SSH, turn off protections, list and kill VMs, then encrypt the datastores.

## Analytic rules

| Rule | Severity | Runs every / looks back | MITRE ATT&CK | File |
| --- | --- | --- | --- | --- |
| Direct root login to host | High | 15m / 15m | T1078 | [ESXi-RootLoginDirect.yaml](../Analytic%20Rules/ESXi-RootLoginDirect.yaml) |
| ESXi Shell enabled on host | High | 15m / 15m | T1059.004 | [ESXi-ShellEnabled.yaml](../Analytic%20Rules/ESXi-ShellEnabled.yaml) |
| Firewall or logging configuration changed from the shell | High | 15m / 15m | T1562.004, T1562.006 | [ESXi-SecurityControlTampering.yaml](../Analytic%20Rules/ESXi-SecurityControlTampering.yaml) |
| Local account password changed | High | 15m / 15m | T1098, T1531 | [ESXi-RootPasswordChanged.yaml](../Analytic%20Rules/ESXi-RootPasswordChanged.yaml) |
| Lockdown mode disabled | High | 15m / 15m | T1562.001 | [ESXi-LockdownDisabled.yaml](../Analytic%20Rules/ESXi-LockdownDisabled.yaml) |
| SSH enabled on host | High | 15m / 15m | T1021.004 | [ESXi-SshEnabled.yaml](../Analytic%20Rules/ESXi-SshEnabled.yaml) |
| Successful login after repeated failures | High | 1h / 1h | T1110, T1078 | [ESXi-SuccessAfterFailures.yaml](../Analytic%20Rules/ESXi-SuccessAfterFailures.yaml) |
| Unsigned software or lowered acceptance level | High | 1h / 1h | T1505, T1553 | [ESXi-UnsignedVibOrAcceptanceLevel.yaml](../Analytic%20Rules/ESXi-UnsignedVibOrAcceptanceLevel.yaml) |
| VMs enumerated or stopped from the shell | High | 15m / 15m | T1082, T1489 | [ESXi-VmKillFromShell.yaml](../Analytic%20Rules/ESXi-VmKillFromShell.yaml) |
| execInstalledOnly protection disabled | High | 15m / 15m | T1562.001 | [ESXi-ExecInstalledOnlyDisabled.yaml](../Analytic%20Rules/ESXi-ExecInstalledOnlyDisabled.yaml) |
| Host stopped sending logs | Medium | 1h / 7d | T1562.006 | [ESXi-HostStoppedLogging.yaml](../Analytic%20Rules/ESXi-HostStoppedLogging.yaml) |
| Local account created | Medium | 1h / 1h | T1136.001 | [ESXi-LocalAccountCreated.yaml](../Analytic%20Rules/ESXi-LocalAccountCreated.yaml) |
| Mass VM power-off on one host | Medium | 15m / 15m | T1489, T1529 | [ESXi-MassVmPowerOff.yaml](../Analytic%20Rules/ESXi-MassVmPowerOff.yaml) |
| Multiple failed logins (brute force) | Medium | 10m / 10m | T1110 | [ESXi-BruteForce.yaml](../Analytic%20Rules/ESXi-BruteForce.yaml) |
| Suspicious file download or execution from the shell | Medium | 15m / 15m | T1059.004, T1105 | [ESXi-SuspiciousShellExecution.yaml](../Analytic%20Rules/ESXi-SuspiciousShellExecution.yaml) |

### What each rule looks for

**ESXi - Direct root login to host** (High). Detects a successful root login directly on an ESXi host (Host Client, SSH or API) rather than through vCenter. Day-to-day administration should go through vCenter with named accounts; a direct root login is a common first step in hypervisor ransomware attacks. Add known jump hosts or backup servers to AllowedSources.

**ESXi - ESXi Shell enabled on host** (High). Detects the local ESXi Shell being enabled. Like SSH, it should stay off outside approved maintenance.

**ESXi - Firewall or logging configuration changed from the shell** (High). Detects commands that disable the ESXi firewall or change the syslog configuration, run from the ESXi Shell or SSH. Attackers change logging to blind the SOC before acting.

**ESXi - Local account password changed** (High). Detects a password change for a local ESXi account (root or another local user), through the host services or from the ESXi Shell. Attackers change the root password to lock administrators out before encrypting datastores.

**ESXi - Lockdown mode disabled** (High). Detects lockdown mode being turned off on an ESXi host, which re-opens direct access to the host outside vCenter.

**ESXi - SSH enabled on host** (High). Detects SSH being enabled on an ESXi host. SSH should stay off outside approved maintenance; attackers enable it to run ransomware and tooling directly on the hypervisor.

**ESXi - Successful login after repeated failures** (High). Detects a successful login to an ESXi host from a source that produced 5 or more failed logins in the previous hour. Indicates a brute force or password guessing attempt that may have succeeded.

**ESXi - Unsigned software or lowered acceptance level** (High). Detects the host acceptance level being lowered to CommunitySupported, or a VIB installed with signature checks skipped or forced. Used to plant persistent backdoors on ESXi hosts.

**ESXi - VMs enumerated or stopped from the shell** (High). Detects VM discovery and forced power-off commands run in the ESXi Shell or over SSH (vim-cmd vmsvc, esxcli vm process). Ransomware scripts list every VM and kill it so the virtual disks can be encrypted.

**ESXi - execInstalledOnly protection disabled** (High). Detects the execInstalledOnly kernel setting being set to FALSE. It blocks binaries that were not installed through a signed VIB. Ransomware operators turn it off so they can run their encryptor on the host.

**ESXi - Host stopped sending logs** (Medium). Detects an ESXi host that sent logs in the last 7 days but nothing in the last hour. Causes include a host outage, a reset syslog configuration after an upgrade, a broken forwarder, or deliberate log tampering.

**ESXi - Local account created** (Medium). Detects a new local account on an ESXi host, created with esxcli or through the host services. Local accounts are rarely needed when hosts are managed through vCenter.

**ESXi - Mass VM power-off on one host** (Medium). Detects 5 or more VMs powering off on one ESXi host within 15 minutes. Can be legitimate (maintenance, host evacuation); outside a change window it matches ransomware behaviour.

**ESXi - Multiple failed logins (brute force)** (Medium). Detects 10 or more failed logins against an ESXi host from one source within 10 minutes, across SSH, the Host Client and the API.

**ESXi - Suspicious file download or execution from the shell** (Medium). Detects shell commands that download files, make them executable or run binaries from temporary or datastore paths on an ESXi host. ESXi hosts should run no third-party binaries outside signed VIBs.

## Hunting queries

| Query | MITRE ATT&CK | File |
| --- | --- | --- |
| Datastore file transfer activity (NFC) | T1005, T1048 | [ESXi-DatastoreFileTransfers.yaml](../Hunting%20Queries/ESXi-DatastoreFileTransfers.yaml) |
| Failed login summary | T1110 | [ESXi-FailedLoginSummary.yaml](../Hunting%20Queries/ESXi-FailedLoginSummary.yaml) |
| Log volume by host and process | T1562.006 | [ESXi-LogVolumeByProcess.yaml](../Hunting%20Queries/ESXi-LogVolumeByProcess.yaml) |
| Login from a source not seen in the previous 14 days | T1078 | [ESXi-NewLoginSource.yaml](../Hunting%20Queries/ESXi-NewLoginSource.yaml) |
| SSH, shell and lockdown changes timeline | T1021.004, T1562.001 | [ESXi-RemoteAccessTimeline.yaml](../Hunting%20Queries/ESXi-RemoteAccessTimeline.yaml) |
| Root logins by source (14 days) | T1078 | [ESXi-RootLoginsBySource.yaml](../Hunting%20Queries/ESXi-RootLoginsBySource.yaml) |
| Shell command history | T1059.004 | [ESXi-ShellCommandHistory.yaml](../Hunting%20Queries/ESXi-ShellCommandHistory.yaml) |
| VM power activity per host | T1529 | [ESXi-VmPowerActivity.yaml](../Hunting%20Queries/ESXi-VmPowerActivity.yaml) |

## Before you enable them

- The rules match common ESXi 7.0 and 8.0 message formats. Test each one against a week of your own data or in a lab first (see [TROUBLESHOOTING.md](TROUBLESHOOTING.md#testing-a-rule-end-to-end)).
- Rules that rely on shell commands (`EventType == "ShellCommand"`) need the ESXi `shell` log to reach Sentinel. Check with `ESXiEvents() | where Process == "shell"`.
- Add known jump hosts, backup servers and maintenance windows as exceptions rather than disabling a rule.
- After editing a YAML file, rebuild the ARM package with `python3 tools/build_package.py Solutions/VMwareESXi` from the repo root.
