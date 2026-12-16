# On-Prem Linux Server for Microsoft Sentinel (Azure Arc + AMA)

Gets Syslog from **on-premises Linux servers** into Microsoft Sentinel through **Azure Arc**, the **Azure Monitor Agent (AMA)** and a **Syslog via AMA Data Collection Rule**, then turns it into detections. It covers the whole path for servers that never left the data centre: pre-flight checks, at-scale Arc onboarding, a DCR with per-facility levels, Azure Policy for new servers, an on-server collection check, a parser for sshd, sudo, su and account tools, 13 analytic rules, 9 hunting queries and agent health monitoring.

Full walkthrough on the blog: [How to Ingest On-Prem Linux Server Logs into Microsoft Sentinel using Azure Arc and AMA: The Complete Guide](https://www.jameseduard.com/how-to-ingest-on-prem-linux-server-logs-into-microsoft-sentinel-azure-arc-ama/)

![Architecture](docs/images/architecture.png)

## Quick start

```bash
# On each server (as root)
sudo ./Arc/Invoke-ArcPreflight.sh southeastasia
export ARC_SP_SECRET='<secret>'
sudo -E ./Arc/Install-ArcAgent.sh --tenant <tenant> --subscription <sub> --resource-group rg-arc-linux \
    --location southeastasia --sp-id <appId>
```

```bash
# From a workstation with Azure CLI
./Arc/New-ArcOnboardingServicePrincipal.sh <sub> rg-arc-linux                       # once, before onboarding
./DCR/deploy-dcr.sh rg-sentinel <workspace-resource-id> rg-arc-linux
./Policy/assign-ama-dcr-policy.sh /subscriptions/<sub>/resourceGroups/rg-arc-linux southeastasia <dcr-id>
az deployment group create -g rg-sentinel --template-file Package/mainTemplate.json \
  --parameters workspace=<workspace-name> enableRules=false
```

```bash
# Back on a server: check every hop and send a test event
sudo ./Server/Test-AmaCollection.sh
```

Validate with [docs/DEPLOYMENT.md, Step 6](docs/DEPLOYMENT.md#step-6-validate), then enable the rules.

## Contents

| Folder | What is in it |
| --- | --- |
| [Arc](Arc) | `Invoke-ArcPreflight.sh` (OS, systemd, rsyslog, disk, NTP, endpoints, proxy, OMS agent, Azure VM check), `Install-ArcAgent.sh` (silent install + service principal connect, proxy, tags, idempotent), `New-ArcOnboardingServicePrincipal.sh` (least-privilege onboarding identity) |
| [DCR](DCR) | Syslog DCR with security, activity and system facility groups at their own minimum level (`Syslog`), AMA + association template for Linux Arc machines, `deploy-dcr.sh` for a whole resource group with `--exclude` for forwarders |
| [Policy](Policy) | `assign-ama-dcr-policy.sh`: built-in Azure Policies that install AMA and associate the DCR on every new Linux Arc server |
| [Server](Server) | `Test-AmaCollection.sh`: on-server check of Arc, AMA, downloaded DCR, rsyslog forwarding, AMA listener and disk, plus a tagged test event |
| [Data Connectors](Data%20Connectors) | Connector definition: instructions, sample queries, connectivity check |
| [Parsers](Parsers) | `OnPremLinuxSyslog`: Syslog rows from Arc machines with `EventType`, `TargetUser`, `ActorUser`, `SrcIp`, `AuthMethod`, `GroupName` and `Command` |
| [Analytic Rules](Analytic%20Rules) | 13 rules: SSH brute force, success after failures, password spray, root SSH logon, SSH from a public IP, local user created, privileged group add, sudo password failures, suspicious sudo command, logging service stopped, crontab changed, server stopped sending Syslog, Arc heartbeat lost |
| [Hunting Queries](Hunting%20Queries) | 9 queries: Arc/AMA health, facility coverage, ingestion cost, SSH logons by method, new SSH sources, sudo timeline, account and persistence changes, top failed SSH sources, servers that never reported |
| [Watchlists](Watchlists) | Optional `OnPremLinuxServers` inventory |
| [Package](Package) | ARM templates built from the YAML: `mainTemplate.json`, or `parser.json`, `analyticRules.json`, `huntingQueries.json` separately |
| [docs](docs) | [Deployment guide](docs/DEPLOYMENT.md), [detections](docs/DETECTIONS.md), [troubleshooting](docs/TROUBLESHOOTING.md) |

## Events the parser recognises

| EventType | Source | Used by |
| --- | --- | --- |
| `SshLogonSuccess` | sshd / sshd-session `Accepted ...` | Success after failures, root logon, public IP, SSH hunting |
| `SshLogonFailure`, `SshInvalidUser` | sshd `Failed ...`, `Invalid user ...` | Brute force, password spray, success after failures |
| `SudoCommand` | sudo `COMMAND=` | Suspicious sudo command, sudo timeline |
| `SudoAuthFailure` | sudo `incorrect password attempts` | Sudo password failures |
| `SuSession` | su `session opened for user` | Persistence timeline |
| `UserCreated`, `UserDeleted` | useradd, userdel | Local user created, persistence timeline |
| `GroupMemberAdded` | usermod, gpasswd | Privileged group add |
| `PasswordChanged` | passwd, chpasswd | Persistence timeline |
| `CrontabChanged` | crontab REPLACE / DELETE / BEGIN EDIT | Crontab changed |
| `LoggingStopped` | rsyslogd exiting, systemd stopping rsyslog, auditd or AMA | Logging service stopped |

## Notes

- **On-prem only.** The parser keeps rows whose `_ResourceId` is an Azure Arc machine. Azure VMs use the VM extension, not Arc; call `OnPremLinuxSyslog(true)` to include them.
- **Keep log forwarders out.** A CEF or Syslog forwarder's `Syslog` rows carry other devices' messages. Keep forwarders in their own resource group or `--exclude` them, and use the [FortiGate](../FortinetFortiGate) or [VMware ESXi](../VMwareESXi) solutions for them.
- **auth and authpriv at Info are non-negotiable.** Successful SSH logons and sudo commands are logged at Info.
- **Remove the retired OMS agent** once AMA is confirmed, or events are ingested twice.
- Syslog does not see everything: add auditd or Defender for Servers for process, file and kernel-level visibility (see [docs/DETECTIONS.md](docs/DETECTIONS.md)).

## Rebuild the package

```bash
pip install pyyaml
python3 tools/build_package.py Solutions/LinuxServerOnPrem
```
